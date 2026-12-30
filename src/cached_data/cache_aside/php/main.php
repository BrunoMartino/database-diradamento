<?php
// Cache-aside · PHP (phpredis + PDO)
//
// A aplicação lê do Redis; no miss, lê do PostgreSQL e grava no cache com TTL;
// na escrita, grava no banco e apaga a chave. O programa conta hits, misses e
// consultas ao banco, reproduz em ordem controlada a janela de inconsistência
// (o leitor atrasado grava o valor velho depois da invalidação) e mede o que
// cada mitigação muda: TTL curto, valor versionado e double-delete.
//
// Rodar: tools/run src/cached_data/cache_aside/php/main.php
declare(strict_types=1);

const TTL_MS = 30_000;           // TTL de trabalho: toda chave nasce com prazo
const BUG_TTL_MS = 1_000;        // TTL da seção 2: quanto dura o dado velho de uma invalidação esquecida
const SHORT_TTL_MS = 300;        // TTL curto da seção 6
const TOMBSTONE_TTL_MS = 1_000;  // por quanto tempo a lápide da seção 7 guarda a versão
const DELAY_MS = 200;            // atraso da segunda remoção do double-delete
const KEY = 'cache_aside:product:1';

$pg = new PDO(
    sprintf('pgsql:host=%s;port=%s;dbname=lab', getenv('PG_HOST') ?: 'localhost', getenv('PG_PORT') ?: '55432'),
    'lab',
    'lab',
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC],
);
$rd = new Redis();
$rd->connect(getenv('REDIS_HOST') ?: 'localhost', (int) (getenv('REDIS_PORT') ?: 56379));

$stats = ['hits' => 0, 'misses' => 0, 'db_reads' => 0, 'cache_sets' => 0];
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
    $stats = ['hits' => 0, 'misses' => 0, 'db_reads' => 0, 'cache_sets' => 0];
}

function sleep_ms(int $ms): void
{
    usleep($ms * 1000);
}

// ---- banco: a fonte da verdade ---------------------------------------------

function db_get(): array
{
    global $pg, $stats;
    $stats['db_reads']++;
    return $pg->query('SELECT id, name, price_cents, version FROM ca_products WHERE id = 1')->fetch();
}

function db_update(int $price): array
{
    global $pg;
    $stmt = $pg->prepare(
        'UPDATE ca_products SET price_cents = ?, version = version + 1 WHERE id = 1 '
        . 'RETURNING id, name, price_cents, version'
    );
    $stmt->execute([$price]);
    return $stmt->fetch();
}

// ---- cache -----------------------------------------------------------------

function cache_set(array $product, int $ttlMs): bool
{
    global $rd, $stats;
    $stats['cache_sets']++;
    $rd->set(KEY, json_encode($product), ['px' => $ttlMs]);
    return true;
}

// O que está no cache agora, sem contar como leitura da aplicação.
// phpredis devolve false (e não null) quando a chave não existe.
function cache_peek(): ?array
{
    global $rd;
    $raw = $rd->get(KEY);
    return $raw === false ? null : json_decode($raw, true);
}

// Só grava se a versão que chega não for menor que a que já está na chave.
// GET, comparação e SET rodam como um comando só dentro do Redis.
const SET_IF_NEWER = <<<'LUA'
local current = redis.call('GET', KEYS[1])
if current and cjson.decode(current).version > tonumber(ARGV[1]) then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2], 'PX', ARGV[3])
return 1
LUA;

function set_if_newer(int $version, string $payload, int $ttlMs): int
{
    global $rd;
    return $rd->eval(SET_IF_NEWER, [KEY, $version, $payload, $ttlMs], 1);
}

function cache_set_versioned(array $product, int $ttlMs): bool
{
    global $stats;
    $stats['cache_sets']++;
    return set_if_newer($product['version'], json_encode($product), $ttlMs) === 1;
}

