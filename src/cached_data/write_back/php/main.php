<?php
// Write-back · PHP (phpredis + ext-memcached + PDO)
//
// A escrita é confirmada assim que entra no Redis. A chave fica marcada como
// dirty e vai para o PostgreSQL depois, em lote (flush). O programa conta os
// UPDATEs que chegam ao banco (100 escritas na mesma chave viram 1), mostra o
// que o flush precisa cuidar (escrita no meio do flush, falha do lote) e a
// perda: a escrita confirmada some se o cache morrer antes do flush.
//
// A morte do cache é simulada apagando as chaves write_back:*, para não derrubar
// o Redis dos outros exemplos. A morte de verdade está em ../_real_crash.sh.
//
// Rodar: tools/run src/cached_data/write_back/php/main.php
declare(strict_types=1);

const TTL_MS = 30_000;                     // TTL das chaves limpas (cópia do que já está no banco)
const DIRTY = 'write_back:dirty';          // ids alterados no cache e ainda não gravados no banco
const FLUSHING = 'write_back:flushing';    // lote que o flush pegou e ainda não confirmou
const MC_DIRTY = 'write_back_dirty';

$pg = new PDO(
    sprintf('pgsql:host=%s;port=%s;dbname=lab', getenv('PG_HOST') ?: 'localhost', getenv('PG_PORT') ?: '55432'),
    'lab',
    'lab',
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION],
);
$rd = new Redis();
$rd->connect(getenv('REDIS_HOST') ?: 'localhost', (int) (getenv('REDIS_PORT') ?: 56379));
$mc = new Memcached();
$mc->addServer(getenv('MEMCACHED_HOST') ?: 'localhost', (int) (getenv('MEMCACHED_PORT') ?: 51211));
$mc->setOption(Memcached::OPT_COMPRESSION, false); // append não funciona com valor comprimido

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

function cache_key(int $id): string
{
    return "write_back:article:$id";
}

const ALL_KEYS = ['write_back:article:1', 'write_back:article:2', 'write_back:article:3', DIRTY, FLUSHING];

// ---- banco: views é o dado; updates conta quantos UPDATEs a linha recebeu ----

function db_row(int $id): array
{
    global $pg;
    $stmt = $pg->prepare('SELECT views, updates FROM wb_articles WHERE id = ?');
    $stmt->execute([$id]);
    return $stmt->fetch(PDO::FETCH_NUM);
}

function db_views(int $id): int
{
    return db_row($id)[0];
}

function db_update(int $id, int $views): void
{
    global $pg;
    $pg->prepare('UPDATE wb_articles SET views = ?, updates = updates + 1 WHERE id = ?')->execute([$views, $id]);
}

// ---- write-back ------------------------------------------------------------

// Confirma só com o cache: grava o valor (sem TTL) e marca a chave como dirty.
function write(int $id, int $views): void
{
    global $rd;
    $rd->multi()->set(cache_key($id), $views)->sAdd(DIRTY, $id)->exec();
}

// O valor no cache, ou null quando a chave não existe (phpredis devolve false).
function cached(int $id): ?int
{
    global $rd;
    $raw = $rd->get(cache_key($id));
    return $raw === false ? null : (int) $raw;
}

function read(int $id): int
{
    global $rd;
    $hit = cached($id);
    if ($hit !== null) {
        return $hit;
    }
    $views = db_views($id);
    $rd->set(cache_key($id), $views, ['px' => TTL_MS]);
    return $views;
}

// Flush, passo 1: troca atômica dirty → flushing e leitura dos valores do lote.
function take_dirty(): array
{
    global $rd;
    $rd->multi()
        ->sUnionStore(FLUSHING, FLUSHING, DIRTY) // junta o que sobrou de um flush que falhou
        ->del(DIRTY)
        ->exec();
    $ids = array_map('intval', $rd->sMembers(FLUSHING));
    sort($ids);
    $batch = [];
    foreach ($ids as $id) {
        $views = cached($id);
        if ($views !== null) {
            $batch[$id] = $views;
        }
    }
    return $batch;
}

// Flush, passo 2: uma transação, um UPDATE por chave dirty.
function write_batch(array $batch): void
{
    global $pg;
    $pg->beginTransaction();
    try {
        foreach ($batch as $id => $views) {
            db_update($id, $views);
        }
        $pg->commit();
    } catch (PDOException $error) {
        $pg->rollBack();
        throw $error;
    }
}

