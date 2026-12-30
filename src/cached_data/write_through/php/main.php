<?php
// Write-through · PHP (phpredis + PDO)
//
// A escrita só é confirmada depois de gravada no PostgreSQL e no Redis, então a
// leitura seguinte acha o valor novo no cache sem ir ao banco. O programa mostra
// as duas implementações (a aplicação escreve nos dois; uma camada de cache
// propaga), mede a latência contra escrever só no banco e contra write-back, e
// provoca falha no meio das duas escritas para mostrar que a ordem importa.
//
// Rodar: tools/run src/cached_data/write_through/php/main.php
declare(strict_types=1);

const TTL_MS = 30_000;  // mesmo no write-through toda chave nasce com prazo
const ROUNDS = 200;     // escritas de cada tipo na medição de latência
const KEY = 'write_through:product:1';
const BENCH_KEY = 'write_through:product:2';
const BENCH_DIRTY = 'write_through:dirty';

$pg = new PDO(
    sprintf('pgsql:host=%s;port=%s;dbname=lab', getenv('PG_HOST') ?: 'localhost', getenv('PG_PORT') ?: '55432'),
    'lab',
    'lab',
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
);
$redisHost = getenv('REDIS_HOST') ?: 'localhost';
$rd = new Redis();
$rd->connect($redisHost, (int) (getenv('REDIS_PORT') ?: 56379));
// Cache fora do ar: um cliente apontado para uma porta fechada. Todo comando
// falha de verdade, sem derrubar o Redis que os outros exemplos usam. O
// phpredis não tenta de novo: o connect lança exceção e os comandos também.
$dead = new Redis();
try {
    $dead->connect($redisHost, 1, 1.0);
} catch (RedisException) {
}

$stats = ['hits' => 0, 'misses' => 0, 'db_reads' => 0, 'db_writes' => 0, 'cache_writes' => 0];
$checks = 0;

function check(bool $ok, string $msg): void
{
    global $checks;
    if (!$ok) {
        echo "    ✘ não confere: $msg\n";
        exit(1);
    }
    $checks++;
    echo "    ✔ $msg\n";
}

function reset_stats(): void
{
    global $stats;
    $stats = ['hits' => 0, 'misses' => 0, 'db_reads' => 0, 'db_writes' => 0, 'cache_writes' => 0];
}

// ---- banco e cache ---------------------------------------------------------

function db_read(): int
{
    global $pg, $stats;
    $stats['db_reads']++;
    return (int) $pg->query('SELECT price_cents FROM wt_products WHERE id = 1')->fetchColumn();
}

function db_write(int $price, int $id = 1): void
{
    global $pg, $stats;
    $stats['db_writes']++;
    $pg->prepare('UPDATE wt_products SET price_cents = ? WHERE id = ?')->execute([$price, $id]);
}

function cache_write(int $price, string $key = KEY, ?Redis $cache = null): void
{
    global $rd, $stats;
    $stats['cache_writes']++;
    ($cache ?? $rd)->set($key, $price, ['px' => TTL_MS]);
}

// O que está no cache agora, sem contar como leitura da aplicação.
function cached(): ?int
{
    global $rd;
    $raw = $rd->get(KEY);
    return $raw === false ? null : (int) $raw;
}

// ---- implementação 1: a aplicação escreve nos dois -------------------------

// Banco primeiro, cache depois; só retorna com os dois gravados.
function write_through(int $price, ?Redis $cache = null): void
{
    db_write($price);
    cache_write($price, KEY, $cache);
}

// A ordem invertida, para a seção 4.
function write_cache_first(int $price, ?Redis $cache = null): void
{
    cache_write($price, KEY, $cache);
    db_write($price);
}

function read(): int
{
    global $stats;
    $hit = cached();
    if ($hit !== null) {
        $stats['hits']++;
        return $hit;
    }
    $stats['misses']++;
    $price = db_read();
    cache_write($price);
    return $price;
}

// ---- implementação 2: o cache propaga --------------------------------------

// A aplicação só conhece esta camada; quem fala com o banco é ela.
final class WriteThroughCache
{
    public function __construct(private Closure $load, private Closure $save)
    {
    }

    public function put(int $price): void
    {
        ($this->save)($price); // síncrono: não confirma antes de o banco confirmar
        cache_write($price);
    }

    public function get(): int
    {
        global $stats;
        $hit = cached();
        if ($hit !== null) {
            $stats['hits']++;
            return $hit;
        }
        $stats['misses']++;
        $price = ($this->load)();
        cache_write($price);
        return $price;
    }
}

// ---- as três escritas da medição -------------------------------------------

function bench_db_only(int $price): void
{
    db_write($price, 2);
}

function bench_write_through(int $price): void
{
    db_write($price, 2);
    cache_write($price, BENCH_KEY);
}

// Confirma só com o cache: valor e marca de dirty numa viagem (ver ../write_back).
function bench_write_back(int $price): void
{
    global $rd, $stats;
    $stats['cache_writes']++;
    $rd->multi()->set(BENCH_KEY, $price)->sAdd(BENCH_DIRTY, 2)->exec();
}

// Roda a escrita e diz se ela falhou para o cliente.
function failed(string $write, int $price, ?Redis $cache = null): bool
{
    try {
        $write($price, $cache);
        return false;
    } catch (PDOException | RedisException) {
        return true;
    }
}