// ---- o padrão --------------------------------------------------------------

// Leitura cache-aside: cache primeiro; no miss, banco e depois cache.
function get_product(int $ttlMs = TTL_MS, string $populate = 'cache_set'): array
{
    global $stats;
    $cached = cache_peek();
    if ($cached !== null && empty($cached['tombstone'])) { // lápide (seção 7) conta como miss
        $stats['hits']++;
        return $cached;
    }
    $stats['misses']++;
    $product = db_get();
    $populate($product, $ttlMs);
    return $product;
}

function invalidate(array $product): void
{
    global $rd;
    $rd->del(KEY);
}

function invalidate_with_tombstone(array $product): void
{
    $tombstone = ['version' => $product['version'], 'tombstone' => true];
    set_if_newer($product['version'], json_encode($tombstone), TOMBSTONE_TTL_MS);
}

// Escrita cache-aside: grava no banco e apaga a chave.
function update_price(int $price): array
{
    $product = db_update($price);
    invalidate($product);
    return $product;
}

// A janela, passo a passo: A lê o valor velho, B grava e invalida, A popula o cache.
function race(int $newPrice, int $ttlMs, string $invalidate = 'invalidate', string $populate = 'cache_set'): array
{
    global $rd;
    $rd->del(KEY);
    if ($rd->get(KEY) !== false) {                 // [leitor A]   GET: miss
        throw new RuntimeException('a chave deveria estar vazia');
    }
    $old = db_get();                               // [leitor A]   SELECT: valor velho, ainda fora do cache
    $invalidate(db_update($newPrice));             // [escritor B] UPDATE + invalidação
    $stored = $populate($old, $ttlMs);             // [leitor A]   grava no cache o que tinha lido
    return [$old, $stored];
}

function peek_price(): ?int
{
    return cache_peek()['price_cents'] ?? null;
}

// ---- preparação ------------------------------------------------------------

$pg->exec('DROP TABLE IF EXISTS ca_products');
$pg->exec(
    'CREATE TABLE ca_products (id int PRIMARY KEY, name text NOT NULL, '
    . 'price_cents int NOT NULL, version int NOT NULL DEFAULT 1)'
);
$pg->exec("INSERT INTO ca_products (id, name, price_cents) VALUES (1, 'teclado', 10000)");
$rd->del(KEY);

echo "Cache-aside · Redis + PostgreSQL\n";

echo "\n== 1. Leitura: miss na primeira vez, hit nas seguintes ==\n";
$first = get_product();
echo "    leitura 1: miss, foi ao banco e gravou no cache (preço {$first['price_cents']})\n";
for ($i = 0; $i < 9; $i++) {
    get_product();
}
echo "    leituras 2 a 10: vieram do cache\n";
check(
    $stats === ['hits' => 9, 'misses' => 1, 'db_reads' => 1, 'cache_sets' => 1],
    '10 leituras = 1 miss, 9 hits e 1 consulta ao banco'
);

echo "\n== 2. TTL: toda chave nasce com prazo ==\n";
$pttl = $rd->pttl(KEY);
check($pttl > 0 && $pttl <= TTL_MS, 'a chave tem TTL: PTTL entre 1 e ' . TTL_MS . ' ms');
$rd->del(KEY);
get_product(BUG_TTL_MS);
db_update(12000);
echo '    chave regravada com TTL de ' . BUG_TTL_MS . " ms; outro sistema muda o preço no banco e não invalida\n";
check(get_product(BUG_TTL_MS)['price_cents'] === 10000, 'o cache serve 10000 com o banco em 12000');
sleep_ms(BUG_TTL_MS + 100);
check(
    get_product(BUG_TTL_MS)['price_cents'] === 12000,
    'passado o TTL a leitura dá miss e traz 12000: o dado velho durou no máximo ' . BUG_TTL_MS . ' ms'
);
$rd->set(KEY, json_encode(db_get())); // o erro: SET sem expiração
db_update(12500);
sleep_ms(BUG_TTL_MS + 100);
check(
    $rd->pttl(KEY) === -1 && get_product()['price_cents'] === 12000,
    'a mesma chave sem TTL (PTTL = -1) continua servindo 12000 com o banco em 12500'
);

