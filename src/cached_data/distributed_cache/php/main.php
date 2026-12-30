<?php

/**
 * Cache distribuído · PHP
 *
 * Três instâncias da aplicação (A, B e C, a que acabou de subir) leem e alteram
 * preços de produtos. A fonte da verdade é o PostgreSQL. O mesmo roteiro roda
 * com três caches:
 *
 *   1. local       um array na memória de cada instância
 *   2. Redis       um servidor, compartilhado por todas
 *   3. Memcached   idem
 *
 * Prova que, com cache local, a instância B continua servindo o preço velho
 * depois que A o alterou, e que a instância nova começa com miss em tudo; com
 * o cache distribuído, o que uma popula as outras aproveitam e a invalidação
 * feita por uma vale para todas. No fim mede o preço disso: a leitura do cache
 * deixou de ser um acesso à memória do processo e virou uma viagem de rede.
 *
 * Linhas com "~" trazem números que mudam a cada execução.
 *
 * Rodar: tools/run src/cached_data/distributed_cache/php/main.php
 */

declare(strict_types=1);

const TABLE = 'distributed_cache_products';
const PREFIX = 'distributed_cache:';
const TTL = 60; // segundos; toda chave do cache compartilhado expira sozinha
const READS = 2000;
const PROBES = 500;

$failed = false;

function check(bool $ok, string $message): void
{
    global $failed;
    $failed = $failed || !$ok;
    echo '    ' . ($ok ? '✔' : '✘') . " $message\n";
}

$db = new PDO(
    sprintf('pgsql:host=%s;port=%s;dbname=lab', getenv('PG_HOST') ?: 'localhost', getenv('PG_PORT') ?: '55432'),
    'lab',
    'lab',
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
);

/** O que a instância precisa de um cache; get devolve null no miss. */
interface Cache
{
    public function get(string $key): ?string;
    public function set(string $key, string $value): void;
    public function delete(string $key): void;
}

/** Vive na memória do processo: cada instância tem o seu. */
final class LocalCache implements Cache
{
    /** @var array<string, string> */
    private array $data = [];

    public function get(string $key): ?string
    {
        return $this->data[$key] ?? null;
    }

    public function set(string $key, string $value): void
    {
        $this->data[$key] = $value;
    }

    public function delete(string $key): void
    {
        unset($this->data[$key]);
    }
}

/** Cada instância abre a sua conexão, mas o servidor é o mesmo. */
final class RedisCache implements Cache
{
    private Redis $client;

    public function __construct()
    {
        $this->client = new Redis();
        $this->client->connect(getenv('REDIS_HOST') ?: 'localhost', (int) (getenv('REDIS_PORT') ?: 56379));
    }

    public function get(string $key): ?string
    {
        $value = $this->client->get(PREFIX . $key); // no phpredis o miss é false
        return $value === false ? null : $value;
    }

    public function set(string $key, string $value): void
    {
        $this->client->setex(PREFIX . $key, TTL, $value);
    }

    public function delete(string $key): void
    {
        $this->client->del(PREFIX . $key);
    }
}

final class MemcachedCache implements Cache
{
    private Memcached $client;

    public function __construct()
    {
        $this->client = new Memcached();
        $this->client->addServer(getenv('MEMCACHED_HOST') ?: 'localhost', (int) (getenv('MEMCACHED_PORT') ?: 51211));
    }

    public function get(string $key): ?string
    {
        $value = $this->client->get(PREFIX . $key);
        // O miss também é false; o código do resultado separa "não achei" de falha de rede.
        if ($value === false && $this->client->getResultCode() !== Memcached::RES_NOTFOUND) {
            throw new RuntimeException($this->client->getResultMessage());
        }
        return $value === false ? null : $value;
    }

    public function set(string $key, string $value): void
    {
        $this->client->set(PREFIX . $key, $value, TTL);
    }

    public function delete(string $key): void
    {
        $this->client->delete(PREFIX . $key);
    }
}

/** Uma instância da aplicação: lê pelo cache e, no miss, vai ao banco. */
final class Instance
{
    public int $hits = 0;
    public int $misses = 0;

    public function __construct(public string $name, public Cache $cache)
    {
    }

    public function price(int $product): int
    {
        global $db;
        $cached = $this->cache->get("price:$product");
        if ($cached !== null) {
            $this->hits++;
            return (int) $cached;
        }
        $this->misses++; // miss: uma ida ao banco, e o resultado fica guardado
        $select = $db->prepare('SELECT price_cents FROM ' . TABLE . ' WHERE id = ?');
        $select->execute([$product]);
        $price = (int) $select->fetchColumn();
        $this->cache->set("price:$product", (string) $price);
        return $price;
    }

    public function changePrice(int $product, int $price): void
    {
        global $db;
        $db->prepare('UPDATE ' . TABLE . ' SET price_cents = ? WHERE id = ?')->execute([$price, $product]);
        $this->cache->delete("price:$product"); // invalida no cache que esta instância enxerga
    }

    /**
     * @param list<int> $products
     * @return list<int>
     */
    public function read(string $text, array $products): array
    {
        [$hits, $misses] = [$this->hits, $this->misses];
        $prices = array_map(fn (int $product) => $this->price($product), $products);
        printf("   %s %s  (hits %d, misses %d)\n", $text, implode(', ', $prices), $this->hits - $hits, $this->misses - $misses);
        return $prices;
    }
}

/**
 * @param callable(): Cache $makeCache
 * @return array{0: list<int>, 1: Instance, 2: Instance, 3: Instance}
 */
