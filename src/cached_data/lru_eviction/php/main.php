<?php

/**
 * Expulsão por recência (LRU) · PHP
 *
 * Prova, nesta ordem:
 *   1. a política LRU em poucas linhas (capacidade 4): sai o item usado há
 *      mais tempo, não o que entrou primeiro;
 *   2. Redis com a política padrão (noeviction): memória cheia é erro OOM na
 *      escrita, e nenhuma chave sai;
 *   3. Redis com allkeys-lru: as chaves lidas por último sobrevivem e as frias
 *      saem, mas a escolha é aproximada (por amostragem), não exata;
 *   4. o mesmo com maxmemory-samples 10: a aproximação melhora;
 *   5. allkeys-lru com tudo gravado e lido dentro do mesmo segundo: o Redis não
 *      distingue quem foi usado por último;
 *   6. allkeys-random: ter sido lida não protege ninguém;
 *   7. volatile-lru sem nenhuma chave com TTL: volta o erro OOM.
 *
 * ATENÇÃO: o programa troca maxmemory, maxmemory-policy e maxmemory-samples do
 * servidor inteiro e restaura os valores originais no fim, mesmo em erro. Rode
 * só no Redis descartável do docker-compose: allkeys-lru expulsa chaves de
 * qualquer prefixo, não só as deste exemplo.
 *
 * Linhas com "~" trazem números que mudam a cada execução.
 *
 * Rodar: tools/run src/cached_data/lru_eviction/php/main.php
 */

declare(strict_types=1);

const PREFIX = 'lru_eviction:';
const HOT = 300;
const OLD = 600;
const MID = 600;
const FRESH = 600;            // o grupo "new"
const PAUSE_US = 1_200_000;   // o relógio de recência do Redis conta em segundos
define('VALUE', str_repeat('x', 1024)); // 1 KiB por chave

$failed = false;

function check(bool $ok, string $message): void
{
    global $failed;
    $failed = $failed || !$ok;
    echo '    ' . ($ok ? '✔' : '✘') . " $message\n";
}

/** LRU em memória. O array do PHP guarda a ordem de inserção: do menos recente ao mais recente. */
final class LRUCache
{
    /** @var array<string, string> */
    private array $items = [];

    public function __construct(private int $capacity)
    {
    }

    public function get(string $key): ?string
    {
        if (!array_key_exists($key, $this->items)) {
            return null;
        }
        $value = $this->items[$key];
        unset($this->items[$key]);    // usar é virar o mais recente:
        $this->items[$key] = $value;  // sai do lugar e volta para o fim
        return $value;
    }

    /** Guarda o item e devolve a chave expulsa, se houve. */
    public function put(string $key, string $value): ?string
    {
        $evicted = null;
        if (array_key_exists($key, $this->items)) {
            unset($this->items[$key]);
        } elseif (count($this->items) >= $this->capacity) {
            $evicted = (string) array_key_first($this->items); // sai o menos recente
            unset($this->items[$evicted]);
        }
        $this->items[$key] = $value;
        return $evicted;
    }

    public function order(): string
    {
        return implode(' ', array_reverse(array_keys($this->items))); // do mais recente ao menos recente
    }
}

function inMemory(): void
{
    echo "1. A política em memória: LRU com capacidade 4 (ordem: do mais recente ao menos recente)\n";
    $cache = new LRUCache(4);
    foreach (['A', 'B', 'C', 'D'] as $key) {
        $cache->put($key, strtolower($key));
    }
    echo "   put A, B, C, D    ordem: {$cache->order()}\n";
    foreach (['C', 'B', 'A'] as $key) {
        $cache->get($key);
    }
    echo "   get C, B, A       ordem: {$cache->order()}\n";
    $first = $cache->put('E', 'e');
    echo "   put E             ordem: {$cache->order()}    expulso: $first\n";
    $cache->get('B');
    $second = $cache->put('F', 'f');
    echo "   get B; put F      ordem: {$cache->order()}    expulso: $second\n";
    check($first === 'D', 'E entrou e D saiu: era o menos recente, embora tenha entrado depois de A, B e C');
    check($second === 'C', 'F entrou e C saiu: a leitura de B o salvou');
    check($cache->order() === 'F B E A', 'ficaram F B E A');
    check($cache->get('D') === null, 'pedir D agora é miss');
}

$redis = new Redis();
$redis->connect(getenv('REDIS_HOST') ?: 'localhost', (int) (getenv('REDIS_PORT') ?: 56379));
$redis->setOption(Redis::OPT_SCAN, Redis::SCAN_RETRY); // o scan() só devolve vazio quando acabou

