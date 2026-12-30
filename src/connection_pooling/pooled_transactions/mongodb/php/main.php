<?php
// Transação no pool · MongoDB · PHP (MongoDB\Client + sessão)
//
// No MongoDB a transação não é amarrada a uma conexão, e sim a uma sessão:
// toda operação que faz parte dela precisa receber ['session' => $session].
// Prova três coisas:
//   1. Operação enviada sem a sessão roda fora da transação: o abort não a
//      desfaz.
//   2. A forma certa: a mesma sessão em todas as operações, encerrada no
//      finally.
//   3. Sessão esquecida com transação aberta deixa a transação aberta no
//      servidor, prendendo os documentos que ela tocou. No PHP isso dura
//      enquanto o objeto da sessão existir: o processo que termina encerra
//      as suas sessões.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/mongodb/php/main.php
declare(strict_types=1);

use MongoDB\Client;
use MongoDB\Driver\Exception\ServerException;

require __DIR__ . '/../../../../../vendor/autoload.php';

$url = getenv('MONGO_URL') ?: 'mongodb://localhost:57017/?directConnection=true';

// Papel de "uma requisição que esquece a sessão": debita numa transação e termina.
if (($argv[1] ?? '') === 'forgetful') {
    $client = new Client($url);
    $session = $client->startSession();
    $session->startTransaction();
    $client->selectCollection('lab', 'pool_accounts')->updateOne(['_id' => 1], ['$inc' => ['balance' => -100]], ['session' => $session]);
    exit(0); // faltou o commit e o endSession: o processo acaba
}

function check(bool $ok, string $msg): void
{
    if (!$ok) {
        echo "    ✘ $msg\n";
        exit(1);
    }
    echo "    ✔ $msg\n";
}

// Cliente de conferência, separado do cliente da aplicação (a opção appname
// diferente impede a extensão de reaproveitar a mesma conexão para os dois).
$admin = new Client($url, ['appname' => 'admin']);
$committed = $admin->selectCollection('lab', 'pool_accounts');
$balances = fn (): string => implode(', ', array_map(
    fn ($account): int => $account['balance'],
    $committed->find([], ['sort' => ['_id' => 1]])->toArray(),
));
$openTransactions = fn (): int => (int) $admin->selectDatabase('admin')
    ->command(['serverStatus' => 1])->toArray()[0]['transactions']['currentOpen'];
$reset = function () use ($committed): void {
    $committed->drop();
    $committed->insertMany(array_map(fn (int $id): array => ['_id' => $id, 'balance' => 100], [1, 2, 3]));
};

$client = new Client($url);
$accounts = $client->selectCollection('lab', 'pool_accounts');

echo "Transação no pool · MongoDB · PHP (MongoDB\\Client + sessão)\n";

// ---------------------------------------------------------------------------
echo "\nErrado: uma operação sem a sessão no meio da transação\n";
$reset();
$session = $client->startSession();
try {
    $session->startTransaction();
    $accounts->updateOne(['_id' => 1], ['$inc' => ['balance' => -100]]); // faltou a sessão: roda fora da transação
    $accounts->updateOne(['_id' => 2], ['$inc' => ['balance' => 100]], ['session' => $session]);
    $session->abortTransaction(); // a aplicação desiste da transferência
} finally {
    $session->endSession();
}
check(
    $balances() === '0, 100, 100',
    "depois do abort a conta 1 ficou com saldo 0, não 100: o débito sem a sessão não foi desfeito (saldos: {$balances()})",
);

// ---------------------------------------------------------------------------
echo "\nCerto: a mesma sessão em todas as operações, encerrada no finally\n";
$reset();