// A chave limpa volta a ter TTL, a não ser que tenha sido escrita de novo.
const EXPIRE_IF_CLEAN = <<<'LUA'
if redis.call('SISMEMBER', KEYS[2], ARGV[1]) == 0 then
  return redis.call('PEXPIRE', KEYS[1], ARGV[2])
end
return 0
LUA;

// Flush, passo 3: só depois do COMMIT o lote é esquecido.
function finish(array $batch): void
{
    global $rd;
    foreach (array_keys($batch) as $id) {
        $rd->eval(EXPIRE_IF_CLEAN, [cache_key($id), DIRTY, $id, TTL_MS], 2);
    }
    $rd->del(FLUSHING);
}

function flush_dirty(): int
{
    $batch = take_dirty();
    write_batch($batch);
    finish($batch);
    return count($batch);
}

function ms_since(int $started): float
{
    return (hrtime(true) - $started) / 1e6;
}

// ---- preparação ------------------------------------------------------------

$pg->exec('DROP TABLE IF EXISTS wb_articles');
$pg->exec(
    'CREATE TABLE wb_articles (id int PRIMARY KEY, title text NOT NULL, '
    . 'views int NOT NULL CHECK (views >= 0), updates int NOT NULL DEFAULT 0)'
);
$pg->exec(
    'INSERT INTO wb_articles (id, title, views) VALUES '
    . "(1, 'caching', 100), (2, 'indexing', 200), (3, 'locking', 300), (4, 'pooling', 0)"
);
$rd->del(ALL_KEYS);

echo "Write-back · Redis + PostgreSQL\n";

echo "\n== 1. A escrita é confirmada só com o cache ==\n";
write(1, 101);
check(
    cached(1) === 101 && db_row(1) === [100, 0],
    'write(1, 101) retornou: cache em 101, banco ainda em 100 e nenhum UPDATE'
);
check(
    $rd->sIsMember(DIRTY, 1) && $rd->pttl(cache_key(1)) === -1,
    'a chave está no conjunto dirty e não tem TTL: é a única cópia do valor novo'
);
check(read(1) === 101 && db_views(1) === 100, 'quem lê pelo cache vê 101; quem consulta o banco vê 100');

echo "\n== 2. Flush: as chaves dirty vão para o banco em lote ==\n";
write(2, 201);
write(3, 301);
check(
    flush_dirty() === 3 && [db_row(1), db_row(2), db_row(3)] === [[101, 1], [201, 1], [301, 1]],
    'o flush gravou as 3 chaves dirty numa transação: 1 UPDATE por linha'
);
$withTtl = true;
foreach ([1, 2, 3] as $id) {
    $pttl = $rd->pttl(cache_key($id));
    $withTtl = $withTtl && $pttl > 0 && $pttl <= TTL_MS;
}
check(
    $rd->sCard(DIRTY) === 0 && $rd->exists(FLUSHING) === 0 && $withTtl,
    'o conjunto dirty esvaziou e as chaves, agora cópias do banco, ganharam TTL'
);

echo "\n== 3. Escritas repetidas na mesma chave viram um UPDATE só ==\n";
$started = hrtime(true);
for ($views = 102; $views <= 201; $views++) {
    write(1, $views);
}
$cacheMs = ms_since($started);
$started = hrtime(true);
$flushed = flush_dirty();
$flushMs = ms_since($started);
check(
    $flushed === 1 && db_row(1) === [201, 2],
    'write-back: 100 escritas confirmadas, 1 UPDATE no banco (views = 201)'
);
$started = hrtime(true);
for ($views = 1; $views <= 100; $views++) {
    db_update(4, $views);
}
$directMs = ms_since($started);
check(db_row(4) === [100, 100], 'direto no banco: as mesmas 100 escritas são 100 UPDATEs');
printf(
    "    ~ 100 escritas no cache: %.0f ms, mais %.0f ms do flush; direto no banco: %.0f ms\n",
    $cacheMs,
    $flushMs,
    $directMs
);

