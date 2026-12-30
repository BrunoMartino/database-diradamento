<?php
// Pool × conexão nova · MySQL · PHP (PDO: conexão nova × PDO::ATTR_PERSISTENT)
//
// O PHP clássico não tem pool dentro da aplicação: cada requisição é um
// script que abre a conexão e a perde quando termina. Reproduz o experimento
// do tema com o que o PDO oferece: 1.000 consultas triviais com um PDO novo
// a cada uma, e as mesmas 1.000 com PDO::ATTR_PERSISTENT. O CONNECTION_ID()
// de cada resposta diz qual conexão do servidor atendeu. Depois mede o que a
// conexão persistente é de verdade: uma conexão por processo do PHP, reusada
// entre requisições, e não um pool.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mysql/php/main.php
declare(strict_types=1);

const QUERIES = 1000;
const QUERY = 'SELECT name, CONNECTION_ID() AS backend FROM pool_employees WHERE id = ?';
$dsn = sprintf('mysql:host=%s;port=%s;dbname=lab', getenv('MYSQL_HOST') ?: '127.0.0.1', getenv('MYSQL_PORT') ?: '53306');

function connect(string $dsn, bool $persistent = false): PDO
{
    return new PDO($dsn, 'root', 'lab', [PDO::ATTR_PERSISTENT => $persistent]);
}

// Papel de "uma requisição": conecta, descobre quem atendeu e termina.
// Atende tanto o processo filho de CLI quanto o servidor embutido (php -S).
if (PHP_SAPI === 'cli-server' || ($argv[1] ?? '') === 'request') {
    $persistent = PHP_SAPI === 'cli-server' ? isset($_GET['persistent']) : true;
    echo connect($dsn, $persistent)->query('SELECT CONNECTION_ID()')->fetchColumn();
    return;
}

function check(bool $ok, string $msg): void
{
    if (!$ok) {
        echo "    ✘ $msg\n";
        exit(1);
    }
    echo "    ✔ $msg\n";
}

function row(string $label, string $mean, string $connections): void
{
    $pad = fn (string $text, int $width): string => str_repeat(' ', max(0, $width - mb_strlen($text)));
    echo '    ', $label, $pad($label, 32), $pad($mean, 18), $mean, $pad($connections, 22), $connections, "\n";
}

// Roda as consultas com um PDO novo a cada uma e devolve [média em ms, conexões distintas].
function measure(string $dsn, bool $persistent): array
{
    $backends = [];
    $start = hrtime(true);
    for ($i = 1; $i <= QUERIES; $i++) {
        $pdo = connect($dsn, $persistent);
        $statement = $pdo->prepare(QUERY);
        $statement->execute([$i]);
        $backends[$statement->fetch(PDO::FETCH_ASSOC)['backend']] = true;
        $statement = null;
        $pdo = null; // sem persistência, aqui a conexão fecha
    }
    return [(hrtime(true) - $start) / 1e6 / QUERIES, count($backends)];
}

$setup = connect($dsn);
$setup->exec('DROP TABLE IF EXISTS pool_employees');
$setup->exec('CREATE TABLE pool_employees (id int PRIMARY KEY, name varchar(40) NOT NULL)');
$setup->exec('INSERT INTO pool_employees VALUES ' . implode(',', array_map(fn (int $i): string => "($i, 'employee $i')", range(1, 1000))));
$setup = null;

echo "Pool × conexão nova · MySQL · PHP (PDO: conexão nova × PDO::ATTR_PERSISTENT)\n";
echo "\n", QUERIES, " consultas, uma depois da outra\n";
row('jeito', 'média por consulta', 'conexões no servidor');

// Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
[$oldMean, $oldBackends] = measure($dsn, persistent: false);
row('abrir e fechar a cada consulta', sprintf('%.2f ms', $oldMean), (string) $oldBackends);

// O mais perto de um pool que o PDO tem: a conexão sobrevive ao objeto.
[$persistentMean, $persistentBackends] = measure($dsn, persistent: true);
row('PDO::ATTR_PERSISTENT', sprintf('%.2f ms', $persistentMean), (string) $persistentBackends);

check($oldBackends === QUERIES, "abrir e fechar: cada consulta foi atendida por uma conexão diferente ($oldBackends)");
check($persistentBackends === 1, 'PDO::ATTR_PERSISTENT: as ' . QUERIES . " consultas reusaram a mesma conexão ($persistentBackends)");

echo "\nO que a conexão persistente é, medido\n";

// Dois objetos vivos ao mesmo tempo: num pool seriam duas conexões.
$a = connect($dsn, persistent: true);
$b = connect($dsn, persistent: true);
$mine = $a->query('SELECT CONNECTION_ID()')->fetchColumn();
check(
    $mine === $b->query('SELECT CONNECTION_ID()')->fetchColumn(),
    'dois objetos PDO persistentes vivos ao mesmo tempo são a mesma conexão: não é um pool',
);

// Entre processos: cada processo de CLI tem a sua conexão, que morre com ele.
$children = [];
for ($i = 0; $i < 3; $i++) {
    $children[] = trim((string) shell_exec(escapeshellarg(PHP_BINARY) . ' ' . escapeshellarg(__FILE__) . ' request'));
}
check(
    count(array_unique([...$children, $mine])) === 4,
    '3 processos de CLI com ATTR_PERSISTENT abriram 3 conexões novas: a conexão não atravessa processos',
);

// Entre requisições no mesmo processo: o servidor embutido (php -S) atende
// tudo com um processo só, como um worker do PHP-FPM que não morre.
$probe = stream_socket_server('tcp://127.0.0.1:0');
$address = stream_socket_get_name($probe, false);
fclose($probe);
$server = proc_open([PHP_BINARY, '-S', $address, __FILE__], [1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']], $pipes);
for ($i = 0; $i < 50 && !@stream_socket_client("tcp://$address"); $i++) {
    usleep(100_000); // espera o servidor embutido subir
}
$plain = $persistent = [];
for ($i = 0; $i < 20; $i++) {
    $plain[] = file_get_contents("http://$address/");
    $persistent[] = file_get_contents("http://$address/?persistent=1");
}
proc_terminate($server);
proc_close($server);
check(
    count(array_unique($plain)) === 20 && count(array_unique($persistent)) === 1,
    sprintf(
        'servidor embutido, um processo: 20 requisições HTTP sem persistência = %d conexões; com ATTR_PERSISTENT = %d',
        count(array_unique($plain)),
        count(array_unique($persistent)),
    ),
);