function transfer(Client $client, int $from, int $to, int $amount): void
{
    $accounts = $client->selectCollection('lab', 'pool_accounts');
    $session = $client->startSession();
    try {
        // with_transaction confirma no fim, aborta se a função lançar e repete em erro transitório
        MongoDB\with_transaction($session, function ($session) use ($accounts, $from, $to, $amount): void {
            $accounts->updateOne(['_id' => $from], ['$inc' => ['balance' => -$amount]], ['session' => $session]);
            $credit = $accounts->updateOne(['_id' => $to], ['$inc' => ['balance' => $amount]], ['session' => $session]);
            if ($credit->getMatchedCount() !== 1) {
                throw new RuntimeException("conta $to não existe");
            }
        });
    } finally {
        $session->endSession(); // sem isto, a transação fica aberta enquanto o objeto existir
    }
}

try {
    transfer($client, 1, 999, 100);
    $failure = 'não falhou';
} catch (RuntimeException $error) {
    $failure = $error->getMessage();
}
check(
    $failure === 'conta 999 não existe' && $balances() === '100, 100, 100',
    "transferência que falha no meio ($failure): o abort desfez o débito (saldos: {$balances()})",
);
transfer($client, 1, 2, 100);
check($balances() === '0, 200, 100', "transferência que dá certo: saldos {$balances()}");

// ---------------------------------------------------------------------------
echo "\nSessão esquecida: 3 transações abertas e nunca encerradas\n";
$reset();
$openBefore = $openTransactions();
$forgotten = [];
foreach ([1, 2, 3] as $id) {
    $session = $client->startSession(); // faltou o endSession()
    $session->startTransaction();
    $accounts->updateOne(['_id' => $id], ['$inc' => ['balance' => -1]], ['session' => $session]);
    $forgotten[] = $session; // o objeto continua vivo, guardado em algum lugar
}
check($accounts->findOne(['_id' => 1])['balance'] === 100, 'uma consulta nova responde: a sessão esquecida não segura a conexão');
$open = $openTransactions() - $openBefore;
check($open === 3, "o servidor ficou com 3 transações abertas (transactions.currentOpen: +$open)");

try {
    // updateOne do PHP não aceita maxTimeMS: o limite vai no comando update
    $client->selectDatabase('lab')->command([
        'update' => 'pool_accounts',
        'updates' => [['q' => ['_id' => 1], 'u' => ['$inc' => ['balance' => 1]]]],
        'maxTimeMS' => 300,
    ]);
    $plain = 'gravou';
} catch (ServerException $error) {
    $plain = $error->getCode() === 50 ? 'MaxTimeMSExpired (50)' : $error->getMessage();
}
check($plain === 'MaxTimeMSExpired (50)', "uma escrita comum num documento preso por elas fica esperando; com maxTimeMS 300 desiste: $plain");

$session = $client->startSession();
$session->startTransaction();
try {
    $accounts->updateOne(['_id' => 1], ['$inc' => ['balance' => 1]], ['session' => $session]);
    $conflict = 'gravou';
} catch (ServerException $error) {
    $conflict = $error->getCode() === 112 ? 'WriteConflict (112)' : $error->getMessage();
}
$session->endSession();
check($conflict === 'WriteConflict (112)', "outra transação no mesmo documento falha na hora: $conflict");

foreach ($forgotten as $session) {
    $session->endSession(); // o que o finally teria feito: aborta a transação aberta
}
$open = $openTransactions() - $openBefore;
check(
    $open === 0 && $balances() === '100, 100, 100',
    "encerradas as sessões, o servidor volta a 0 transações abertas e nada do que elas fizeram vale (saldos: {$balances()})",
);

// O processo que termina sem encerrar a sessão: a extensão a encerra na saída.
shell_exec(escapeshellarg(PHP_BINARY) . ' ' . escapeshellarg(__FILE__) . ' forgetful');
$open = $openTransactions() - $openBefore;
check(
    $open === 0 && $balances() === '100, 100, 100',
    "processo que termina com a transação aberta: nada fica aberto no servidor (transactions.currentOpen: +$open; saldos: {$balances()})",
);