function median(array $values): float
{
    sort($values);
    $middle = intdiv(count($values), 2);
    return count($values) % 2 === 0 ? ($values[$middle - 1] + $values[$middle]) / 2 : $values[$middle];
}

// ---- preparação ------------------------------------------------------------

$pg->exec('DROP TABLE IF EXISTS wt_products');
$pg->exec(
    'CREATE TABLE wt_products (id int PRIMARY KEY, name text NOT NULL, '
    . 'price_cents int NOT NULL CHECK (price_cents >= 0))'
);
$pg->exec("INSERT INTO wt_products VALUES (1, 'teclado', 10000), (2, 'mouse', 5000)");
$rd->del(KEY, BENCH_KEY, BENCH_DIRTY);

echo "Write-through · Redis + PostgreSQL\n";

echo "\n== 1. A aplicação escreve nos dois: só confirma depois do banco e do cache ==\n";
write_through(11000);
check(db_read() === 11000 && cached() === 11000, 'write_through(11000) retornou com o banco e o cache em 11000');
reset_stats();
$prices = [];
for ($i = 0; $i < 10; $i++) {
    $prices[] = read();
}
check(
    array_unique($prices) === [11000] && $stats['hits'] === 10 && $stats['db_reads'] === 0,
    'as 10 leituras seguintes são hit com 11000: 0 consultas ao banco'
);
$pttl = $rd->pttl(KEY);
$rd->del(KEY);
check(
    $pttl > 0 && $pttl <= TTL_MS && read() === 11000 && $stats['db_reads'] === 1 && cached() === 11000,
    'a chave tem TTL; sem ela, a leitura vai ao banco (1 consulta) e repopula o cache'
);

echo "\n== 2. O cache propaga: a aplicação só fala com a camada de cache ==\n";
$cache = new WriteThroughCache(db_read(...), db_write(...));
$cache->put(12000);
check(db_read() === 12000 && cached() === 12000, 'cache.put(12000) retornou com o banco e o cache em 12000');
reset_stats();
check($cache->get() === 12000 && $stats['db_reads'] === 0, 'cache.get() devolve 12000 sem consulta ao banco');

echo "\n== 3. O custo: a escrita espera as duas viagens ==\n";
$writes = [
    'direto no banco' => 'bench_db_only',
    'write-through' => 'bench_write_through',
    'write-back' => 'bench_write_back',
];
$trips = [];
foreach ($writes as $name => $write) {
    reset_stats();
    $write(5000);
    $trips[$name] = [$stats['db_writes'], $stats['cache_writes']];
}
check(
    $trips === ['direto no banco' => [1, 0], 'write-through' => [1, 1], 'write-back' => [0, 1]],
    'idas por escrita: direto no banco = 1 ao banco; write-through = 1 ao banco + 1 ao cache; write-back = 1 ao cache'
);
echo '    ' . ROUNDS . " escritas de cada tipo, intercaladas (mediana por escrita)\n";
$samples = array_fill_keys(array_keys($writes), []);
for ($i = 0; $i < ROUNDS; $i++) {
    foreach ($writes as $name => $write) {
        $started = hrtime(true);
        $write(5000 + $i);
        $samples[$name][] = (hrtime(true) - $started) / 1e6;
    }
}
$median = array_map('median', $samples);
printf("    ~ %-16s%6.2f ms\n", 'direto no banco', $median['direto no banco']);
foreach (['write-through', 'write-back'] as $name) {
    printf(
        "    ~ %-16s%6.2f ms   %.1fx a escrita direto no banco\n",
        $name,
        $median[$name],
        $median[$name] / $median['direto no banco']
    );
}
check(
    $median['write-back'] < $median['direto no banco'] && $median['write-back'] < $median['write-through'],
    'write-back, que confirma só com o cache, é o mais rápido; write-through paga o banco inteiro'
);

echo "\n== 4. Falha no meio: a ordem das duas escritas importa ==\n";
echo "    ordem cache → banco\n";
check(
    failed('write_cache_first', -500) && cached() === -500 && db_read() === 12000,
    'o banco recusa -500 (CHECK): o cliente recebe erro, mas o cache ficou com -500'
);
check(read() === -500, 'os leitores recebem do cache um preço que o banco nunca aceitou');
cache_write(12000);
check(
    failed('write_cache_first', 12500, $dead) && cached() === 12000 && db_read() === 12000,
    'o cache está fora do ar: a escrita para antes do banco e nada muda'
);
echo "    ordem banco → cache\n";
check(
    failed('write_through', -500) && cached() === 12000 && db_read() === 12000,
    'o banco recusa -500 (CHECK): a escrita para antes do cache e nada muda'
);
$started = hrtime(true);
$cacheDown = failed('write_through', 13000, $dead);
$downMs = (hrtime(true) - $started) / 1e6;
check(
    $cacheDown && db_read() === 13000 && cached() === 12000,
    'o cache cai depois do COMMIT: o cliente recebe erro com o banco em 13000 e o cache em 12000'
);
printf("    ~ essa escrita levou %.0f ms para falhar\n", $downMs);
$left = $rd->pttl(KEY);
check($left > 0 && $left <= TTL_MS, 'esse 12000 é velho, mas já foi verdade, e tem TTL para sair');

$rd->del(KEY, BENCH_KEY, BENCH_DIRTY);
echo "\nOK: $checks conferências\n";
