/**
 * Localidade espacial · TypeScript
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
 * Rodar: tools/run src/cached_data/spatial_locality/ts/main.ts
 */
import pg from "pg";
import { createClient } from "redis";

const TABLE = "spatial_locality_items";
const PREFIX = "spatial_locality:";
const TTL = 60; // segundos
const ROWS = 10_000;
const READS = 100;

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
const cache = createClient({
  socket: { host: process.env.REDIS_HOST ?? "localhost", port: Number(process.env.REDIS_PORT ?? 56379) },
});

async function cachedKeys(): Promise<string[]> {
  const keys: string[] = [];
  for await (const name of cache.scanIterator({ MATCH: PREFIX + "*", COUNT: 1000 })) keys.push(name);
  return keys;
}

async function clear(): Promise<void> {
  for (const name of await cachedKeys()) await cache.unlink(name);
}

/** Gerador congruente linear (MINSTD) com semente fixa: a mesma sequência nas quatro linguagens. */
function randomIds(): number[] {
  const ids: number[] = [];
  let state = 42;
  for (let i = 0; i < READS; i++) {
    state = (state * 48271) % 2147483647;
    ids.push((state % ROWS) + 1);
  }
  return ids;
}

type Stats = { trips: number; rows: number; hits: number; cached: number; unread: number };

/** Lê os ids pelo cache; em cada miss traz do banco o intervalo [id - before, id + after]. */
async function run(ids: number[], before: number, after: number): Promise<Stats> {
  await clear();
  const s: Stats = { trips: 0, rows: 0, hits: 0, cached: 0, unread: 0 };
  for (const item of ids) {
    if ((await cache.get(PREFIX + item)) !== null) {
      s.hits++;
      continue;
    }
    const found = await db.query<{ id: number; payload: string }>(
      `SELECT id, payload FROM ${TABLE} WHERE id BETWEEN $1 AND $2`,
      [item - before, item + after],
    );
    s.trips++;
    s.rows += found.rows.length;
    const pipe = cache.multi(); // todas as linhas numa viagem só ao cache
    for (const row of found.rows) pipe.set(PREFIX + row.id, row.payload, { EX: TTL });
    await pipe.execAsPipeline();
  }
  s.cached = (await cachedKeys()).length;
  s.unread = s.cached - new Set(ids).size; // no cache, mas ninguém pediu
  return s;
}

function line(label: string, s: Stats): void {
  const n = (value: number) => String(value).padStart(3);
  console.log(
    `   ${label}  idas ao banco ${n(s.trips)} · linhas trazidas ${n(s.rows)} · hits ${n(s.hits)}` +
      ` · chaves no cache ${n(s.cached)} · nunca lidas ${n(s.unread)}`,
  );
}

async function scenario(ids: number[]): Promise<[Stats, Stats, Stats]> {
  const exact = await run(ids, 0, 0);
  const around = await run(ids, 2, 2);
  const ahead = await run(ids, 0, 4);
  line("só o pedido          ", exact);
  line("pedido ± 2 vizinhos  ", around);
  line("pedido + 4 seguintes ", ahead);
  return [exact, around, ahead];
}

async function main(): Promise<void> {
  await db.connect();
  await cache.connect();
  await db.query(`DROP TABLE IF EXISTS ${TABLE}`);
  await db.query(`CREATE TABLE ${TABLE} (id int PRIMARY KEY, payload text NOT NULL)`);
  await db.query(`INSERT INTO ${TABLE} SELECT i, 'item ' || i FROM generate_series(1, ${ROWS}) AS i`);
  try {
    console.log("Localidade espacial: o que trazer junto num miss\n");
    console.log(`Fonte: ${TABLE}, ${ROWS} linhas no PostgreSQL. Cache: Redis. ${READS} leituras por cenário.\n`);

    console.log("1. Acesso sequencial: ids 1000 a 1099, em ordem");
    let [exact, around, ahead] = await scenario(Array.from({ length: READS }, (_, i) => 1000 + i));
    check(exact.trips === 100 && exact.hits === 0, "só o pedido: toda leitura é miss, 100 idas ao banco");
    check(around.trips === 34 && around.hits === 66, "± 2 vizinhos: 34 idas, 1 a cada 3 leituras; as outras 66 viraram hit");
    check(around.rows === 170 && around.cached === 104, "mas dos 5 trazidos por ida só 3 eram novos: 170 linhas para 104 chaves");
    check(ahead.trips === 20 && ahead.rows === 100 && ahead.unread === 0, "+ 4 seguintes: 20 idas, 100 linhas, nenhuma sobra; a janela olha para onde a leitura vai");

    console.log("\n2. Acesso aleatório: 100 ids sorteados entre 1 e 10000 (semente fixa)");
    [exact, around, ahead] = await scenario(randomIds());
    check(exact.trips === 100 && exact.cached === 100, "só o pedido: 100 idas, 100 chaves, todas lidas");
    check(around.trips === 96 && around.hits === 4, "± 2 vizinhos: 96 idas; em 100 leituras, só 4 acharam um vizinho já trazido");
    check(around.rows === 480 && around.unread === 376, "para poupar 4 idas vieram 480 linhas: 376 das 476 chaves no cache nunca foram lidas");
    check(ahead.trips === 98 && ahead.unread === 379, "+ 4 seguintes: 98 idas e 379 chaves nunca lidas; sem padrão, nenhuma janela acerta");
  } finally {
    await clear();
    await db.query(`DROP TABLE IF EXISTS ${TABLE}`);
  }

  console.log("\n3. Limpeza");
  check((await cachedKeys()).length === 0, `nenhuma chave ${PREFIX}* ficou no Redis`);
  await cache.quit();
  await db.end();
  process.exit(failed ? 1 : 0);
}

await main();