function keyName(string $group, int $i): string
{
    return PREFIX . "$group:$i";
}

/** @return list<string> */
function keysOf(string $group, int $total): array
{
    return array_map(fn (int $i) => keyName($group, $i), range(0, $total - 1));
}

/** @return list<string> */
function ownKeys(): array
{
    global $redis;
    $keys = [];
    $cursor = null;
    while ($page = $redis->scan($cursor, PREFIX . '*', 1000)) {
        array_push($keys, ...$page);
    }
    return $keys;
}

function clear(): void
{
    global $redis;
    foreach (ownKeys() as $name) {
        $redis->unlink($name);
    }
}

function setting(string $name): string
{
    global $redis;
    return $redis->config('GET', $name)[$name];
}

function configure(string $name, string|int $value): void
{
    global $redis;
    $redis->config('SET', $name, (string) $value);
}

function usedMemory(): int
{
    global $redis;
    return (int) $redis->info('memory')['used_memory'];
}

function evictedKeys(): int
{
    global $redis;
    return (int) $redis->info('stats')['evicted_keys'];
}

function alive(string $group, int $total): int
{
    global $redis;
    return $redis->exists(keysOf($group, $total));
}

function start(string $policy, int $samples): void
{
    clear();
    configure('maxmemory', 0); // sem limite enquanto os dados são carregados
    configure('maxmemory-policy', $policy);
    configure('maxmemory-samples', $samples);
}

/** Limite 1 MiB acima do uso atual; grava chaves sem TTL até o servidor recusar. */
function fillUntilError(string $policy): void
{
    global $redis;
    start($policy, 5);
    $before = evictedKeys();
    configure('maxmemory', usedMemory() + 1024 * 1024);
    $written = 0;
    $error = '';
    while ($written < 5000 && $error === '') {
        try {
            $redis->set(keyName('k', $written), VALUE);
            $written++;
        } catch (RedisException $e) {
            $error = $e->getMessage(); // o phpredis devolve o texto da resposta de erro inteiro
        }
    }
    echo "   maxmemory = memória em uso + 1 MiB; SET de 1 KiB, sem TTL, até falhar\n";
    echo "   ~ escritas aceitas antes do erro: $written\n";
    echo "   erro: $error\n";
    check($error === "OOM command not allowed when used memory > 'maxmemory'.", 'a escrita foi recusada com o erro OOM');
    check(evictedKeys() === $before && alive('k', $written) === $written, 'nenhuma chave foi expulsa: todas as aceitas continuam lá');
    check($redis->get(keyName('k', 0)) === VALUE, 'a leitura continua funcionando com a memória cheia');
}

/**
 * Grava hot e old, depois mid, depois lê as hot. Devolve há quantos segundos cada grupo está sem uso.
 *
 * @return array{old: int, mid: int, hot: int}
 */
function load(string $policy, int $samples, int $pauseUs): array
{
    global $redis;
    start($policy, $samples);
    for ($i = 0; $i < HOT; $i++) {
        $redis->set(keyName('hot', $i), VALUE);
    }
    for ($i = 0; $i < OLD; $i++) {
        $redis->set(keyName('old', $i), VALUE);
    }
    usleep($pauseUs);
    for ($i = 0; $i < MID; $i++) {
        $redis->set(keyName('mid', $i), VALUE);
    }
    usleep($pauseUs);
    for ($i = 0; $i < HOT; $i++) {
        $redis->get(keyName('hot', $i));
    }
    $idle = [];
    foreach (['old', 'mid', 'hot'] as $group) {
        $idle[$group] = $redis->object('idletime', keyName($group, 0));
    }
    return $idle;
}

/**
 * Carrega os três grupos, enche a memória e devolve quem sobrou (em %) e a ociosidade antes da pressão.
 *
 * @return array{0: array{hot: int, mid: int, old: int, new: int}, 1: array{old: int, mid: int, hot: int}}
 */
