// Cache-aside · TypeScript (node-redis + pg)
//
// A aplicação lê do Redis; no miss, lê do PostgreSQL e grava no cache com TTL;
// na escrita, grava no banco e apaga a chave. O programa conta hits, misses e
// consultas ao banco, reproduz em ordem controlada a janela de inconsistência
// (o leitor atrasado grava o valor velho depois da invalidação) e mede o que
// cada mitigação muda: TTL curto, valor versionado e double-delete.
//
// Rodar: tools/run src/cached_data/cache_aside/ts/main.ts
import pg from "pg";
import { createClient } from "redis";

const TTL_MS = 30_000; // TTL de trabalho: toda chave nasce com prazo
const BUG_TTL_MS = 1_000; // TTL da seção 2: quanto dura o dado velho de uma invalidação esquecida
const SHORT_TTL_MS = 300; // TTL curto da seção 6
const TOMBSTONE_TTL_MS = 1_000; // por quanto tempo a lápide da seção 7 guarda a versão
const DELAY_MS = 200; // atraso da segunda remoção do double-delete
const KEY = "cache_aside:product:1";

type Product = { id?: number; name?: string; price_cents?: number; version: number; tombstone?: boolean };
type Populate = (product: Product, ttlMs: number) => Promise<boolean>;
type Invalidate = (product: Product) => Promise<void>;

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

