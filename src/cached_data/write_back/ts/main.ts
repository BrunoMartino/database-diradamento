// Write-back · TypeScript (node-redis + memjs + pg)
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
// Rodar: tools/run src/cached_data/write_back/ts/main.ts
import memjs from "memjs";
import pg from "pg";
import { createClient } from "redis";

const TTL_MS = 30_000; // TTL das chaves limpas (cópia do que já está no banco)
const DIRTY = "write_back:dirty"; // ids alterados no cache e ainda não gravados no banco
const FLUSHING = "write_back:flushing"; // lote que o flush pegou e ainda não confirmou
const MC_DIRTY = "write_back_dirty";

type Row = { views: number; updates: number };
type Batch = [id: number, views: number][];

const db = new pg.Client({
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab",
  password: "lab",
  database: "lab",
});
await db.connect();
const rd = createClient({
  socket: { host: process.env.REDIS_HOST ?? "localhost", port: Number(process.env.REDIS_PORT ?? 56379) },
});
await rd.connect();
const mc = memjs.Client.create(
  `${process.env.MEMCACHED_HOST ?? "localhost"}:${process.env.MEMCACHED_PORT ?? 51211}`,
);

let checks = 0;

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ não confere: ${msg}`);
    process.exit(1);
  }
  checks++;
  console.log(`    ✔ ${msg}`);
}

const key = (id: number): string => `write_back:article:${id}`;
const ALL_KEYS = [key(1), key(2), key(3), DIRTY, FLUSHING];
const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

// ---- banco: views é o dado; updates conta quantos UPDATEs a linha recebeu ----

async function dbRow(id: number): Promise<Row> {
  const { rows } = await db.query("SELECT views, updates FROM wb_articles WHERE id = $1", [id]);
  return rows[0];
}

const dbViews = async (id: number): Promise<number> => (await dbRow(id)).views;
const sameRow = async (id: number, views: number, updates: number): Promise<boolean> => {
  const row = await dbRow(id);
  return row.views === views && row.updates === updates;
};

async function dbUpdate(id: number, views: number): Promise<void> {
  await db.query("UPDATE wb_articles SET views = $1, updates = updates + 1 WHERE id = $2", [views, id]);
}

// ---- write-back ------------------------------------------------------------

// Confirma só com o cache: grava o valor (sem TTL) e marca a chave como dirty.
async function write(id: number, views: number): Promise<void> {
  await rd.multi().set(key(id), String(views)).sAdd(DIRTY, String(id)).exec();
}

// O valor no cache, ou null quando a chave não existe.
async function cached(id: number): Promise<number | null> {
  const raw = await rd.get(key(id));
  return raw === null ? null : Number(raw);
}

async function read(id: number): Promise<number> {
  const hit = await cached(id);
  if (hit !== null) return hit;
  const views = await dbViews(id);
  await rd.set(key(id), String(views), { PX: TTL_MS });
  return views;
}

// Flush, passo 1: troca atômica dirty → flushing e leitura dos valores do lote.
async function takeDirty(): Promise<Batch> {
  await rd
    .multi()
    .sUnionStore(FLUSHING, [FLUSHING, DIRTY]) // junta o que sobrou de um flush que falhou
    .del(DIRTY)
    .exec();
  const ids = (await rd.sMembers(FLUSHING)).map(Number).sort((a, b) => a - b);
  const values = ids.length > 0 ? await rd.mGet(ids.map(key)) : [];
  return ids.flatMap((id, i): Batch => (values[i] === null ? [] : [[id, Number(values[i])]]));
}

// Flush, passo 2: uma transação, um UPDATE por chave dirty.
async function writeBatch(batch: Batch): Promise<void> {
  await db.query("BEGIN");
  try {
    for (const [id, views] of batch) await dbUpdate(id, views);
    await db.query("COMMIT");
  } catch (error) {
    await db.query("ROLLBACK");
    throw error;
  }
}

// A chave limpa volta a ter TTL, a não ser que tenha sido escrita de novo.
const EXPIRE_IF_CLEAN = `
if redis.call('SISMEMBER', KEYS[2], ARGV[1]) == 0 then
  return redis.call('PEXPIRE', KEYS[1], ARGV[2])
