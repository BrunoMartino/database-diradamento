/**
 * Cache distribuído · TypeScript
 *
 * Três instâncias da aplicação (A, B e C, a que acabou de subir) leem e alteram
 * preços de produtos. A fonte da verdade é o PostgreSQL. O mesmo roteiro roda
 * com três caches:
 *
 *   1. local       um Map na memória de cada instância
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
 * Rodar: tools/run src/cached_data/distributed_cache/ts/main.ts
 */
import memjs from "memjs";
import pg from "pg";
import { createClient } from "redis";

const TABLE = "distributed_cache_products";
const PREFIX = "distributed_cache:";
const TTL = 60; // segundos; toda chave do cache compartilhado expira sozinha
const READS = 2000;
const PROBES = 500;

let failed = false;
function check(ok: boolean, message: string): void {
  failed = failed || !ok;
  console.log(`    ${ok ? "✔" : "✘"} ${message}`);
}

const db = new pg.Client({
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab", password: "lab", database: "lab",
});

/** O que a instância precisa de um cache; get devolve null no miss. */
interface Cache {
  get(key: string): Promise<string | null>;
  set(key: string, value: string): Promise<void>;
  delete(key: string): Promise<void>;
  close(): Promise<void>;
}

/** Vive na memória do processo: cada instância tem o seu. */
class LocalCache implements Cache {
  private data = new Map<string, string>();
  async get(key: string) { return this.data.get(key) ?? null; }
  async set(key: string, value: string) { this.data.set(key, value); }
  async delete(key: string) { this.data.delete(key); }
  async close() {}
}

/** Cada instância abre a sua conexão, mas o servidor é o mesmo. */
class RedisCache implements Cache {
  private client = createClient({
    socket: { host: process.env.REDIS_HOST ?? "localhost", port: Number(process.env.REDIS_PORT ?? 56379) },
  });
  private ready = this.client.connect();
  async get(key: string) { await this.ready; return this.client.get(PREFIX + key); } // null no miss
  async set(key: string, value: string) { await this.ready; await this.client.set(PREFIX + key, value, { EX: TTL }); }
  async delete(key: string) { await this.ready; await this.client.del(PREFIX + key); }
  async close() { await this.ready; await this.client.quit(); }
}

class MemcachedCache implements Cache {
  private client = memjs.Client.create(
    `${process.env.MEMCACHED_HOST ?? "localhost"}:${process.env.MEMCACHED_PORT ?? 51211}`,
  );
  async get(key: string) {
    const { value } = await this.client.get(PREFIX + key); // value é um Buffer, ou null no miss
    return value === null ? null : value.toString();
  }
  async set(key: string, value: string) { await this.client.set(PREFIX + key, value, { expires: TTL }); }
  async delete(key: string) { await this.client.delete(PREFIX + key); }
  async close() { this.client.close(); }
}

const opened: Cache[] = [];
function open(make: () => Cache): Cache {
  const cache = make();
  opened.push(cache); // para fechar as conexões no fim
  return cache;
}

/** Uma instância da aplicação: lê pelo cache e, no miss, vai ao banco. */
class Instance {
  hits = 0;
  misses = 0;
  constructor(readonly name: string, readonly cache: Cache) {}

  async price(product: number): Promise<number> {
    const cached = await this.cache.get(`price:${product}`);
    if (cached !== null) {
      this.hits++;
      return Number(cached);
    }
    this.misses++; // miss: uma ida ao banco, e o resultado fica guardado
    const found = await db.query<{ price_cents: number }>(`SELECT price_cents FROM ${TABLE} WHERE id = $1`, [product]);
    const price = found.rows[0].price_cents;
    await this.cache.set(`price:${product}`, String(price));
    return price;
  }

  async changePrice(product: number, price: number): Promise<void> {
    await db.query(`UPDATE ${TABLE} SET price_cents = $1 WHERE id = $2`, [price, product]);
    await this.cache.delete(`price:${product}`); // invalida no cache que esta instância enxerga
  }

  async read(text: string, products: number[]): Promise<number[]> {
    const { hits, misses } = this;
    const prices: number[] = [];
    for (const product of products) prices.push(await this.price(product));
    console.log(`   ${text} ${prices.join(", ")}  (hits ${this.hits - hits}, misses ${this.misses - misses})`);
    return prices;
  }
}

async function scenario(make: () => Cache): Promise<{ stale: number[]; a: Instance; b: Instance; c: Instance }> {
  await db.query(`UPDATE ${TABLE} SET price_cents = 10000 WHERE id = 1`);
  const cleaner = open(make);
  for (const product of [1, 2, 3]) await cleaner.delete(`price:${product}`);
  const a = new Instance("A", open(make));
  const b = new Instance("B", open(make));
  await a.read("A lê os produtos 1, 2 e 3      →", [1, 2, 3]);
  await b.read("B lê o produto 1               →", [1]);
  await a.changePrice(1, 12000);
  console.log("   A muda o preço do produto 1 para 12000: UPDATE no banco e DELETE da chave no cache");
  const stale = await b.read("B lê o produto 1               →", [1]);
  await a.read("A lê o produto 1               →", [1]);
  const c = new Instance("C", open(make));
  await c.read("C, recém-iniciada, lê 1, 2 e 3 →", [1, 2, 3]);
  const total = a.misses + b.misses + c.misses;
  console.log(`   idas ao banco: A ${a.misses}, B ${b.misses}, C ${c.misses}; ${total} no total, para 9 leituras`);
  return { stale, a, b, c };
}

