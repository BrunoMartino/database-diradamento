<?php
// Cache stampede · PHP (phpredis + ext-memcached + PDO, pcntl_fork)
//
// Uma chave quente expira e 50 requisições simultâneas dão miss ao mesmo tempo.
// O programa conta quantas consultas chegam ao PostgreSQL sem proteção e com
// cada mitigação: lock de recomputação (esperando ou servindo o valor velho),
// refresh antecipado, jitter no TTL e cache negativo. A contagem é feita no
// banco: a função cs_load_report avança a sequence cs_db_calls a cada chamada.
//
// Concorrência: um processo por requisição (pcntl_fork), cada um com as
// próprias conexões, largando juntos de uma barreira guardada no Redis.
//
// Rodar: tools/run src/cached_data/cache_stampede/php/main.php
declare(strict_types=1);

const N = 50;                    // requisições simultâneas
const QUERY_S = 0.4;             // quanto custa a consulta cara
const TTL_MS = 30_000;           // TTL do valor no cache
const LOCK_TTL_MS = 5_000;       // expiração do lock: maior que o tempo de recalcular
const EARLY_TTL_MS = 5_000;      // seção 4: TTL da chave...
const REFRESH_BELOW_MS = 2_000;  // ...que é renovada quando faltar menos que isto
const ALMOST_EXPIRED_MS = 1_500; // ...e quanto falta para ela expirar quando as requisições chegam
const KEYS = 200;                // seção 5: chaves gravadas no mesmo instante
const BASE_TTL_MS = 600;
const JITTER_MS = 300;
const TICK_MS = 50;
const NEGATIVE_TTL_MS = 1_000;   // seção 6: TTL curto do "não existe"

const KEY = 'cache_stampede:report:1';
const FRESH = KEY . ':fresh';    // enquanto existir, o valor de KEY é considerado novo
const LOCK = 'cache_stampede:lock:report:1';
const MISSING_KEY = 'cache_stampede:report:999';
const MC_LOCK = 'cache_stampede_lock';
const READY = 'cache_stampede:ready';
const GO = 'cache_stampede:go';
const RESULTS = 'cache_stampede:results';

$pg = null;
$rd = null;
$checks = 0;

function connect(): void
{
    global $pg, $rd;
    $pg = new PDO(
        sprintf('pgsql:host=%s;port=%s;dbname=lab', getenv('PG_HOST') ?: 'localhost', getenv('PG_PORT') ?: '55432'),
        'lab',
        'lab',
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
    );
    $rd = new Redis();
    $rd->connect(getenv('REDIS_HOST') ?: 'localhost', (int) (getenv('REDIS_PORT') ?: 56379));
}

function memcached(): Memcached
{
    $mc = new Memcached();
    $mc->addServer(getenv('MEMCACHED_HOST') ?: 'localhost', (int) (getenv('MEMCACHED_PORT') ?: 51211));
    return $mc;
}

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

function sleep_ms(float $ms): void
{
    usleep((int) max(0, $ms * 1000));
}

// ---- banco: a consulta cara, contada no próprio banco ----------------------

function load_report(int $id = 1, float $seconds = QUERY_S): ?string
{
    global $pg;
    $stmt = $pg->prepare('SELECT cs_load_report(?, ?)');
    $stmt->execute([$id, $seconds]);
    return $stmt->fetchColumn();
}

// Quantas consultas chegaram ao banco desde a última contagem.
function db_calls(): int
{
    global $pg;
    $count = $pg->query('SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM cs_db_calls')->fetchColumn();
    $pg->query("SELECT setval('cs_db_calls', 1, false)");
    return (int) $count;
}

// ---- as estratégias: cada uma devolve [de onde veio, valor] ----------------

function unprotected(): array
{
    global $rd;
    $cached = $rd->get(KEY); // phpredis devolve false quando a chave não existe
    if ($cached !== false) {
        return ['cache', $cached];
    }
    $value = load_report();
    $rd->set(KEY, $value, ['px' => TTL_MS]);
    return ['banco', $value];
}