end
return 0
`;

// Flush, passo 3: só depois do COMMIT o lote é esquecido.
async function finish(batch: Batch): Promise<void> {
  for (const [id] of batch) {
    await rd.eval(EXPIRE_IF_CLEAN, { keys: [key(id), DIRTY], arguments: [String(id), String(TTL_MS)] });
  }
  await rd.del(FLUSHING);
}

async function flush(): Promise<number> {
  const batch = await takeDirty();
  await writeBatch(batch);
  await finish(batch);
  return batch.length;
}

// ---- preparação ------------------------------------------------------------

await db.query("DROP TABLE IF EXISTS wb_articles");
await db.query(
  "CREATE TABLE wb_articles (id int PRIMARY KEY, title text NOT NULL, " +
    "views int NOT NULL CHECK (views >= 0), updates int NOT NULL DEFAULT 0)",
);
await db.query(
  "INSERT INTO wb_articles (id, title, views) VALUES " +
    "(1, 'caching', 100), (2, 'indexing', 200), (3, 'locking', 300), (4, 'pooling', 0)",
);
await rd.del(ALL_KEYS);

console.log("Write-back · Redis + PostgreSQL");

console.log("\n== 1. A escrita é confirmada só com o cache ==");
await write(1, 101);
check(
  (await cached(1)) === 101 && (await sameRow(1, 100, 0)),
  "write(1, 101) retornou: cache em 101, banco ainda em 100 e nenhum UPDATE",
);
check(
  (await rd.sIsMember(DIRTY, "1")) && (await rd.pTTL(key(1))) === -1,
  "a chave está no conjunto dirty e não tem TTL: é a única cópia do valor novo",
);
check(
  (await read(1)) === 101 && (await dbViews(1)) === 100,
  "quem lê pelo cache vê 101; quem consulta o banco vê 100",
);

console.log("\n== 2. Flush: as chaves dirty vão para o banco em lote ==");
await write(2, 201);
await write(3, 301);
check(
  (await flush()) === 3 && (await sameRow(1, 101, 1)) && (await sameRow(2, 201, 1)) && (await sameRow(3, 301, 1)),
  "o flush gravou as 3 chaves dirty numa transação: 1 UPDATE por linha",
);
let withTtl = true;
for (const id of [1, 2, 3]) {
  const pttl = await rd.pTTL(key(id));
  withTtl = withTtl && pttl > 0 && pttl <= TTL_MS;
}
check(
  (await rd.sCard(DIRTY)) === 0 && (await rd.exists(FLUSHING)) === 0 && withTtl,
  "o conjunto dirty esvaziou e as chaves, agora cópias do banco, ganharam TTL",
);

console.log("\n== 3. Escritas repetidas na mesma chave viram um UPDATE só ==");
let started = performance.now();
for (let views = 102; views <= 201; views++) await write(1, views);
const cacheMs = performance.now() - started;
started = performance.now();
const flushed = await flush();
const flushMs = performance.now() - started;
check(
  flushed === 1 && (await sameRow(1, 201, 2)),
  "write-back: 100 escritas confirmadas, 1 UPDATE no banco (views = 201)",
);
started = performance.now();
for (let views = 1; views <= 100; views++) await dbUpdate(4, views);
const directMs = performance.now() - started;
check(await sameRow(4, 100, 100), "direto no banco: as mesmas 100 escritas são 100 UPDATEs");
console.log(
  `    ~ 100 escritas no cache: ${cacheMs.toFixed(0)} ms, mais ${flushMs.toFixed(0)} ms do flush; ` +
    `direto no banco: ${directMs.toFixed(0)} ms`,
);

console.log("\n== 4. Escrita que chega no meio do flush ==");
console.log("    flush ingênuo: lê o conjunto, grava no banco e só então apaga o conjunto");
await write(1, 300);
const naive: Batch = [];
for (const member of await rd.sMembers(DIRTY)) {
  naive.push([Number(member), (await cached(Number(member)))!]); // [flush]   SMEMBERS + GET: leu 300
}
await write(1, 301); // [cliente] nova escrita, confirmada
await writeBatch(naive); // [flush]   UPDATE com o 300 que tinha lido
await rd.del(DIRTY); // [flush]   apaga o conjunto, e a marca do 301 vai junto
check(
  (await cached(1)) === 301 && (await dbViews(1)) === 300 && (await flush()) === 0,
  "cache em 301, banco em 300 e nada marcado: o 301 confirmado não chega mais ao banco",
);
console.log("    flush com troca atômica: o lote sai do conjunto antes de ser lido");
await write(1, 400);
const batch = await takeDirty(); // [flush]   move dirty → flushing e lê 400
await write(1, 401); // [cliente] nova escrita: entra num conjunto dirty novo
await writeBatch(batch); // [flush]   UPDATE com 400
await finish(batch);
check(
  (await dbViews(1)) === 400 && (await rd.sIsMember(DIRTY, "1")) && (await rd.pTTL(key(1))) === -1,
  "banco em 400 e a chave continua dirty, sem TTL, por causa do 401",
);
check((await flush()) === 1 && (await dbViews(1)) === 401, "o flush seguinte leva o 401 ao banco");

console.log("\n== 5. Falha de flush: o banco só opina depois da confirmação ==");
await write(2, -5);
await write(3, 77);
console.log("    write(2, -5) e write(3, 77) confirmadas; a tabela tem CHECK (views >= 0)");
const flushFailed = await flush().then(
  () => false,
  (error) => error.code === "23514", // check_violation
);
check(
  flushFailed && (await dbViews(2)) === 201 && (await dbViews(3)) === 301,
  "o flush falha no CHECK e desfaz o lote: nem o 77, que era válido, chegou ao banco",
);
check(
  (await rd.sMembers(FLUSHING)).sort().join(",") === "2,3",
  "as duas chaves continuam no lote para a próxima tentativa",
);
await write(2, 5);
check(
  (await flush()) === 2 && (await dbViews(2)) === 5 && (await dbViews(3)) === 77,
  "corrigido o valor, o flush seguinte grava as duas",
);

console.log("\n== 6. A perda: o cache morre antes do flush ==");
await write(1, 500);
check(
  (await read(1)) === 500 && (await dbViews(1)) === 401,
  "write(1, 500) confirmada: cache em 500, banco em 401",
);
await rd.del(ALL_KEYS);
console.log("    (simulação: as chaves write_back:* foram apagadas, como num Redis que reiniciou vazio)");
check(
  (await flush()) === 0 && (await dbViews(1)) === 401 && (await read(1)) === 401,
  "o flush não tem o que gravar e o banco continua em 401: a escrita confirmada sumiu",
);
await rd
  .multi()
  .set(key(1), "600", { PX: 200 }) // o erro: chave dirty com TTL
  .sAdd(DIRTY, "1")
  .exec();
await sleep(300);
check(
  (await flush()) === 0 && (await dbViews(1)) === 401,
  "chave dirty com TTL dá no mesmo: expirou antes do flush e o 600 confirmado sumiu",
);

console.log("\n== 7. Memcached: o conjunto dirty não tem onde morar ==");
console.log("    sem conjunto nem transação, a lista de ids vira uma string montada com append");
await mc.set(MC_DIRTY, "", {});
await mc.append(MC_DIRTY, "1,");
await mc.append(MC_DIRTY, "2,");
const taken = (await mc.get(MC_DIRTY)).value?.toString(); // [flush]   get: leu "1,2,"
await mc.append(MC_DIRTY, "3,"); // [cliente] marca a chave 3
await mc.delete(MC_DIRTY); // [flush]   delete: a marca da chave 3 vai junto
check(
  taken === "1,2," && (await mc.get(MC_DIRTY)).value === null,
  'ler e apagar são dois comandos: o flush levou "1,2," e a marca da chave 3 se perdeu',
);

await rd.del(ALL_KEYS);
console.log(`\nOK: ${checks} conferências`);
mc.close();
await rd.quit();
await db.end();