echo "\n== 3. Escrita: grava no banco e apaga a chave ==\n";
update_price(13000);
check($rd->exists(KEY) === 0, 'depois de update_price(13000) a chave não existe no cache');
reset_stats();
check(
    get_product()['price_cents'] === 13000 && $stats['misses'] === 1,
    'a leitura seguinte dá miss, lê 13000 do banco e repopula'
);
check(get_product()['price_cents'] === 13000 && $stats['hits'] === 1, 'a leitura depois dela é hit com 13000');

echo "\n== 4. Por que apagar a chave em vez de atualizar o valor ==\n";
echo "    atualizando o cache na escrita, com dois escritores em ordem trocada:\n";
echo "    [A] UPDATE 14000   [B] UPDATE 15000   [B] SET 15000   [A] SET 14000\n";
$fromA = db_update(14000);
$fromB = db_update(15000);
cache_set($fromB, TTL_MS);
cache_set($fromA, TTL_MS);
check(
    db_get()['price_cents'] === 15000 && peek_price() === 14000,
    'banco em 15000, cache em 14000: ficou no cache a escrita mais antiga'
);
echo "    apagando a chave, na mesma ordem:\n";
echo "    [A] UPDATE 14000   [B] UPDATE 15000   [B] DEL   [A] DEL\n";
db_update(14000);
db_update(15000);
$rd->del(KEY);
$rd->del(KEY);
check(
    $rd->exists(KEY) === 0 && get_product()['price_cents'] === 15000,
    'a chave não existe; o próximo leitor lê 15000 do banco'
);
reset_stats();
foreach ([15100, 15200, 15300, 15400, 15500] as $price) {
    cache_set(db_update($price), TTL_MS);
}
$setsUpdating = $stats['cache_sets'];
reset_stats();
foreach ([15600, 15700, 15800, 15900, 16000] as $price) {
    update_price($price);
}
check(
    $setsUpdating === 5 && $stats['cache_sets'] === 0,
    '5 escritas sem leitura entre elas: atualizando, 5 valores gravados no cache e nunca lidos; apagando, 0'
);

echo "\n== 5. A janela de inconsistência, em ordem controlada ==\n";
echo "    [leitor A]   GET: miss\n";
echo "    [leitor A]   SELECT: preço 16000 (ainda não gravou no cache)\n";
echo "    [escritor B] UPDATE preço = 17000 e DEL da chave\n";
echo "    [leitor A]   SET com o 16000 que tinha lido\n";
race(17000, TTL_MS);
check(
    db_get()['price_cents'] === 17000 && peek_price() === 16000,
    'banco em 17000, cache em 16000: a invalidação de B já passou'
);
reset_stats();
$prices = [];
for ($i = 0; $i < 5; $i++) {
    $prices[] = get_product()['price_cents'];
}
check(
    array_unique($prices) === [16000] && $stats['hits'] === 5 && $stats['db_reads'] === 0,
    'as 5 leituras seguintes são hit com 16000; nenhuma vai ao banco'
);
check(
    $rd->pttl(KEY) > TTL_MS - 1000,
    'e continua assim até o TTL: faltam mais de ' . intdiv(TTL_MS - 1000, 1000) . ' s'
);