function survival(string $policy, int $samples, int $pauseUs = PAUSE_US): array
{
    global $redis;
    $idle = load($policy, $samples, $pauseUs);
    // sem pausa, a carga tem de caber num segundo do relógio do Redis: repete até caber
    for ($try = 0; $try < 20 && $pauseUs === 0 && $idle['old'] !== 0; $try++) {
        $idle = load($policy, $samples, $pauseUs);
    }
    $before = evictedKeys();
    configure('maxmemory', usedMemory()); // cheio: cada chave nova obriga outra a sair
    for ($i = 0; $i < FRESH; $i++) {
        $redis->set(keyName('new', $i), VALUE);
    }
    $evicted = evictedKeys() - $before;
    $left = ['hot' => alive('hot', HOT), 'mid' => alive('mid', MID), 'old' => alive('old', OLD), 'new' => alive('new', FRESH)];
    $pct = [
        'hot' => intdiv($left['hot'] * 100, HOT),
        'mid' => intdiv($left['mid'] * 100, MID),
        'old' => intdiv($left['old'] * 100, OLD),
        'new' => intdiv($left['new'] * 100, FRESH),
    ];
    $wait = $pauseUs > 0 ? 'pausa; ' : '';
    echo '   grava ' . HOT . ' hot e ' . OLD . " old; {$wait}grava " . MID . " mid; {$wait}lê as " . HOT . " hot\n";
    echo "   ~ segundos sem uso (OBJECT IDLETIME): old {$idle['old']}, mid {$idle['mid']}, hot {$idle['hot']}\n";
    echo '   maxmemory = memória em uso; entram ' . FRESH . " chaves novas\n";
    echo "   ~ expulsas pelo Redis: $evicted\n";
    echo "   ~ sobreviveram: hot {$left['hot']}/" . HOT . " ({$pct['hot']}%), mid {$left['mid']}/" . MID . " ({$pct['mid']}%), "
        . "old {$left['old']}/" . OLD . " ({$pct['old']}%), new {$left['new']}/" . FRESH . " ({$pct['new']}%)\n";
    return [$pct, $idle];
}

/** @return array{hot: int, mid: int, old: int, new: int} */
function lru(int $samples): array
{
    [$pct, $idle] = survival('allkeys-lru', $samples);
    check($idle['old'] > $idle['mid'] && $idle['mid'] > $idle['hot'], 'antes da pressão: old está há mais tempo sem uso que mid, e mid que hot');
    check($pct['hot'] >= 95 && $pct['new'] >= 95, 'as lidas por último (hot) e as recém-gravadas (new) sobrevivem: 95% ou mais');
    check($pct['mid'] - $pct['old'] >= 20, 'entre as nunca lidas, as mais antigas (old) saem bem mais que as mid');
    check(0 < $pct['old'] && $pct['mid'] < 100, 'é aproximado: um LRU exato teria tirado todas as old antes da primeira mid');
    return $pct;
}

echo "Expulsão por recência (LRU)\n\n";
inMemory();

$names = ['maxmemory', 'maxmemory-policy', 'maxmemory-samples'];
$original = [];
foreach ($names as $name) {
    $original[$name] = setting($name);
}
try {
    echo "\n2. Redis sem expulsão: maxmemory-policy noeviction\n";
    echo "   configuração encontrada: maxmemory {$original['maxmemory']}, "
        . "maxmemory-policy {$original['maxmemory-policy']}, maxmemory-samples {$original['maxmemory-samples']}\n";
    fillUntilError('noeviction');

    echo "\n3. Redis com maxmemory-policy allkeys-lru (maxmemory-samples 5)\n";
    $five = lru(5);

    echo "\n4. allkeys-lru com maxmemory-samples 10\n";
    $ten = lru(10);
    check($ten['old'] < $five['old'], 'com 10 amostras sobram menos old do que com 5: mais perto do LRU exato');

    echo "\n5. allkeys-lru sem as pausas: tudo gravado e lido dentro do mesmo segundo\n";
    [$same, $idle] = survival('allkeys-lru', 5, 0);
    check($idle['old'] === 0, 'os três grupos foram gravados e lidos no mesmo segundo do relógio do Redis');
    check($same['hot'] <= 90 && abs($same['hot'] - $same['old']) <= 15, 'dentro do mesmo segundo a recência não conta: hot sai na mesma proporção que old');

    echo "\n6. Redis com maxmemory-policy allkeys-random\n";
    [$rnd] = survival('allkeys-random', 5);
    check($rnd['hot'] <= 90 && abs($rnd['hot'] - $rnd['old']) <= 15, 'ter sido lida não protege: hot e old sobrevivem na mesma proporção');

    echo "\n7. Redis com maxmemory-policy volatile-lru e nenhuma chave com TTL\n";
    fillUntilError('volatile-lru');
} finally {
    foreach ($names as $name) {
        configure($name, $original[$name]);
    }
    clear();
}

echo "\n8. Limpeza\n";
$restored = true;
foreach ($names as $name) {
    $restored = $restored && setting($name) === $original[$name];
}
check($restored, 'configuração original do Redis restaurada');
check(count(ownKeys()) === 0, 'nenhuma chave ' . PREFIX . '* ficou no servidor');
exit($failed ? 1 : 0);
