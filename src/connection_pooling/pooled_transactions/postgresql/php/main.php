<?php
// Transação no pool · PostgreSQL · PHP (PDO, uma conexão por objeto)
//
// No PHP clássico não há pool na aplicação: cada objeto PDO é uma conexão, e
// a transação vale para aquele objeto. Prova três coisas:
//   1. O erro equivalente ao das consultas avulsas num pool: BEGIN numa
//      conexão e UPDATE em outra (um segundo new PDO no meio do código). O
//      UPDATE fica fora da transação e o ROLLBACK não o desfaz.
//   2. A forma certa: o mesmo objeto PDO do início ao fim, com rollBack no
//      catch.
//   3. Sem pool não existe cliente para devolver. O que acontece com a
//      transação esquecida quando o processo termina, e o que muda com
//      PDO::ATTR_PERSISTENT.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/postgresql/php/main.php
declare(strict_types=1);

const APP = 'pooled_transactions';
$dsn = sprintf(
    'pgsql:host=%s;port=%s;dbname=lab;application_name=%s',
    getenv('PG_HOST') ?: 'localhost',
    getenv('PG_PORT') ?: '55432',
    APP,
);

function connect(string $dsn, bool $persistent = false): PDO
{
    return new PDO($dsn, 'lab', 'lab', [PDO::ATTR_PERSISTENT => $persistent, PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
}

// Papel de "uma requisição que esquece o commit": debita e termina.
if (($argv[1] ?? '') === 'forgetful') {
    $pdo = connect($dsn);
    $pdo->beginTransaction();
    $pdo->exec('UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1');
    exit(0); // faltou o commit: o processo acaba e a conexão fecha
}

function check(bool $ok, string $msg): void
{
    if (!$ok) {
        echo "    ✘ $msg\n";
        exit(1);
    }
    echo "    ✔ $msg\n";
}

// Conexão de conferência: enxerga só o que foi confirmado.
$admin = new PDO(str_replace(APP, 'admin', $dsn), 'lab', 'lab');
$balances = fn (): string => $admin->query("SELECT string_agg(balance::text, ', ' ORDER BY id) FROM pool_accounts")->fetchColumn();
// Conexões desta aplicação paradas com uma transação aberta.
$openTransactions = fn (): array => $admin
    ->query("SELECT pid FROM pg_stat_activity WHERE application_name = '" . APP . "' AND state = 'idle in transaction'")
    ->fetchAll(PDO::FETCH_COLUMN);
$reset = function () use ($admin): void {
    $admin->exec('DROP TABLE IF EXISTS pool_accounts');
    $admin->exec('CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL)');
    $admin->exec('INSERT INTO pool_accounts VALUES (1, 100), (2, 100), (3, 100)');
};

echo "Transação no pool · PostgreSQL · PHP (PDO, uma conexão por objeto)\n";

// ---------------------------------------------------------------------------
echo "\nErrado: BEGIN numa conexão, UPDATE em outra\n";
$reset();
$pdo = connect($dsn);
$pdo->beginTransaction();
[$beginBackend] = $openTransactions();
echo "    BEGIN: o servidor mostra a transação aberta na conexão $beginBackend\n";

// Um trecho do código (um repositório, um helper) abre a própria conexão.
$helper = connect($dsn);
$updateBackend = $helper
    ->query('UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1 RETURNING pg_backend_pid()')
    ->fetchColumn();
echo "    UPDATE: rodou na conexão $updateBackend, aberta por outro new PDO no meio do código\n";
$pdo->rollBack(); // desfaz uma transação que não tem nada dentro
$pdo = $helper = null;

check($updateBackend !== $beginBackend, "o UPDATE rodou fora da transação, em outra conexão ($updateBackend ≠ $beginBackend)");
check($balances() === '0, 100, 100', "depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: {$balances()})");

// ---------------------------------------------------------------------------
echo "\nCerto: o mesmo objeto PDO do início ao fim, com rollBack no catch\n";
$reset();

// Transfere e devolve as conexões do servidor que executaram cada comando.
function transfer(PDO $pdo, int $from, int $to, int $amount): array
{
    $pdo->beginTransaction();
    try {
        $debit = $pdo->prepare('UPDATE pool_accounts SET balance = balance - ? WHERE id = ? RETURNING pg_backend_pid()');
        $debit->execute([$amount, $from]);
        $credit = $pdo->prepare('UPDATE pool_accounts SET balance = balance + ? WHERE id = ? RETURNING pg_backend_pid()');
        $credit->execute([$amount, $to]);
        if ($credit->rowCount() !== 1) {
            throw new RuntimeException("conta $to não existe");
        }
        $pdo->commit();
        return [$debit->fetchColumn(), $credit->fetchColumn()];
    } catch (Throwable $error) {
        $pdo->rollBack();
        throw $error;
    }
}

$pdo = connect($dsn); // a conexão da requisição: uma só, usada por todo o código
try {
    transfer($pdo, 1, 999, 100);
    $failure = 'não falhou';
} catch (RuntimeException $error) {
    $failure = $error->getMessage();
}
check(
    $failure === 'conta 999 não existe' && $balances() === '100, 100, 100',
    "transferência que falha no meio ($failure): o rollBack desfez o débito (saldos: {$balances()})",
);
$backends = transfer($pdo, 1, 2, 100);
check(
    $backends[0] === $backends[1] && $balances() === '0, 200, 100',
    "transferência que dá certo: os dois UPDATE na mesma conexão ({$backends[0]}) e saldos {$balances()}",
);
$pdo = null;

// ---------------------------------------------------------------------------
echo "\nSem pool não há cliente para devolver: o destino da transação esquecida\n";
$reset();
shell_exec(escapeshellarg(PHP_BINARY) . ' ' . escapeshellarg(__FILE__) . ' forgetful');
check(
    $balances() === '100, 100, 100' && $openTransactions() === [],
    "processo que termina sem commit: a conexão fecha e o servidor desfaz a transação (saldos: {$balances()})",
);

// Com conexão persistente, a conexão sobrevive ao objeto PDO.
$first = connect($dsn, persistent: true);
$first->beginTransaction();
$first->exec('UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1');
$second = connect($dsn, persistent: true); // "outra" conexão persistente, com o mesmo DSN
check(
    $second->inTransaction() && $second->query('SELECT balance FROM pool_accounts WHERE id = 1')->fetchColumn() === 0,
    'ATTR_PERSISTENT: dois objetos PDO são a mesma conexão e a mesma transação (o segundo lê o débito não confirmado do primeiro)',
);
$first = $second = null; // faltou o commit; os objetos são liberados
check(
    $balances() === '100, 100, 100',
    "ATTR_PERSISTENT: a transação esquecida é desfeita quando o último objeto PDO é liberado (saldos: {$balances()})",
);
connect($dsn, persistent: true)->exec("SET application_name = 'leftover'"); // uma requisição mexe na sessão
$next = connect($dsn, persistent: true)->query('SHOW application_name')->fetchColumn(); // a seguinte herda
check(
    $next === 'leftover',
    "ATTR_PERSISTENT: o que uma requisição configura na sessão fica para a próxima (application_name = '$next')",
);