echo "\n== 6. Mitigação: TTL curto ==\n";
echo '    a mesma corrida, com TTL de ' . SHORT_TTL_MS . " ms\n";
race(18000, SHORT_TTL_MS);
$started = hrtime(true);
check(get_product(SHORT_TTL_MS)['price_cents'] === 17000, 'logo depois da corrida o cache serve 17000');
while (get_product(SHORT_TTL_MS)['price_cents'] !== 18000) {
    sleep_ms(10);
}
$staleMs = (int) round((hrtime(true) - $started) / 1e6);
echo "    ~ o preço velho foi servido por $staleMs ms\n";
check(
    $staleMs >= SHORT_TTL_MS - 50 && $staleMs <= SHORT_TTL_MS + 700,
    'o preço velho some sozinho: a janela tem o tamanho do TTL, não é fechada'
);

echo "\n== 7. Mitigação: versionar o valor ==\n";
echo "    o valor leva a versão da linha; um script só grava se a versão não for menor que a da chave\n";
[$old, $stored] = race(19000, TTL_MS, 'invalidate', 'cache_set_versioned');
check(
    $stored && peek_price() === 18000,
    'invalidando com DEL não sobra versão para comparar: o 18000 do leitor atrasado entra'
);
[$old, $stored] = race(20000, TTL_MS, 'invalidate_with_tombstone', 'cache_set_versioned');
$left = cache_peek();
check(
    !$stored && ($left['tombstone'] ?? false) === true && $left['version'] === $old['version'] + 1,
    "invalidando com lápide (versão {$left['version']}), o script recusa o 19000 de versão {$old['version']}"
);
reset_stats();
$fresh = get_product(TTL_MS, 'cache_set_versioned');
check(
    $fresh['price_cents'] === 20000 && $stats['misses'] === 1 && peek_price() === 20000,
    'a lápide conta como miss: o próximo leitor lê 20000 do banco e grava por cima dela'
);
echo '    limite: um leitor mais lento que o TTL da lápide (' . TOMBSTONE_TTL_MS . " ms) não acha versão para comparar\n";
$rd->del(KEY);
$old = db_get();                                   // [leitor A]   miss e SELECT: 20000
invalidate_with_tombstone(db_update(20500));       // [escritor B] UPDATE + lápide
sleep_ms(TOMBSTONE_TTL_MS + 100);
$stored = cache_set_versioned($old, TTL_MS);       // [leitor A]   grava depois de a lápide expirar
check(
    $stored && peek_price() === 20000 && db_get()['price_cents'] === 20500,
    'a lápide expirou e o 20000 atrasado entrou no cache com o banco em 20500'
);

echo "\n== 8. Mitigação: double-delete ==\n";
echo "    [leitor A]   GET: miss; SELECT: preço 20500\n";
echo "    [escritor B] UPDATE preço = 21000 e DEL (primeira remoção)\n";
echo "    [leitor A]   SET com o 20500 que tinha lido\n";
race(21000, TTL_MS);
check(peek_price() === 20500, 'entre as duas remoções o cache serve 20500');
sleep_ms(DELAY_MS);
echo '    [escritor B] DEL de novo, ' . DELAY_MS . " ms depois\n";
check(
    $rd->del(KEY) === 1 && get_product()['price_cents'] === 21000,
    'a segunda remoção apagou o valor velho; o próximo leitor lê 21000'
);
echo "    limite: um leitor mais lento que o atraso grava depois da segunda remoção\n";
$rd->del(KEY);
$old = db_get();                                   // [leitor A]   miss e SELECT: 21000
invalidate(db_update(22000));                      // [escritor B] UPDATE + DEL
sleep_ms(DELAY_MS);
$removed = $rd->del(KEY);                          // [escritor B] segunda remoção: não havia nada
cache_set($old, TTL_MS);                           // [leitor A]   SET atrasado
check(
    $removed === 0 && peek_price() === 21000 && db_get()['price_cents'] === 22000,
    'a segunda remoção não achou nada, e o 21000 voltou ao cache com o banco em 22000'
);
check($rd->pttl(KEY) > TTL_MS - 1000, 'esse valor velho só sai no TTL');

$rd->del(KEY);
echo "\nOK: $checks conferências\n";