// Lock de recomputação: SET NX com expiração. Devolve o token de quem ganhou.
function acquire(): ?string
{
    global $rd;
    $token = bin2hex(random_bytes(16));
    return $rd->set(LOCK, $token, ['nx', 'px' => LOCK_TTL_MS]) ? $token : null;
}

// Só apaga o lock se ele ainda for de quem pede (o token confere).
const RELEASE = <<<'LUA'
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
LUA;

function release(string $token): int
{
    global $rd;
    return $rd->eval(RELEASE, [LOCK, $token], 1);
}

// Só quem tem o lock chega aqui: consulta o banco, grava no cache e libera.
function recompute(string $token, int $ttlMs = TTL_MS, int $freshMs = 0): string
{
    global $rd;
    $value = load_report();
    $rd->set(KEY, $value, ['px' => $ttlMs]);
    if ($freshMs > 0) {
        $rd->set(FRESH, 1, ['px' => $freshMs]);
    }
    release($token);
    return $value;
}

function lock_and_wait(): array
{
    global $rd;
    $cached = $rd->get(KEY);
    if ($cached !== false) {
        return ['cache', $cached];
    }
    $token = acquire();
    if ($token !== null) {
        return ['banco', recompute($token)];
    }
    $deadline = hrtime(true) + LOCK_TTL_MS * 1_000_000;
    while (hrtime(true) < $deadline) { // perdeu o lock: espera o valor aparecer
        sleep_ms(20);
        $value = $rd->get(KEY);
        if ($value !== false) {
            return ['espera', $value];
        }
    }
    return ['banco', load_report()]; // o dono do lock sumiu: vai ao banco
}

function lock_and_serve_stale(): array
{
    global $rd;
    [$value, $fresh] = $rd->mGet([KEY, FRESH]);
    if ($value !== false && $fresh !== false) {
        return ['cache', $value];
    }
    $token = acquire();
    if ($token !== null) {
        return ['banco', recompute($token, TTL_MS, intdiv(TTL_MS, 2))];
    }
    if ($value !== false) {
        return ['velho', $value]; // perdeu o lock: responde com o que tem
    }
    return lock_and_wait();
}

function early_refresh(): array
{
    global $rd;
    [$value, $remaining] = $rd->pipeline()->get(KEY)->pttl(KEY)->exec();
    if ($value === false) {
        return lock_and_wait();
    }
    if ($remaining < REFRESH_BELOW_MS) {
        $token = acquire();
        if ($token !== null) { // um só renova, antes de a chave expirar
            return ['banco', recompute($token, EARLY_TTL_MS)];
        }
    }
    return ['cache', $value];
}

// Busca por id; com $negative, o "não existe" também vai para o cache.
function find(int $id, bool $negative): ?string
{
    global $rd;
    $key = "cache_stampede:report:$id";
    $cached = $rd->get($key);
    if ($cached !== false) {
        return $cached === '' ? null : $cached; // string vazia é o "não existe" cacheado
    }
    $value = load_report($id, 0);
    if ($value !== null) {
        $rd->set($key, $value, ['px' => TTL_MS]);
    } elseif ($negative) {
        $rd->set($key, '', ['px' => NEGATIVE_TTL_MS]);
    }
    return $value;
}

// add só grava se a chave não existir; quem perde recebe false (RES_NOTSTORED).
function memcached_lock(): array
{
    return [memcached()->add(MC_LOCK, 'token', 5) ? 'ganhou' : 'já existe', ''];
}

// ---- concorrência ----------------------------------------------------------

