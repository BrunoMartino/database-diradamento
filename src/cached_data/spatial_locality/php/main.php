<?php

/**
 * Localidade espacial · PHP
 *
 * Num miss, a aplicação já pagou a viagem ao banco. Este exemplo compara três
 * formas de aproveitá-la, com o PostgreSQL como fonte e o Redis como cache:
 *
 *   só o pedido            traz a linha pedida e mais nada
 *   pedido ± 2 vizinhos    pediu o 100, traz 98 a 102
 *   pedido + 4 seguintes   pediu o 100, traz 100 a 104
 *
 * e dois padrões de acesso, com 100 leituras cada:
 *
 *   sequencial   ids 1000 a 1099 em ordem: a aposta nos vizinhos paga
 *   aleatório    100 ids sorteados entre 1 e 10000: a aposta falha
 *
 * O resultado sai em contadores, não em tempo: idas ao banco, linhas trazidas,
 * hits, chaves que ficaram no cache e quantas delas ninguém leu.
 *
 * Rodar: tools/run src/cached_data/spatial_locality/php/main.php
 */

declare(strict_types=1);

const TABLE = 'spatial_locality_items';
const PREFIX = 'spatial_locality:';
const TTL = 60; // segundos
const ROWS = 10_000;
const READS = 100;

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
$cache = new Redis();
$cache->connect(getenv('REDIS_HOST') ?: 'localhost', (int) (getenv('REDIS_PORT') ?: 56379));
$cache->setOption(Redis::OPT_SCAN, Redis::SCAN_RETRY); // o scan() só devolve vazio quando acabou

/** @return list<string> */
function cachedKeys(): array
{
    global $cache;
    $keys = [];
    $cursor = null;
    while ($page = $cache->scan($cursor, PREFIX . '*', 1000)) {
        array_push($keys, ...$page);
    }
    return $keys;
}

function clear(): void
{
    global $cache;
    foreach (cachedKeys() as $name) {
        $cache->unlink($name);
    }
}

/**
 * Gerador congruente linear (MINSTD) com semente fixa: a mesma sequência nas quatro linguagens.
 *
 * @return list<int>
 */
function randomIds(): array
{
    $ids = [];
    $state = 42;
    for ($i = 0; $i < READS; $i++) {
        $state = $state * 48271 % 2147483647;
        $ids[] = $state % ROWS + 1;
    }
    return $ids;
}

/**
 * Lê os ids pelo cache; em cada miss traz do banco o intervalo [id - before, id + after].
 *
 * @param list<int> $ids
 * @return array{trips: int, rows: int, hits: int, cached: int, unread: int}
 */
function run(array $ids, int $before, int $after): array
{
    global $db, $cache;
    clear();
    $s = ['trips' => 0, 'rows' => 0, 'hits' => 0, 'cached' => 0, 'unread' => 0];
    $select = $db->prepare('SELECT id, payload FROM ' . TABLE . ' WHERE id BETWEEN ? AND ?');
    foreach ($ids as $item) {
        if ($cache->get(PREFIX . $item) !== false) { // no phpredis o miss é false
            $s['hits']++;
            continue;
        }
        $select->execute([$item - $before, $item + $after]);
        $rows = $select->fetchAll(PDO::FETCH_NUM);
        $s['trips']++;
        $s['rows'] += count($rows);
        $pipe = $cache->pipeline(); // todas as linhas numa viagem só ao cache
        foreach ($rows as [$id, $payload]) {
            $pipe->setex(PREFIX . $id, TTL, $payload);
        }
        $pipe->exec();
    }
    $s['cached'] = count(cachedKeys());
    $s['unread'] = $s['cached'] - count(array_unique($ids)); // no cache, mas ninguém pediu
    return $s;
}

/** @param array{trips: int, rows: int, hits: int, cached: int, unread: int} $s */
function line(string $label, array $s): void
{
    printf(
        "   %s  idas ao banco %3d · linhas trazidas %3d · hits %3d · chaves no cache %3d · nunca lidas %3d\n",
        $label, $s['trips'], $s['rows'], $s['hits'], $s['cached'], $s['unread'],
    );
}

/**
 * @param list<int> $ids
 * @return list<array{trips: int, rows: int, hits: int, cached: int, unread: int}>
 */
function scenario(array $ids): array
{
    [$exact, $around, $ahead] = [run($ids, 0, 0), run($ids, 2, 2), run($ids, 0, 4)];
    line('só o pedido          ', $exact);
    line('pedido ± 2 vizinhos  ', $around);
    line('pedido + 4 seguintes ', $ahead);
    return [$exact, $around, $ahead];
}

$db->exec('DROP TABLE IF EXISTS ' . TABLE);
$db->exec('CREATE TABLE ' . TABLE . ' (id int PRIMARY KEY, payload text NOT NULL)');
$db->exec('INSERT INTO ' . TABLE . " SELECT i, 'item ' || i FROM generate_series(1, " . ROWS . ') AS i');
try {
    echo "Localidade espacial: o que trazer junto num miss\n\n";
    echo 'Fonte: ' . TABLE . ', ' . ROWS . ' linhas no PostgreSQL. Cache: Redis. ' . READS . " leituras por cenário.\n\n";

    echo "1. Acesso sequencial: ids 1000 a 1099, em ordem\n";
    [$exact, $around, $ahead] = scenario(range(1000, 1000 + READS - 1));
    check($exact['trips'] === 100 && $exact['hits'] === 0, 'só o pedido: toda leitura é miss, 100 idas ao banco');
    check($around['trips'] === 34 && $around['hits'] === 66, '± 2 vizinhos: 34 idas, 1 a cada 3 leituras; as outras 66 viraram hit');
    check($around['rows'] === 170 && $around['cached'] === 104, 'mas dos 5 trazidos por ida só 3 eram novos: 170 linhas para 104 chaves');
    check($ahead['trips'] === 20 && $ahead['rows'] === 100 && $ahead['unread'] === 0, '+ 4 seguintes: 20 idas, 100 linhas, nenhuma sobra; a janela olha para onde a leitura vai');

    echo "\n2. Acesso aleatório: 100 ids sorteados entre 1 e 10000 (semente fixa)\n";
    [$exact, $around, $ahead] = scenario(randomIds());
    check($exact['trips'] === 100 && $exact['cached'] === 100, 'só o pedido: 100 idas, 100 chaves, todas lidas');
    check($around['trips'] === 96 && $around['hits'] === 4, '± 2 vizinhos: 96 idas; em 100 leituras, só 4 acharam um vizinho já trazido');
    check($around['rows'] === 480 && $around['unread'] === 376, 'para poupar 4 idas vieram 480 linhas: 376 das 476 chaves no cache nunca foram lidas');
    check($ahead['trips'] === 98 && $ahead['unread'] === 379, '+ 4 seguintes: 98 idas e 379 chaves nunca lidas; sem padrão, nenhuma janela acerta');
} finally {
    clear();
    $db->exec('DROP TABLE IF EXISTS ' . TABLE);
}

echo "\n3. Limpeza\n";
check(count(cachedKeys()) === 0, 'nenhuma chave ' . PREFIX . '* ficou no Redis');
exit($failed ? 1 : 0);
