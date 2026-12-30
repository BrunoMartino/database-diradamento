<?php
// Dimensionar o pool · MySQL · PHP (PDO: uma conexão por processo)
//
// No PHP clássico o "tamanho do pool" é o número de processos que atendem
// requisições: cada processo tem a sua conexão. Quatro medições:
//   1. O PDO não tem parâmetros de pool; o que existe é a conexão persistente.
//   2. Fila é feature: quem limita as conexões é o número de processos do
//      servidor web. Com 3 processos e 9 requisições, o banco vê no máximo 3
//      conexões e as outras requisições esperam na fila do servidor web.
//   3. O limite do servidor: a conexão além de max_connections é recusada.
//   4. Mais conexão não é mais desempenho: a mesma carga dividida entre 1 a
//      100 processos. Mais processos não atendem mais consultas por segundo,
//      só fazem cada consulta demorar mais dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mysql/php/main.php
declare(strict_types=1);

const QUERIES = 1000; // consultas da carga, divididas entre os processos
const WORK = "SELECT COUNT(*) FROM pool_load WHERE payload LIKE '%abc%'"; // varre 5.000 linhas: só CPU
$dsn = sprintf('mysql:host=%s;port=%s;dbname=lab', getenv('MYSQL_HOST') ?: '127.0.0.1', getenv('MYSQL_PORT') ?: '53306');

// Papel de "uma requisição HTTP" no servidor embutido: uma consulta de 300 ms.
if (PHP_SAPI === 'cli-server') {
    (new PDO($dsn, 'root', 'lab'))->query('SELECT SLEEP(0.3)');
    echo 'atendida';
    return;
}

// Papel de "um processo da carga": conecta, espera a largada, faz as suas
// consultas e informa quanto tempo elas levaram no banco (em ms).
if (($argv[1] ?? '') === 'worker') {
    $pdo = new PDO($dsn, 'root', 'lab');
    echo "ready\n";
    fgets(STDIN);
    $start = hrtime(true);
    for ($i = 0; $i < (int) $argv[2]; $i++) {
        $pdo->query(WORK)->fetchColumn();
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

// Conexões que estão executando a consulta de 300 ms da demonstração da fila.
function seen(PDO $admin): int
{
    return $admin->query("SELECT COUNT(*) FROM performance_schema.processlist WHERE info LIKE 'SELECT SLEEP(0.3)%'")->fetchColumn();
}

$admin = new PDO($dsn, 'root', 'lab');
$admin->exec('DROP TABLE IF EXISTS pool_load');
$admin->exec('CREATE TABLE pool_load (id int PRIMARY KEY, payload varchar(32) NOT NULL)');
$admin->exec('SET SESSION cte_max_recursion_depth = 5000');
$admin->exec('INSERT INTO pool_load (id, payload) WITH RECURSIVE g (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM g WHERE n < 5000) SELECT n, MD5(n) FROM g');

echo "Dimensionar o pool · MySQL · PHP (PDO: uma conexão por processo)\n";

// ---------------------------------------------------------------------------
echo "\nPadrões da biblioteca: o PDO não tem pool\n";
$persistent = (new PDO($dsn, 'root', 'lab'))->getAttribute(PDO::ATTR_PERSISTENT);
echo '    PDO::ATTR_PERSISTENT     ', var_export($persistent, true), "\n";
check(
    $persistent === false,
    'não há max, tempo de espera nem tempo ocioso para configurar: cada new PDO abre uma conexão, que fecha com o objeto',
);

// ---------------------------------------------------------------------------
echo "\nFila é feature: 9 requisições HTTP de 300 ms num servidor embutido com 3 processos\n";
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
        $peak = max($peak, seen($admin)); // o que o banco enxerga enquanto as requisições andam
    }
}
$served = count(array_filter($requests, fn ($request): bool => curl_multi_getcontent($request) === 'atendida'));
proc_terminate($server);
proc_close($server);
check($peak === 3, "com 9 requisições em andamento, o servidor viu no máximo $peak conexões desta aplicação: as outras esperam no servidor web");
check($served === 9, "$served atendidas: quem limitou as conexões foi o número de processos, não o banco");

// ---------------------------------------------------------------------------
echo "\nLimite do servidor: abrir conexões até o banco recusar\n";
$maxConnections = (int) $admin->query("SHOW VARIABLES LIKE 'max_connections'")->fetch(PDO::FETCH_NUM)[1];
$open = [];
$refusal = 'nenhuma recusa';
try {
    for ($i = 0; $i <= $maxConnections; $i++) {
        $open[] = new PDO($dsn, 'root', 'lab');
    }
} catch (PDOException $error) {
    $refusal = $error->getMessage();
}
$total = (int) $admin->query("SHOW STATUS LIKE 'Threads_connected'")->fetch(PDO::FETCH_NUM)[1];
$open = [];
check(
    str_contains($refusal, '[1040]') && $total === $maxConnections + 1,
    "max_connections = $maxConnections: com $total conexões abertas (o root tem direito a uma além do limite), a seguinte é recusada com $refusal",
);

// ---------------------------------------------------------------------------
echo "\nMais conexão não é mais desempenho: ", QUERIES, " consultas divididas entre os processos, cada um com a sua conexão\n";
echo "    processos   consultas/s   tempo médio no banco\n";

$answered = 0;
foreach ([1, 2, 5, 10, 20, 50, 100] as $size) {
    // Espera o servidor encerrar as conexões da rodada anterior: 50 que ainda
    // fecham mais 100 novas chegariam perto demais de max_connections.
    while ((int) $admin->query("SHOW STATUS LIKE 'Threads_connected'")->fetch(PDO::FETCH_NUM)[1] > 5) {
        usleep(20_000);
    }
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
