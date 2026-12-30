// Write-through · TypeScript (node-redis + pg)
//
// A escrita só é confirmada depois de gravada no PostgreSQL e no Redis, então a
// leitura seguinte acha o valor novo no cache sem ir ao banco. O programa mostra
// as duas implementações (a aplicação escreve nos dois; uma camada de cache
// propaga), mede a latência contra escrever só no banco e contra write-back, e
// provoca falha no meio das duas escritas para mostrar que a ordem importa.
//
// Rodar: tools/run src/cached_data/write_through/ts/main.ts
import pg from "pg";
import { createClient } from "redis";

const TTL_MS = 30_000; // mesmo no write-through toda chave nasce com prazo
const ROUNDS = 200; // escritas de cada tipo na medição de latência
const KEY = "write_through:product:1";
const BENCH_KEY = "write_through:product:2";
const BENCH_DIRTY = "write_through:dirty";

const db = new pg.Client({
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab",
  password: "lab",
  database: "lab",
});
await db.connect();
const redisHost = process.env.REDIS_HOST ?? "localhost";
const rd = createClient({ socket: { host: redisHost, port: Number(process.env.REDIS_PORT ?? 56379) } });
await rd.connect();
// Cache fora do ar: um cliente apontado para uma porta fechada. Todo comando
// falha de verdade, sem derrubar o Redis que os outros exemplos usam. Sem
// reconnectStrategy: false, o node-redis segura o comando numa fila enquanto
// tenta reconectar, e a escrita fica esperando em vez de falhar.
const dead = createClient({ socket: { host: redisHost, port: 1, reconnectStrategy: false } });
dead.on("error", () => {});
await dead.connect().catch(() => {});
type Cache = typeof rd;