// N requisições ao mesmo tempo. Devolve [de onde veio, valor, milissegundos] de cada uma.
function simultaneous(string $request): array
{
    global $pg, $rd;
    $pg = null;     // conexão não atravessa fork: o pai fecha as suas...
    $rd->close();
    $pids = [];
    for ($i = 0; $i < N; $i++) {
        $pid = pcntl_fork();
        if ($pid === 0) {
            connect();  // ...e cada filho abre as próprias
            $rd->incr(READY);
            while (!$rd->exists(GO)) {
                usleep(1000);
            }
            $started = hrtime(true);
            [$source, $value] = $request();
            $rd->rPush(RESULTS, json_encode([$source, $value, (hrtime(true) - $started) / 1e6]));
            exit(0);
        }
        $pids[] = $pid;
    }
    connect();
    while ((int) $rd->get(READY) < N) {
        usleep(1000);
    }
    $rd->set(GO, 1);    // barreira: os N largam juntos
    foreach ($pids as $pid) {
        pcntl_waitpid($pid, $status);
    }
    $results = array_map(fn (string $row): array => json_decode($row), $rd->lRange(RESULTS, 0, -1));
    $rd->del(READY, GO, RESULTS);
    return $results;
}

function count_source(array $results, string $source): int
{
    return count(array_filter($results, fn (array $r): bool => $r[0] === $source));
}

function median_ms(array $results, string $source): float
{
    $values = array_column(array_filter($results, fn (array $r): bool => $r[0] === $source), 2);
    sort($values);
    return $values[intdiv(count($values), 2)];
}

function expire_hot_key(): void
{
    global $rd;
    $rd->set(KEY, 'report v1', ['px' => 100]);
    $rd->del(FRESH, LOCK);
    sleep_ms(150);
    db_calls();
}

// Grava KEYS chaves no mesmo instante e lê todas a cada TICK_MS; cada miss é uma consulta.
//
// Devolve quantas chaves expiram no intervalo mais cheio (pelo PEXPIRETIME de cada uma), o
// maior número de consultas numa leitura, quantas leituras tiveram miss e o total de consultas.
function expiry_peak(bool $jitter): array
{
    global $pg, $rd;
    $keys = array_map(fn (int $id): string => "cache_stampede:jitter:$id", range(1, KEYS));
    [$seconds, $micros] = $rd->time();
    $nowMs = (int) $seconds * 1000 + intdiv((int) $micros, 1000);
    $pipe = $rd->pipeline();
    foreach ($keys as $key) {
        $ttlMs = BASE_TTL_MS + ($jitter ? random_int(-JITTER_MS, JITTER_MS) : 0);
        $pipe->set($key, 'v', ['pxat' => $nowMs + $ttlMs]); // expiração absoluta: mesmo TTL, mesmo milissegundo
    }
    $pipe->exec();
    $pipe = $rd->pipeline();
    foreach ($keys as $key) {
        $pipe->pexpiretime($key);
    }
    $slots = array_count_values(
        array_map(fn (int $expiresAt): int => intdiv($expiresAt - $nowMs, TICK_MS), $pipe->exec())
    );
    $perTick = [];
    $started = hrtime(true);
    for ($tick = 1; $tick < intdiv(BASE_TTL_MS + JITTER_MS, TICK_MS) + 4; $tick++) {
        sleep_ms($tick * TICK_MS - (hrtime(true) - $started) / 1e6);
        $missing = array_keys($rd->mGet($keys), false, true);
        if ($missing === []) {
            continue;
        }
        $ids = '{' . implode(',', array_map(fn (int $i): int => $i + 1, $missing)) . '}';
        $pg->prepare('SELECT count(cs_load_report(id, 0)) FROM unnest(?::int[]) AS id')->execute([$ids]);
        $pipe = $rd->pipeline();
        foreach ($missing as $i) {
            $pipe->set($keys[$i], 'v', ['px' => TTL_MS]);
        }
        $pipe->exec();
        $perTick[] = count($missing);
    }
    $rd->del($keys);
    return [max($slots), max($perTick), count($perTick), db_calls()];
}

// ---- preparação ------------------------------------------------------------