/** PROBES vezes: A guarda e apaga uma chave; B, por outra conexão, lê logo em seguida. */
async function staleReads(a: Cache, b: Cache): Promise<number> {
  let stale = 0;
  for (let i = 0; i < PROBES; i++) {
    await a.set("probe", "old");
    await a.delete("probe");
    if ((await b.get("probe")) !== null) stale++;
  }
  return stale;
}

async function shared(name: string, make: () => Cache): Promise<void> {
  const { stale, a, b, c } = await scenario(make);
  const probe = await staleReads(a.cache, b.cache);
  console.log(`   A guarda e apaga uma chave, B lê em seguida, ${PROBES} vezes: B achou a chave apagada ${probe} vezes`);
  check(stale[0] === 12000 && b.misses === 1, "B leu 12000: a invalidação feita por A valeu para B, que foi ao banco buscar o preço novo");
  check(b.hits === 1 && a.hits === 1, `o que uma instância popula a outra aproveita: B achou no ${name} o que A guardou, e A o que B guardou`);
  check(c.hits === 3 && c.misses === 0, "a instância nova já começa com hit: 3 leituras, nenhuma ida ao banco");
  check(a.misses + b.misses + c.misses === 4, "4 idas ao banco, contra 8 com cache local");
  check(probe === 0, "quando o DELETE de uma instância retorna, nenhuma outra lê mais o valor apagado");
}

/** Mediana de 3 rodadas de READS chamadas de read(), em microssegundos por leitura. */
async function perReadUs(read: () => Promise<unknown>): Promise<number> {
  const rounds: number[] = [];
  for (let round = 0; round < 3; round++) {
    const started = performance.now();
    for (let i = 0; i < READS; i++) await read();
    rounds.push(((performance.now() - started) / READS) * 1000);
  }
  return rounds.sort((x, y) => x - y)[1];
}

async function main(): Promise<void> {
  await db.connect();
  await db.query(`DROP TABLE IF EXISTS ${TABLE}`);
  await db.query(`CREATE TABLE ${TABLE} (id int PRIMARY KEY, name text NOT NULL, price_cents int NOT NULL)`);
  await db.query(`INSERT INTO ${TABLE} VALUES (1, 'keyboard', 10000), (2, 'mouse', 5000), (3, 'monitor', 80000)`);
  try {
    console.log("Cache distribuído: local em cada instância ou compartilhado pela rede\n");

    console.log("1. Cache local: cada instância com o seu, na memória do processo");
    const { stale, a, b, c } = await scenario(() => new LocalCache());
    check(stale[0] === 10000 && b.hits === 1, "B serviu 10000 com o banco já em 12000: a invalidação de A não chegou ao cache de B");
    check(c.misses === 3, "a instância nova começou fria: 3 leituras, 3 misses");
    check(a.misses + b.misses + c.misses === 8, "8 idas ao banco: cada instância paga o próprio miss para o mesmo dado");

    console.log("\n2. Cache distribuído no Redis: uma cópia, vista por todas as instâncias");
    await shared("Redis", () => new RedisCache());

    console.log("\n3. Cache distribuído no Memcached");
    await shared("Memcached", () => new MemcachedCache());

    console.log(`\n4. O custo: ler do cache virou uma viagem de rede (${READS} leituras da mesma chave, mediana de 3 rodadas)`);
    const perCache: number[] = [];
    for (const cache of [open(() => new LocalCache()), open(() => new RedisCache()), open(() => new MemcachedCache())]) {
      await cache.set("price:1", "12000");
      perCache.push(await perReadUs(() => cache.get("price:1")));
    }
    const [local, inRedis, inMemcached] = perCache;
    const inDb = await perReadUs(() => db.query(`SELECT price_cents FROM ${TABLE} WHERE id = $1`, [1]));
    console.log(`   ~ por leitura: local ${local.toFixed(3)} µs, Redis ${inRedis.toFixed(1)} µs, Memcached ${inMemcached.toFixed(1)} µs`);
    console.log(`   ~ em relação ao local: Redis ${(inRedis / local).toFixed(0)}x, Memcached ${(inMemcached / local).toFixed(0)}x`);
    console.log(`   ~ a mesma leitura direto no PostgreSQL, por chave primária: ${inDb.toFixed(1)} µs, ${(inDb / inRedis).toFixed(1)}x o Redis`);
    check(inRedis > local && inMemcached > local, "a leitura remota custa mais que a leitura na memória do processo");
  } finally {
    for (const cache of [open(() => new RedisCache()), open(() => new MemcachedCache())]) {
      for (const product of [1, 2, 3]) await cache.delete(`price:${product}`);
    }
    await db.query(`DROP TABLE IF EXISTS ${TABLE}`);
    for (const cache of opened) await cache.close();
    await db.end();
  }
  process.exit(failed ? 1 : 0);
}

await main();