function scenario(callable $makeCache): array
{
    global $db;
    $db->exec('UPDATE ' . TABLE . ' SET price_cents = 10000 WHERE id = 1');
    $cleaner = $makeCache();
    foreach ([1, 2, 3] as $product) {
        $cleaner->delete("price:$product");
    }
    [$a, $b] = [new Instance('A', $makeCache()), new Instance('B', $makeCache())];
    $a->read('A lê os produtos 1, 2 e 3      →', [1, 2, 3]);
    $b->read('B lê o produto 1               →', [1]);
    $a->changePrice(1, 12000);
    echo "   A muda o preço do produto 1 para 12000: UPDATE no banco e DELETE da chave no cache\n";
    $stale = $b->read('B lê o produto 1               →', [1]);
    $a->read('A lê o produto 1               →', [1]);
    $c = new Instance('C', $makeCache());
    $c->read('C, recém-iniciada, lê 1, 2 e 3 →', [1, 2, 3]);
    $total = $a->misses + $b->misses + $c->misses;
    echo "   idas ao banco: A {$a->misses}, B {$b->misses}, C {$c->misses}; $total no total, para 9 leituras\n";
    return [$stale, $a, $b, $c];
}

/** PROBES vezes: A guarda e apaga uma chave; B, por outra conexão, lê logo em seguida. */
function staleReads(Cache $a, Cache $b): int
{
    $stale = 0;
    for ($i = 0; $i < PROBES; $i++) {
        $a->set('probe', 'old');
        $a->delete('probe');
        if ($b->get('probe') !== null) {
            $stale++;
        }
    }
    return $stale;
}

/** @param callable(): Cache $makeCache */
function shared(string $name, callable $makeCache): void
{
    [$stale, $a, $b, $c] = scenario($makeCache);
    $probe = staleReads($a->cache, $b->cache);
    echo '   A guarda e apaga uma chave, B lê em seguida, ' . PROBES . " vezes: B achou a chave apagada $probe vezes\n";
    check($stale === [12000] && $b->misses === 1, 'B leu 12000: a invalidação feita por A valeu para B, que foi ao banco buscar o preço novo');
    check($b->hits === 1 && $a->hits === 1, "o que uma instância popula a outra aproveita: B achou no $name o que A guardou, e A o que B guardou");
    check($c->hits === 3 && $c->misses === 0, 'a instância nova já começa com hit: 3 leituras, nenhuma ida ao banco');
    check($a->misses + $b->misses + $c->misses === 4, '4 idas ao banco, contra 8 com cache local');
    check($probe === 0, 'quando o DELETE de uma instância retorna, nenhuma outra lê mais o valor apagado');
}

/** Mediana de 3 rodadas de READS chamadas de $read(), em microssegundos por leitura. */
function perReadUs(callable $read): float
{
    $rounds = [];
    for ($round = 0; $round < 3; $round++) {
        $started = hrtime(true);
        for ($i = 0; $i < READS; $i++) {
            $read();
        }
        $rounds[] = (hrtime(true) - $started) / READS / 1000;
    }
    sort($rounds);
    return $rounds[1];
}

$db->exec('DROP TABLE IF EXISTS ' . TABLE);
$db->exec('CREATE TABLE ' . TABLE . ' (id int PRIMARY KEY, name text NOT NULL, price_cents int NOT NULL)');
$db->exec('INSERT INTO ' . TABLE . " VALUES (1, 'keyboard', 10000), (2, 'mouse', 5000), (3, 'monitor', 80000)");
try {
    echo "Cache distribuído: local em cada instância ou compartilhado pela rede\n\n";

    echo "1. Cache local: cada instância com o seu, na memória do processo\n";
    [$stale, $a, $b, $c] = scenario(fn () => new LocalCache());
    check($stale === [10000] && $b->hits === 1, 'B serviu 10000 com o banco já em 12000: a invalidação de A não chegou ao cache de B');
    check($c->misses === 3, 'a instância nova começou fria: 3 leituras, 3 misses');
    check($a->misses + $b->misses + $c->misses === 8, '8 idas ao banco: cada instância paga o próprio miss para o mesmo dado');

    echo "\n2. Cache distribuído no Redis: uma cópia, vista por todas as instâncias\n";
    shared('Redis', fn () => new RedisCache());

    echo "\n3. Cache distribuído no Memcached\n";
    shared('Memcached', fn () => new MemcachedCache());

    echo "\n4. O custo: ler do cache virou uma viagem de rede (" . READS . " leituras da mesma chave, mediana de 3 rodadas)\n";
    $perCache = [];
    foreach ([new LocalCache(), new RedisCache(), new MemcachedCache()] as $cache) {
        $cache->set('price:1', '12000');
        $perCache[] = perReadUs(fn () => $cache->get('price:1'));
    }
    [$local, $inRedis, $inMemcached] = $perCache;
    $select = $db->prepare('SELECT price_cents FROM ' . TABLE . ' WHERE id = ?');
    $inDb = perReadUs(function () use ($select) {
        $select->execute([1]);
        $select->fetchColumn();
    });
    printf("   ~ por leitura: local %.3f µs, Redis %.1f µs, Memcached %.1f µs\n", $local, $inRedis, $inMemcached);
    printf("   ~ em relação ao local: Redis %.0fx, Memcached %.0fx\n", $inRedis / $local, $inMemcached / $local);
    printf("   ~ a mesma leitura direto no PostgreSQL, por chave primária: %.1f µs, %.1fx o Redis\n", $inDb, $inDb / $inRedis);
    check($inRedis > $local && $inMemcached > $local, 'a leitura remota custa mais que a leitura na memória do processo');
} finally {
    foreach ([new RedisCache(), new MemcachedCache()] as $cache) {
        foreach ([1, 2, 3] as $product) {
            $cache->delete("price:$product");
        }
    }
    $db->exec('DROP TABLE IF EXISTS ' . TABLE);
}
exit($failed ? 1 : 0);