connect();
$pg->exec('DROP TABLE IF EXISTS cs_reports');
$pg->exec('DROP SEQUENCE IF EXISTS cs_db_calls');
$pg->exec('CREATE TABLE cs_reports (id int PRIMARY KEY, body text NOT NULL)');
$pg->exec("INSERT INTO cs_reports SELECT g, 'report v1' FROM generate_series(1, " . KEYS . ') g');
$pg->exec('CREATE SEQUENCE cs_db_calls'); // contador: não bloqueia e não espera commit
$pg->exec(<<<'SQL'
CREATE OR REPLACE FUNCTION cs_load_report(p_id int, p_seconds float) RETURNS text AS $$
DECLARE
    v_body text;
BEGIN
    PERFORM nextval('cs_db_calls');  -- conta a consulta
    PERFORM pg_sleep(p_seconds);     -- a parte cara
    SELECT body INTO v_body FROM cs_reports WHERE id = p_id;
    RETURN v_body;                   -- NULL quando o id não existe
END;
$$ LANGUAGE plpgsql
SQL);
$rd->del(KEY, FRESH, LOCK, MISSING_KEY, READY, GO, RESULTS);
memcached()->delete(MC_LOCK);

echo "Cache stampede · Redis + Memcached + PostgreSQL\n";

echo "\n== 1. Sem proteção: a chave quente expira e todos vão ao banco ==\n";
printf("    %d requisições simultâneas; a consulta leva %.0f ms\n", N, QUERY_S * 1000);
expire_hot_key();
$results = simultaneous('unprotected');
check(
    count_source($results, 'banco') === N && db_calls() === N,
    sprintf('as %1$d deram miss e as %1$d foram ao banco: %1$d consultas para o mesmo valor', N)
);

echo "\n== 2. Lock de recomputação: um recalcula, os outros esperam ==\n";
expire_hot_key();
$results = simultaneous('lock_and_wait');
check(
    count_source($results, 'banco') === 1
        && count_source($results, 'espera') + count_source($results, 'cache') === N - 1,
    '1 requisição ganhou o lock (SET NX PX) e foi ao banco; as outras ' . (N - 1) . ' esperaram e leram do cache'
);
check(db_calls() === 1, '1 consulta ao banco em vez de ' . N);
printf("    ~ quem esperou respondeu em %.0f ms (mediana)\n", median_ms($results, 'espera'));
$rd->set(LOCK, 'dono que morreu', ['nx', 'px' => 400]);
$blocked = acquire() === null;
sleep_ms(500);
$token = acquire();
check(
    $blocked && $token !== null,
    'o lock expira: quem ganhou morreu sem liberar e, passados os 400 ms da expiração, outro consegue o lock'
);
check(
    release('dono que morreu') === 0 && $rd->get(LOCK) === $token,
    'o dono antigo tenta liberar com o token dele: o script não apaga o lock do novo dono'
);
release($token);

echo "\n== 3. Lock de recomputação: os outros servem o valor velho ==\n";
$pg->exec("UPDATE cs_reports SET body = 'report v2' WHERE id = 1");
$rd->set(KEY, 'report v1', ['px' => TTL_MS]); // o valor continua no cache, mas FRESH já expirou
$rd->del(FRESH);
db_calls();
$results = simultaneous('lock_and_serve_stale');
check(
    count_source($results, 'banco') === 1
        && count_source($results, 'velho') + count_source($results, 'cache') === N - 1,
    '1 requisição recalculou; as outras ' . (N - 1) . ' responderam sem esperar'
);
check(
    db_calls() === 1 && $rd->get(KEY) === 'report v2',
    '1 consulta ao banco, e o cache ficou com o valor novo'
);
$stale = array_filter($results, fn (array $r): bool => $r[0] === 'velho');
check(
    count($stale) > 0 && array_unique(array_column($stale, 1)) === ['report v1'],
    "quem não esperou recebeu 'report v1', o valor velho"
);
printf(
    "    ~ %d receberam o valor velho em %.0f ms (mediana); quem recalculou levou %.0f ms\n",
    count($stale),
    median_ms($results, 'velho'),
    median_ms($results, 'banco')
);