echo "\n== 4. Escrita que chega no meio do flush ==\n";
echo "    flush ingênuo: lê o conjunto, grava no banco e só então apaga o conjunto\n";
write(1, 300);
$naive = [];
foreach ($rd->sMembers(DIRTY) as $member) {         // [flush]   SMEMBERS + GET: leu 300
    $naive[(int) $member] = cached((int) $member);
}
write(1, 301);                                      // [cliente] nova escrita, confirmada
write_batch($naive);                                // [flush]   UPDATE com o 300 que tinha lido
$rd->del(DIRTY);                                    // [flush]   apaga o conjunto, e a marca do 301 vai junto
check(
    cached(1) === 301 && db_views(1) === 300 && flush_dirty() === 0,
    'cache em 301, banco em 300 e nada marcado: o 301 confirmado não chega mais ao banco'
);
echo "    flush com troca atômica: o lote sai do conjunto antes de ser lido\n";
write(1, 400);
$batch = take_dirty();                              // [flush]   move dirty → flushing e lê 400
write(1, 401);                                      // [cliente] nova escrita: entra num conjunto dirty novo
write_batch($batch);                                // [flush]   UPDATE com 400
finish($batch);
check(
    db_views(1) === 400 && $rd->sIsMember(DIRTY, 1) && $rd->pttl(cache_key(1)) === -1,
    'banco em 400 e a chave continua dirty, sem TTL, por causa do 401'
);
check(flush_dirty() === 1 && db_views(1) === 401, 'o flush seguinte leva o 401 ao banco');

echo "\n== 5. Falha de flush: o banco só opina depois da confirmação ==\n";
write(2, -5);
write(3, 77);
echo "    write(2, -5) e write(3, 77) confirmadas; a tabela tem CHECK (views >= 0)\n";
try {
    flush_dirty();
    $flushFailed = false;
} catch (PDOException $error) {
    $flushFailed = $error->getCode() === '23514'; // check_violation
}
check(
    $flushFailed && db_views(2) === 201 && db_views(3) === 301,
    'o flush falha no CHECK e desfaz o lote: nem o 77, que era válido, chegou ao banco'
);
$left = $rd->sMembers(FLUSHING);
sort($left);
check($left === ['2', '3'], 'as duas chaves continuam no lote para a próxima tentativa');
write(2, 5);
check(
    flush_dirty() === 2 && db_views(2) === 5 && db_views(3) === 77,
    'corrigido o valor, o flush seguinte grava as duas'
);

echo "\n== 6. A perda: o cache morre antes do flush ==\n";
write(1, 500);
check(read(1) === 500 && db_views(1) === 401, 'write(1, 500) confirmada: cache em 500, banco em 401');
$rd->del(ALL_KEYS);
echo "    (simulação: as chaves write_back:* foram apagadas, como num Redis que reiniciou vazio)\n";
check(
    flush_dirty() === 0 && db_views(1) === 401 && read(1) === 401,
    'o flush não tem o que gravar e o banco continua em 401: a escrita confirmada sumiu'
);
$rd->multi()
    ->set(cache_key(1), 600, ['px' => 200]) // o erro: chave dirty com TTL
    ->sAdd(DIRTY, 1)
    ->exec();
usleep(300_000);
check(
    flush_dirty() === 0 && db_views(1) === 401,
    'chave dirty com TTL dá no mesmo: expirou antes do flush e o 600 confirmado sumiu'
);

echo "\n== 7. Memcached: o conjunto dirty não tem onde morar ==\n";
echo "    sem conjunto nem transação, a lista de ids vira uma string montada com append\n";
$mc->set(MC_DIRTY, '');
$mc->append(MC_DIRTY, '1,');
$mc->append(MC_DIRTY, '2,');
$taken = $mc->get(MC_DIRTY);                        // [flush]   get: leu "1,2,"
$mc->append(MC_DIRTY, '3,');                        // [cliente] marca a chave 3
$mc->delete(MC_DIRTY);                              // [flush]   delete: a marca da chave 3 vai junto
check(
    $taken === '1,2,' && $mc->get(MC_DIRTY) === false && $mc->getResultCode() === Memcached::RES_NOTFOUND,
    'ler e apagar são dois comandos: o flush levou "1,2," e a marca da chave 3 se perdeu'
);

$rd->del(ALL_KEYS);
echo "\nOK: $checks conferências\n";
