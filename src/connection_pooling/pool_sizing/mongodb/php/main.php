<?php
// Dimensionar o pool · MongoDB · PHP (MongoDB\Client: uma conexão por processo)
//
// No PHP clássico o "tamanho do pool" é o número de processos que atendem
// requisições: cada processo fala com o servidor por uma conexão. Três
// medições (o limite do servidor está em ../01_server_limits.js):
//   1. A extensão não tem pool: maxPoolSize na URI não muda nada.
//   2. Fila é feature: quem limita as conexões é o número de processos do
//      servidor web. Com 3 processos e 9 requisições, o banco executa no
//      máximo 3 consultas e as outras requisições esperam na fila do
//      servidor web.
//   3. Mais conexão não é mais desempenho: a mesma carga dividida entre 1 a
//      100 processos. Mais processos não atendem mais consultas por segundo,
//      só fazem cada consulta demorar mais dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mongodb/php/main.php
declare(strict_types=1);

use MongoDB\BSON\Regex;
use MongoDB\Client;
use MongoDB\Driver\Monitoring\CommandFailedEvent;
use MongoDB\Driver\Monitoring\CommandStartedEvent;
use MongoDB\Driver\Monitoring\CommandSubscriber;
use MongoDB\Driver\Monitoring\CommandSucceededEvent;

require __DIR__ . '/../../../../../vendor/autoload.php';

const APP = 'pool_sizing';
const QUERIES = 1000; // consultas da carga, divididas entre os processos
$url = getenv('MONGO_URL') ?: 'mongodb://localhost:57017/?directConnection=true';

// Papel de "uma requisição HTTP" no servidor embutido: uma consulta de 300 ms.
if (PHP_SAPI === 'cli-server') {
    (new Client($url, ['appname' => APP]))->selectCollection('lab', 'pool_load')->findOne(['_id' => 1, '$where' => 'sleep(300) || true']);
    echo 'atendida';
    return;
}

// Papel de "um processo da carga": conecta, espera a largada, faz as suas
// consultas e informa quanto tempo elas levaram no banco (em ms).
if (($argv[1] ?? '') === 'worker') {
    $rows = (new Client($url, ['appname' => APP]))->selectCollection('lab', 'pool_load');
    $rows->findOne(['_id' => 1]); // a conexão só abre na primeira operação
    echo "ready\n";
    fgets(STDIN);
    $start = hrtime(true);
    for ($i = 0; $i < (int) $argv[2]; $i++) {
        $rows->countDocuments(['payload' => new Regex('abc')]); // filtro sem índice: 1.000 documentos lidos, só CPU
    }
    echo (hrtime(true) - $start) / 1e6, "\n";
    exit(0);
}

function check(bool $ok, string $msg): void
{
    if (!$ok) {
        echo "    ✘ $msg\n";
        exit(1);
    }
    echo "    ✔ $msg\n";
}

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

$admin = new Client($url);
$rows = $admin->selectCollection('lab', 'pool_load');
$rows->drop();
$rows->insertMany(array_map(fn (int $id): array => ['_id' => $id, 'payload' => md5((string) $id)], range(1, 1000)));

echo "Dimensionar o pool · MongoDB · PHP (MongoDB\\Client: uma conexão por processo)\n";

// ---------------------------------------------------------------------------
echo "\nPadrões do driver: a extensão do PHP não tem pool\n";
$connections = new Connections();
$client = new Client($url, ['appname' => APP, 'maxPoolSize' => 50]);
$client->addSubscriber($connections);
for ($i = 1; $i <= 20; $i++) {
    $client->selectCollection('lab', 'pool_load')->findOne(['_id' => $i]);
}
check(
    count($connections->seen) === 1,
    'maxPoolSize=50 é aceito e não muda nada: 20 consultas do processo passaram por ' . count($connections->seen) . ' conexão',
);
$client = null;

// ---------------------------------------------------------------------------
echo "\nFila é feature: 9 requisições HTTP de 300 ms num servidor embutido com 3 processos\n";
// Consultas desta aplicação que o servidor está executando agora.
$running = fn (): int => count($admin->selectDatabase('admin')->aggregate([
    ['$currentOp' => ['allUsers' => true]],
    ['$match' => ['appName' => APP, 'active' => true, 'command.find' => 'pool_load']],
])->toArray());
$probe = stream_socket_server('tcp://127.0.0.1:0');
$address = stream_socket_get_name($probe, false);
fclose($probe);
$server = proc_open(
    [PHP_BINARY, '-S', $address, __FILE__],
    [1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']],
    $pipes,
    null,
    ['PHP_CLI_SERVER_WORKERS' => '2'] + getenv(), // o processo principal e 2 filhos: 3 atendem
);
for ($i = 0; $i < 50 && !@stream_socket_client("tcp://$address"); $i++) {
    usleep(100_000); // espera o servidor embutido subir
}
$multi = curl_multi_init();
$requests = [];
$peak = 0;
for ($i = 0; $i < 9 || $active > 0; $i++) {
    if ($i < 9) { // uma requisição nova a cada 30 ms
        $requests[] = $request = curl_init("http://$address/");
        curl_setopt($request, CURLOPT_RETURNTRANSFER, true);
        curl_multi_add_handle($multi, $request);
    }
    for ($until = hrtime(true) + 30e6; hrtime(true) < $until;) {
        curl_multi_exec($multi, $active);
        curl_multi_select($multi, 0.01);
        $peak = max($peak, $running()); // o que o banco enxerga enquanto as requisições andam
    }
}
$served = count(array_filter($requests, fn ($request): bool => curl_multi_getcontent($request) === 'atendida'));
proc_terminate($server);
proc_close($server);
check($peak === 3, "com 9 requisições em andamento, o servidor executou no máximo $peak consultas desta aplicação: as outras esperam no servidor web");
check($served === 9, "$served atendidas: quem limitou as conexões foi o número de processos, não o banco");

// ---------------------------------------------------------------------------
echo "\nMais conexão não é mais desempenho: ", QUERIES, " consultas divididas entre os processos, cada um com a sua conexão\n";
echo "    processos   consultas/s   tempo médio no banco\n";

$answered = 0;
foreach ([1, 2, 5, 10, 20, 50, 100] as $size) {
    $workers = [];
    for ($i = 0; $i < $size; $i++) {
        $process = proc_open(
            [PHP_BINARY, __FILE__, 'worker', (string) intdiv(QUERIES, $size)],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w']],
            $pipes,
        );
        $workers[] = [$process, $pipes[0], $pipes[1]];
    }
    foreach ($workers as [, , $output]) {
        fgets($output); // "ready": o processo já está conectado
    }
    $start = hrtime(true);
    foreach ($workers as [, $input]) {
        fwrite($input, "go\n");
    }
    $inDatabase = 0.0;
    foreach ($workers as [$process, $input, $output]) {
        $inDatabase += (float) fgets($output);
        fclose($input);
        fclose($output);
        proc_close($process);
    }
    $seconds = (hrtime(true) - $start) / 1e9;
    $queries = intdiv(QUERIES, $size) * $size;
    $answered += $queries;
    printf("    %9d%14.0f%20.1f ms\n", $size, $queries / $seconds, $inDatabase / $queries);
}
check($answered === 7 * QUERIES, "as $answered consultas responderam");