echo "\n== 4. Refresh antecipado: renovar antes de expirar ==\n";
echo '    TTL de ' . EARLY_TTL_MS . ' ms; quem lê com menos de ' . REFRESH_BELOW_MS . " ms restantes tenta renovar\n";
$rd->set(KEY, 'report v2', ['px' => ALMOST_EXPIRED_MS]);
echo '    a chave está a ' . ALMOST_EXPIRED_MS . " ms de expirar\n";
db_calls();
$results = simultaneous('early_refresh');
check(
    count_source($results, 'banco') === 1 && count_source($results, 'cache') === N - 1 && db_calls() === 1,
    '1 requisição renovou a chave (1 consulta); as outras ' . (N - 1) . ' foram hit e nenhuma deu miss'
);
$results = simultaneous('early_refresh');
check(
    $rd->pttl(KEY) > REFRESH_BELOW_MS && count_source($results, 'cache') === N && db_calls() === 0,
    sprintf('a chave voltou a ter mais de %d ms: outras %2$d requisições, %2$d hits e 0 consultas', REFRESH_BELOW_MS, N)
);

echo "\n== 5. Jitter no TTL: expirações espalhadas ==\n";
echo '    ' . KEYS . ' chaves gravadas no mesmo instante e lidas a cada ' . TICK_MS . " ms; cada miss é uma consulta\n";
[$fullest, $peak, $reads, $total] = expiry_peak(false);
check(
    $fullest === KEYS && $peak === KEYS && $reads === 1 && $total === KEYS,
    sprintf(
        'TTL de %d ms para todas: as %2$d expiram no mesmo intervalo e viram %2$d consultas numa leitura só',
        BASE_TTL_MS,
        KEYS
    )
);
[$fullest, $peak, $reads, $total] = expiry_peak(true);
printf(
    "    ~ TTL de %d ± %d ms: no máximo %d chaves expiram no mesmo intervalo; "
    . "pico de %d consultas numa leitura, em %d leituras com miss\n",
    BASE_TTL_MS,
    JITTER_MS,
    $fullest,
    $peak,
    $reads
);
check(
    $fullest <= intdiv(KEYS, 2) && $total === KEYS,
    'com jitter, menos da metade das chaves expira no mesmo intervalo; o total continua ' . KEYS . ' consultas'
);

echo "\n== 6. Cache negativo: cachear o \"não existe\" ==\n";
$notFound = 0;
for ($i = 0; $i < 20; $i++) {
    $notFound += find(999, false) === null ? 1 : 0;
}
check(
    $notFound === 20 && db_calls() === 20,
    'sem cache negativo: 20 buscas por um id que não existe, 20 consultas ao banco'
);
$notFound = 0;
for ($i = 0; $i < 20; $i++) {
    $notFound += find(999, true) === null ? 1 : 0;
}
check(
    $notFound === 20 && db_calls() === 1,
    'com cache negativo (TTL de ' . NEGATIVE_TTL_MS . ' ms): 20 buscas, 1 consulta'
);
$pg->exec("INSERT INTO cs_reports VALUES (999, 'report 999')");
check(
    find(999, true) === null && db_calls() === 0,
    'a linha é criada no banco e o cache continua respondendo "não existe"'
);
sleep_ms(NEGATIVE_TTL_MS + 100);
check(find(999, true) === 'report 999', 'passado o TTL curto, a busca encontra a linha');

echo "\n== 7. Memcached: add como lock de recomputação ==\n";
$results = simultaneous('memcached_lock');
check(
    count_source($results, 'ganhou') === 1 && count_source($results, 'já existe') === N - 1,
    N . ' tentativas simultâneas de add na mesma chave: 1 ganhou, ' . (N - 1) . ' receberam "já existe"'
);

$rd->del(KEY, FRESH, LOCK, MISSING_KEY);
memcached()->delete(MC_LOCK);
echo "\nOK: $checks conferências\n";