const stats = { hits: 0, misses: 0, dbReads: 0, cacheSets: 0 };
let checks = 0;

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ não confere: ${msg}`);
    process.exit(1);
  }
  checks++;
  console.log(`    ✔ ${msg}`);
}

const resetStats = (): void => void Object.assign(stats, { hits: 0, misses: 0, dbReads: 0, cacheSets: 0 });
const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

// ---- banco: a fonte da verdade ---------------------------------------------

async function dbGet(): Promise<Product> {
  stats.dbReads++;
  const { rows } = await db.query("SELECT id, name, price_cents, version FROM ca_products WHERE id = 1");
  return rows[0];
}

async function dbUpdate(price: number): Promise<Product> {
  const { rows } = await db.query(
    "UPDATE ca_products SET price_cents = $1, version = version + 1 WHERE id = 1 " +
      "RETURNING id, name, price_cents, version",
    [price],
  );
  return rows[0];
}

// ---- cache -----------------------------------------------------------------

const cacheSet: Populate = async (product, ttlMs) => {
  stats.cacheSets++;
  await rd.set(KEY, JSON.stringify(product), { PX: ttlMs });
  return true;
};

// O que está no cache agora, sem contar como leitura da aplicação.
async function cachePeek(): Promise<Product | null> {
  const raw = await rd.get(KEY);
  return raw === null ? null : JSON.parse(raw);
}

// Só grava se a versão que chega não for menor que a que já está na chave.
// GET, comparação e SET rodam como um comando só dentro do Redis.
const SET_IF_NEWER = `
local current = redis.call('GET', KEYS[1])
if current and cjson.decode(current).version > tonumber(ARGV[1]) then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2], 'PX', ARGV[3])
return 1
`;

const setIfNewer = (version: number, payload: string, ttlMs: number) =>
  rd.eval(SET_IF_NEWER, { keys: [KEY], arguments: [String(version), payload, String(ttlMs)] });

const cacheSetVersioned: Populate = async (product, ttlMs) => {
  stats.cacheSets++;
  return (await setIfNewer(product.version, JSON.stringify(product), ttlMs)) === 1;
};

// ---- o padrão --------------------------------------------------------------

// Leitura cache-aside: cache primeiro; no miss, banco e depois cache.
async function getProduct(ttlMs = TTL_MS, populate = cacheSet): Promise<Product> {
  const cached = await cachePeek();
  if (cached !== null && !cached.tombstone) { // lápide (seção 7) conta como miss
    stats.hits++;
    return cached;
  }
  stats.misses++;
  const product = await dbGet();
  await populate(product, ttlMs);
  return product;
}

const invalidate: Invalidate = async () => void (await rd.del(KEY));

const invalidateWithTombstone: Invalidate = async (product) => {
  const tombstone = { version: product.version, tombstone: true };
  await setIfNewer(product.version, JSON.stringify(tombstone), TOMBSTONE_TTL_MS);
};

// Escrita cache-aside: grava no banco e apaga a chave.
async function updatePrice(price: number): Promise<Product> {
  const product = await dbUpdate(price);
  await invalidate(product);
  return product;
}

// A janela, passo a passo: A lê o valor velho, B grava e invalida, A popula o cache.
async function race(newPrice: number, ttlMs: number, invalidateKey = invalidate, populate = cacheSet) {
  await rd.del(KEY);
  if ((await rd.get(KEY)) !== null) throw new Error("a chave deveria estar vazia"); // [leitor A]   GET: miss
  const old = await dbGet(); // [leitor A]   SELECT: valor velho, ainda fora do cache
  await invalidateKey(await dbUpdate(newPrice)); // [escritor B] UPDATE + invalidação
  const stored = await populate(old, ttlMs); // [leitor A]   grava no cache o que tinha lido
  return { old, stored };
}

const peekPrice = async (): Promise<number | undefined> => (await cachePeek())?.price_cents;
const price = async (ttlMs = TTL_MS, populate = cacheSet): Promise<number | undefined> =>
  (await getProduct(ttlMs, populate)).price_cents;

// ---- preparação ------------------------------------------------------------

await db.query("DROP TABLE IF EXISTS ca_products");
await db.query(
  "CREATE TABLE ca_products (id int PRIMARY KEY, name text NOT NULL, " +
    "price_cents int NOT NULL, version int NOT NULL DEFAULT 1)",
);
await db.query("INSERT INTO ca_products (id, name, price_cents) VALUES (1, 'teclado', 10000)");
await rd.del(KEY);

console.log("Cache-aside · Redis + PostgreSQL");

console.log("\n== 1. Leitura: miss na primeira vez, hit nas seguintes ==");
const first = await getProduct();
console.log(`    leitura 1: miss, foi ao banco e gravou no cache (preço ${first.price_cents})`);
for (let i = 0; i < 9; i++) await getProduct();
console.log("    leituras 2 a 10: vieram do cache");
check(
  stats.hits === 9 && stats.misses === 1 && stats.dbReads === 1 && stats.cacheSets === 1,
  "10 leituras = 1 miss, 9 hits e 1 consulta ao banco",
);

console.log("\n== 2. TTL: toda chave nasce com prazo ==");
let pttl = await rd.pTTL(KEY);
check(pttl > 0 && pttl <= TTL_MS, `a chave tem TTL: PTTL entre 1 e ${TTL_MS} ms`);
await rd.del(KEY);
await getProduct(BUG_TTL_MS);
await dbUpdate(12000);
console.log(`    chave regravada com TTL de ${BUG_TTL_MS} ms; outro sistema muda o preço no banco e não invalida`);
check((await price(BUG_TTL_MS)) === 10000, "o cache serve 10000 com o banco em 12000");
await sleep(BUG_TTL_MS + 100);
check(
  (await price(BUG_TTL_MS)) === 12000,
  `passado o TTL a leitura dá miss e traz 12000: o dado velho durou no máximo ${BUG_TTL_MS} ms`,
);
await rd.set(KEY, JSON.stringify(await dbGet())); // o erro: SET sem expiração
await dbUpdate(12500);
await sleep(BUG_TTL_MS + 100);
check(
  (await rd.pTTL(KEY)) === -1 && (await price()) === 12000,
  "a mesma chave sem TTL (PTTL = -1) continua servindo 12000 com o banco em 12500",
);

console.log("\n== 3. Escrita: grava no banco e apaga a chave ==");
await updatePrice(13000);
check((await rd.exists(KEY)) === 0, "depois de update_price(13000) a chave não existe no cache");
resetStats();
check((await price()) === 13000 && stats.misses === 1, "a leitura seguinte dá miss, lê 13000 do banco e repopula");
check((await price()) === 13000 && stats.hits === 1, "a leitura depois dela é hit com 13000");

console.log("\n== 4. Por que apagar a chave em vez de atualizar o valor ==");
console.log("    atualizando o cache na escrita, com dois escritores em ordem trocada:");
console.log("    [A] UPDATE 14000   [B] UPDATE 15000   [B] SET 15000   [A] SET 14000");
const fromA = await dbUpdate(14000);
const fromB = await dbUpdate(15000);
await cacheSet(fromB, TTL_MS);
await cacheSet(fromA, TTL_MS);
check(
  (await dbGet()).price_cents === 15000 && (await peekPrice()) === 14000,
  "banco em 15000, cache em 14000: ficou no cache a escrita mais antiga",
);
console.log("    apagando a chave, na mesma ordem:");
console.log("    [A] UPDATE 14000   [B] UPDATE 15000   [B] DEL   [A] DEL");
await dbUpdate(14000);
await dbUpdate(15000);
await rd.del(KEY);
await rd.del(KEY);
check(
  (await rd.exists(KEY)) === 0 && (await price()) === 15000,
  "a chave não existe; o próximo leitor lê 15000 do banco",
);
resetStats();
for (const value of [15100, 15200, 15300, 15400, 15500]) await cacheSet(await dbUpdate(value), TTL_MS);
const setsUpdating = stats.cacheSets;
resetStats();
for (const value of [15600, 15700, 15800, 15900, 16000]) await updatePrice(value);
check(
  setsUpdating === 5 && stats.cacheSets === 0,
  "5 escritas sem leitura entre elas: atualizando, 5 valores gravados no cache e nunca lidos; apagando, 0",
);

console.log("\n== 5. A janela de inconsistência, em ordem controlada ==");
console.log("    [leitor A]   GET: miss");
console.log("    [leitor A]   SELECT: preço 16000 (ainda não gravou no cache)");
console.log("    [escritor B] UPDATE preço = 17000 e DEL da chave");
console.log("    [leitor A]   SET com o 16000 que tinha lido");
await race(17000, TTL_MS);
check(
  (await dbGet()).price_cents === 17000 && (await peekPrice()) === 16000,
  "banco em 17000, cache em 16000: a invalidação de B já passou",
);
resetStats();
const prices = new Set<number | undefined>();
for (let i = 0; i < 5; i++) prices.add(await price());
check(
  prices.size === 1 && prices.has(16000) && stats.hits === 5 && stats.dbReads === 0,
  "as 5 leituras seguintes são hit com 16000; nenhuma vai ao banco",
);
pttl = await rd.pTTL(KEY);
check(pttl > TTL_MS - 1000, `e continua assim até o TTL: faltam mais de ${(TTL_MS - 1000) / 1000} s`);

console.log("\n== 6. Mitigação: TTL curto ==");
console.log(`    a mesma corrida, com TTL de ${SHORT_TTL_MS} ms`);
await race(18000, SHORT_TTL_MS);
const started = performance.now();
check((await price(SHORT_TTL_MS)) === 17000, "logo depois da corrida o cache serve 17000");
while ((await price(SHORT_TTL_MS)) !== 18000) await sleep(10);
const staleMs = Math.round(performance.now() - started);
console.log(`    ~ o preço velho foi servido por ${staleMs} ms`);
check(
  staleMs >= SHORT_TTL_MS - 50 && staleMs <= SHORT_TTL_MS + 700,
  "o preço velho some sozinho: a janela tem o tamanho do TTL, não é fechada",
);

console.log("\n== 7. Mitigação: versionar o valor ==");
console.log("    o valor leva a versão da linha; um script só grava se a versão não for menor que a da chave");
let result = await race(19000, TTL_MS, invalidate, cacheSetVersioned);
check(
  result.stored && (await peekPrice()) === 18000,
  "invalidando com DEL não sobra versão para comparar: o 18000 do leitor atrasado entra",
);
result = await race(20000, TTL_MS, invalidateWithTombstone, cacheSetVersioned);
const left = (await cachePeek())!;
check(
  !result.stored && left.tombstone === true && left.version === result.old.version + 1,
  `invalidando com lápide (versão ${left.version}), o script recusa o 19000 de versão ${result.old.version}`,
);
resetStats();
const fresh = await getProduct(TTL_MS, cacheSetVersioned);
check(
  fresh.price_cents === 20000 && stats.misses === 1 && (await peekPrice()) === 20000,
  "a lápide conta como miss: o próximo leitor lê 20000 do banco e grava por cima dela",
);
console.log(`    limite: um leitor mais lento que o TTL da lápide (${TOMBSTONE_TTL_MS} ms) não acha versão para comparar`);
await rd.del(KEY);
let old = await dbGet(); // [leitor A]   miss e SELECT: 20000
await invalidateWithTombstone(await dbUpdate(20500)); // [escritor B] UPDATE + lápide
await sleep(TOMBSTONE_TTL_MS + 100);
const stored = await cacheSetVersioned(old, TTL_MS); // [leitor A]   grava depois de a lápide expirar
check(
  stored && (await peekPrice()) === 20000 && (await dbGet()).price_cents === 20500,
  "a lápide expirou e o 20000 atrasado entrou no cache com o banco em 20500",
);

console.log("\n== 8. Mitigação: double-delete ==");
console.log("    [leitor A]   GET: miss; SELECT: preço 20500");
console.log("    [escritor B] UPDATE preço = 21000 e DEL (primeira remoção)");
console.log("    [leitor A]   SET com o 20500 que tinha lido");
await race(21000, TTL_MS);
check((await peekPrice()) === 20500, "entre as duas remoções o cache serve 20500");
await sleep(DELAY_MS);
console.log(`    [escritor B] DEL de novo, ${DELAY_MS} ms depois`);
check(
  (await rd.del(KEY)) === 1 && (await price()) === 21000,
  "a segunda remoção apagou o valor velho; o próximo leitor lê 21000",
);
console.log("    limite: um leitor mais lento que o atraso grava depois da segunda remoção");
await rd.del(KEY);
old = await dbGet(); // [leitor A]   miss e SELECT: 21000
await invalidate(await dbUpdate(22000)); // [escritor B] UPDATE + DEL
await sleep(DELAY_MS);
const removed = await rd.del(KEY); // [escritor B] segunda remoção: não havia nada
await cacheSet(old, TTL_MS); // [leitor A]   SET atrasado
check(
  removed === 0 && (await peekPrice()) === 21000 && (await dbGet()).price_cents === 22000,
  "a segunda remoção não achou nada, e o 21000 voltou ao cache com o banco em 22000",
);
check((await rd.pTTL(KEY)) > TTL_MS - 1000, "esse valor velho só sai no TTL");

await rd.del(KEY);
console.log(`\nOK: ${checks} conferências`);
await rd.quit();
await db.end();
