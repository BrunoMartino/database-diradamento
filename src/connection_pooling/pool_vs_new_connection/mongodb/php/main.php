<?php
// Pool × conexão nova · MongoDB · PHP (MongoDB\Client: sem e com a persistência da extensão)
//
// O PHP clássico não tem pool dentro da aplicação, e a extensão mongodb não
// tem maxPoolSize: cada processo do PHP fala com o servidor por uma conexão.
// O que a extensão faz por padrão é guardar essa conexão no processo e
// entregá-la de novo a cada new MongoDB\Client com a mesma URI e as mesmas
// opções. Reproduz o experimento do tema: 1.000 consultas triviais com um
// cliente novo a cada uma, sem persistência (opção disableClientPersistence)
// e com o padrão. Cada comando informa o número da conexão do servidor que o
// atendeu (getServerConnectionId). Depois mede até onde a persistência vai:
// entre requisições do mesmo processo, sim; entre processos, não.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mongodb/php/main.php
declare(strict_types=1);

use MongoDB\Client;
use MongoDB\Driver\Monitoring\CommandFailedEvent;
use MongoDB\Driver\Monitoring\CommandStartedEvent;
use MongoDB\Driver\Monitoring\CommandSubscriber;
use MongoDB\Driver\Monitoring\CommandSucceededEvent;

require __DIR__ . '/../../../../../vendor/autoload.php';

const QUERIES = 1000;
$url = getenv('MONGO_URL') ?: 'mongodb://localhost:57017/?directConnection=true';

// Anota a conexão do servidor que atendeu cada find.
final class Connections implements CommandSubscriber
{
    /** @var array<int, true> */
    public array $seen = [];

    public function commandStarted(CommandStartedEvent $event): void
    {
        if ($event->getCommandName() === 'find') {
            $this->seen[$event->getServerConnectionId()] = true;
        }
    }

    public function commandSucceeded(CommandSucceededEvent $event): void {}

    public function commandFailed(CommandFailedEvent $event): void {}
}

function connect(string $url, Connections $connections, bool $persistent = true): Client
{
    $client = new Client($url, ['appname' => 'pool-demo'], ['disableClientPersistence' => !$persistent]);
    $client->addSubscriber($connections);
    return $client;
}

// Papel de "uma requisição": cria o cliente, consulta, diz quem atendeu e termina.
// Atende tanto o processo filho de CLI quanto o servidor embutido (php -S).
if (PHP_SAPI === 'cli-server' || ($argv[1] ?? '') === 'request') {
    $connections = new Connections();
    $persistent = PHP_SAPI === 'cli-server' ? isset($_GET['persistent']) : true;
    connect($url, $connections, $persistent)->selectCollection('lab', 'pool_employees')->findOne(['_id' => 1]);
    echo array_key_first($connections->seen);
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

// Roda as consultas com um cliente novo a cada uma e devolve [média em ms, conexões distintas].
function measure(string $url, bool $persistent): array
{
    $connections = new Connections();
    $start = hrtime(true);
    for ($i = 1; $i <= QUERIES; $i++) {
        $client = connect($url, $connections, $persistent);
        $client->selectCollection('lab', 'pool_employees')->findOne(['_id' => $i]);
        $client = null; // sem persistência, aqui a conexão fecha
    }
    return [(hrtime(true) - $start) / 1e6 / QUERIES, count($connections->seen)];
}

$employees = (new Client($url))->selectCollection('lab', 'pool_employees');
$employees->drop();
$employees->insertMany(array_map(fn (int $i): array => ['_id' => $i, 'name' => "employee $i"], range(1, 1000)));

echo "Pool × conexão nova · MongoDB · PHP (MongoDB\\Client: sem e com a persistência da extensão)\n";
echo "\n", QUERIES, " consultas, uma depois da outra\n";
row('jeito', 'média por consulta', 'conexões no servidor');

// Jeito antigo: cada consulta paga conexão, handshake e encerramento.
[$oldMean, $oldConnections] = measure($url, persistent: false);
row('cliente novo, sem persistência', sprintf('%.2f ms', $oldMean), (string) $oldConnections);

// Padrão da extensão: o objeto é novo, a conexão é a que o processo já tinha.
[$persistentMean, $persistentConnections] = measure($url, persistent: true);
row('cliente novo, padrão da extensão', sprintf('%.2f ms', $persistentMean), (string) $persistentConnections);

check($oldConnections === QUERIES, "sem persistência: cada consulta foi atendida por uma conexão diferente ($oldConnections)");
check($persistentConnections === 1, 'padrão da extensão: as ' . QUERIES . " consultas reusaram a mesma conexão ($persistentConnections)");

echo "\nO que a persistência da extensão é, medido\n";

// Dois objetos vivos ao mesmo tempo: num pool poderiam ser duas conexões.
$connections = new Connections();
$a = connect($url, $connections);
$b = connect($url, $connections);
$a->selectCollection('lab', 'pool_employees')->findOne(['_id' => 1]);
$b->selectCollection('lab', 'pool_employees')->findOne(['_id' => 2]);
check(count($connections->seen) === 1, 'dois MongoDB\Client vivos ao mesmo tempo, com a mesma URI, são a mesma conexão: não é um pool');
$mine = array_key_first($connections->seen);

// Entre processos: cada processo de CLI tem a sua conexão, que morre com ele.
$children = [];
for ($i = 0; $i < 3; $i++) {
    $children[] = (int) shell_exec(escapeshellarg(PHP_BINARY) . ' ' . escapeshellarg(__FILE__) . ' request');
}
check(
    count(array_unique([...$children, $mine])) === 4,
    '3 processos de CLI abriram 3 conexões novas: a conexão não atravessa processos',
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
        'servidor embutido, um processo: 20 requisições HTTP sem persistência = %d conexões; com o padrão = %d',
        count(array_unique($plain)),
        count(array_unique($persistent)),
    ),
);