const stats = { hits: 0, misses: 0, dbReads: 0, dbWrites: 0, cacheWrites: 0 };
let checks = 0;

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ não confere: ${msg}`);
    process.exit(1);
  }
  checks++;
  console.log(`    ✔ ${msg}`);
}

const resetStats = (): void =>
  void Object.assign(stats, { hits: 0, misses: 0, dbReads: 0, dbWrites: 0, cacheWrites: 0 });

// ---- banco e cache ---------------------------------------------------------

async function dbRead(): Promise<number> {
  stats.dbReads++;
  const { rows } = await db.query("SELECT price_cents FROM wt_products WHERE id = 1");
  return rows[0].price_cents;
}

async function dbWrite(price: number, id = 1): Promise<void> {
  stats.dbWrites++;
  await db.query("UPDATE wt_products SET price_cents = $1 WHERE id = $2", [price, id]);
}

async function cacheWrite(price: number, key = KEY, cache: Cache = rd): Promise<void> {
  stats.cacheWrites++;
  await cache.set(key, String(price), { PX: TTL_MS });
}

// O que está no cache agora, sem contar como leitura da aplicação.
async function cached(): Promise<number | null> {
  const raw = await rd.get(KEY);
  return raw === null ? null : Number(raw);
}

// ---- implementação 1: a aplicação escreve nos dois -------------------------

// Banco primeiro, cache depois; só retorna com os dois gravados.
async function writeThrough(price: number, cache: Cache = rd): Promise<void> {
  await dbWrite(price);
  await cacheWrite(price, KEY, cache);
}

// A ordem invertida, para a seção 4.
async function writeCacheFirst(price: number, cache: Cache = rd): Promise<void> {
  await cacheWrite(price, KEY, cache);
  await dbWrite(price);
}

async function read(): Promise<number> {
  const hit = await cached();
  if (hit !== null) {
    stats.hits++;
    return hit;
  }
  stats.misses++;
  const price = await dbRead();
  await cacheWrite(price);
  return price;
}

// ---- implementação 2: o cache propaga --------------------------------------

// A aplicação só conhece esta camada; quem fala com o banco é ela.
class WriteThroughCache {
  constructor(
    private load: () => Promise<number>,
    private save: (price: number) => Promise<void>,
  ) {}

  async put(price: number): Promise<void> {
    await this.save(price); // síncrono: não confirma antes de o banco confirmar
    await cacheWrite(price);
  }

  async get(): Promise<number> {
    const hit = await cached();
    if (hit !== null) {
      stats.hits++;
      return hit;
    }
    stats.misses++;
    const price = await this.load();
    await cacheWrite(price);
    return price;
  }
}

// ---- as três escritas da medição -------------------------------------------

const benchDbOnly = (price: number): Promise<void> => dbWrite(price, 2);

async function benchWriteThrough(price: number): Promise<void> {
  await dbWrite(price, 2);
  await cacheWrite(price, BENCH_KEY);
}

// Confirma só com o cache: valor e marca de dirty numa viagem (ver ../write_back).
async function benchWriteBack(price: number): Promise<void> {
  stats.cacheWrites++;
  await rd.multi().set(BENCH_KEY, String(price)).sAdd(BENCH_DIRTY, "2").exec();
}

// Roda a escrita e diz se ela falhou para o cliente.
const failed = (write: Promise<void>): Promise<boolean> => write.then(() => false, () => true);

function median(values: number[]): number {
  const sorted = [...values].sort((a, b) => a - b);
  const middle = sorted.length / 2;
  return sorted.length % 2 === 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[Math.floor(middle)];
}

// ---- preparação ------------------------------------------------------------

await db.query("DROP TABLE IF EXISTS wt_products");
await db.query(
  "CREATE TABLE wt_products (id int PRIMARY KEY, name text NOT NULL, " +
    "price_cents int NOT NULL CHECK (price_cents >= 0))",
);
await db.query("INSERT INTO wt_products VALUES (1, 'teclado', 10000), (2, 'mouse', 5000)");
await rd.del([KEY, BENCH_KEY, BENCH_DIRTY]);

console.log("Write-through · Redis + PostgreSQL");

console.log("\n== 1. A aplicação escreve nos dois: só confirma depois do banco e do cache ==");
await writeThrough(11000);
check(
  (await dbRead()) === 11000 && (await cached()) === 11000,
  "write_through(11000) retornou com o banco e o cache em 11000",
);
resetStats();
const prices = new Set<number>();
for (let i = 0; i < 10; i++) prices.add(await read());
check(
  prices.size === 1 && prices.has(11000) && stats.hits === 10 && stats.dbReads === 0,
  "as 10 leituras seguintes são hit com 11000: 0 consultas ao banco",
);
const pttl = await rd.pTTL(KEY);
await rd.del(KEY);
check(
  pttl > 0 && pttl <= TTL_MS && (await read()) === 11000 && stats.dbReads === 1 && (await cached()) === 11000,
  "a chave tem TTL; sem ela, a leitura vai ao banco (1 consulta) e repopula o cache",
);

console.log("\n== 2. O cache propaga: a aplicação só fala com a camada de cache ==");
const cache = new WriteThroughCache(dbRead, (price) => dbWrite(price));
await cache.put(12000);
check(
  (await dbRead()) === 12000 && (await cached()) === 12000,
  "cache.put(12000) retornou com o banco e o cache em 12000",
);
resetStats();
check((await cache.get()) === 12000 && stats.dbReads === 0, "cache.get() devolve 12000 sem consulta ao banco");

console.log("\n== 3. O custo: a escrita espera as duas viagens ==");
const writes: [string, (price: number) => Promise<void>][] = [
  ["direto no banco", benchDbOnly],
  ["write-through", benchWriteThrough],
  ["write-back", benchWriteBack],
];
const trips: string[] = [];
for (const [name, write] of writes) {
  resetStats();
  await write(5000);
  trips.push(`${name}=${stats.dbWrites},${stats.cacheWrites}`);
}
check(
  trips.join(" ") === "direto no banco=1,0 write-through=1,1 write-back=0,1",
  "idas por escrita: direto no banco = 1 ao banco; write-through = 1 ao banco + 1 ao cache; write-back = 1 ao cache",
);
console.log(`    ${ROUNDS} escritas de cada tipo, intercaladas (mediana por escrita)`);
const samples = new Map<string, number[]>(writes.map(([name]) => [name, []]));
for (let i = 0; i < ROUNDS; i++) {
  for (const [name, write] of writes) {
    const started = performance.now();
    await write(5000 + i);
    samples.get(name)!.push(performance.now() - started);
  }
}
const med = (name: string): number => median(samples.get(name)!);
console.log(`    ~ ${"direto no banco".padEnd(16)}${med("direto no banco").toFixed(2).padStart(6)} ms`);
for (const name of ["write-through", "write-back"]) {
  const ratio = (med(name) / med("direto no banco")).toFixed(1);
  console.log(`    ~ ${name.padEnd(16)}${med(name).toFixed(2).padStart(6)} ms   ${ratio}x a escrita direto no banco`);
}
check(
  med("write-back") < med("direto no banco") && med("write-back") < med("write-through"),
  "write-back, que confirma só com o cache, é o mais rápido; write-through paga o banco inteiro",
);

console.log("\n== 4. Falha no meio: a ordem das duas escritas importa ==");
console.log("    ordem cache → banco");
check(
  (await failed(writeCacheFirst(-500))) && (await cached()) === -500 && (await dbRead()) === 12000,
  "o banco recusa -500 (CHECK): o cliente recebe erro, mas o cache ficou com -500",
);
check((await read()) === -500, "os leitores recebem do cache um preço que o banco nunca aceitou");
await cacheWrite(12000);
check(
  (await failed(writeCacheFirst(12500, dead))) && (await cached()) === 12000 && (await dbRead()) === 12000,
  "o cache está fora do ar: a escrita para antes do banco e nada muda",
);
console.log("    ordem banco → cache");
check(
  (await failed(writeThrough(-500))) && (await cached()) === 12000 && (await dbRead()) === 12000,
  "o banco recusa -500 (CHECK): a escrita para antes do cache e nada muda",
);
const started = performance.now();
const cacheDown = await failed(writeThrough(13000, dead));
const downMs = performance.now() - started;
check(
  cacheDown && (await dbRead()) === 13000 && (await cached()) === 12000,
  "o cache cai depois do COMMIT: o cliente recebe erro com o banco em 13000 e o cache em 12000",
);
console.log(`    ~ essa escrita levou ${downMs.toFixed(0)} ms para falhar`);
const left = await rd.pTTL(KEY);
check(left > 0 && left <= TTL_MS, "esse 12000 é velho, mas já foi verdade, e tem TTL para sair");

await rd.del([KEY, BENCH_KEY, BENCH_DIRTY]);
console.log(`\nOK: ${checks} conferências`);
await rd.quit();
await db.end();
