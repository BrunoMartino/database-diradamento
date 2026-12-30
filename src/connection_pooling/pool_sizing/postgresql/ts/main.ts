// Dimensionar o pool · PostgreSQL · TypeScript (pg.Pool)
//
// Quatro medições sobre o tamanho do pool:
//   1. Os padrões reais da biblioteca instalada, e idleTimeoutMillis fechando
//      conexão parada.
//   2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
//      tempo de espera finito, a espera longa vira um erro tratável e o
//      servidor nunca vê mais conexões que o max.
//   3. O limite do servidor: a conexão além de max_connections é recusada.
//   4. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
//      100. O pool grande não atende mais consultas por segundo, só troca a
//      espera na fila do pool por espera dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/postgresql/ts/main.ts
import pg from "pg";

const APP = "pool_sizing";
const config = {
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab",
  password: "lab",
  database: "lab",
};
const WORKERS = 100; // requisições simultâneas na carga
const ROUNDS = 10; // consultas que cada uma faz
const WORK = "SELECT count(*) FROM pool_load WHERE payload LIKE '%abc%'"; // varre 5.000 linhas: só CPU

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

async function connectAdmin(): Promise<pg.Client> {
  const client = new pg.Client(config);
  await client.connect();
  return client;
}

let admin = await connectAdmin();
await admin.query("DROP TABLE IF EXISTS pool_load");
await admin.query("CREATE TABLE pool_load (id int PRIMARY KEY, payload text NOT NULL)");
await admin.query("INSERT INTO pool_load SELECT g, md5(g::text) FROM generate_series(1, 5000) g");
await admin.query("ANALYZE pool_load");

console.log("Dimensionar o pool · PostgreSQL · TypeScript (pg.Pool)");

// ---------------------------------------------------------------------------
console.log("\nPadrões da biblioteca (lidos de new pg.Pool().options)");
const defaults = new pg.Pool().options;
console.log(`    max                      ${defaults.max}`);
console.log(`    connectionTimeoutMillis  ${defaults.connectionTimeoutMillis ?? "não definido: espera para sempre"}`);
console.log(`    idleTimeoutMillis        ${defaults.idleTimeoutMillis}`);
check(
  defaults.max === 10 && defaults.connectionTimeoutMillis === undefined && defaults.idleTimeoutMillis === 10000,
  "até 10 conexões, espera sem limite por uma livre, conexão ociosa fechada depois de 10 s",
);

// O terceiro parâmetro em ação: conexão parada além de idleTimeoutMillis é fechada pelo pool.
const brief = new pg.Pool({ ...config, application_name: APP, max: 5, idleTimeoutMillis: 200 });
await Promise.all([brief.query("SELECT 1"), brief.query("SELECT 1")]);
const opened = brief.totalCount;
await sleep(600);
const left = (await admin.query("SELECT count(*)::int AS n FROM pg_stat_activity WHERE application_name = $1", [APP])).rows[0].n;
check(opened === 2 && brief.totalCount === 0 && left === 0, `com idleTimeoutMillis 200, as ${opened} conexões abertas foram fechadas depois de 600 ms paradas (o servidor vê ${left})`);
await brief.end();

// ---------------------------------------------------------------------------
console.log("\nFila é feature: 6 requisições de 300 ms num pool de 2, com espera máxima de 500 ms");
let pool = new pg.Pool({ ...config, application_name: APP, max: 2, connectionTimeoutMillis: 500 });
const requests = Array.from({ length: 6 }, () =>
  pool.query("SELECT pg_sleep(0.3)").then(
    () => "atendida",
    (error: Error) => `${error.name}: ${error.message}`,
  ),
);
await sleep(150); // no meio da primeira leva
const seen = (await admin.query("SELECT count(*)::int AS n FROM pg_stat_activity WHERE application_name = $1", [APP])).rows[0].n;
const outcomes = await Promise.all(requests);
const served = outcomes.filter((outcome) => outcome === "atendida").length;
const refused = outcomes.filter((outcome) => outcome !== "atendida");
await pool.end();
check(seen === 2, `com 6 requisições em andamento, o servidor vê ${seen} conexões desta aplicação: as outras esperam no cliente`);
check(
  served >= 2 && refused.length >= 2 && served + refused.length === 6,
  `${served} atendidas; ${refused.length} desistiram depois de 500 ms na fila, com um erro que a aplicação trata: ${refused[0]}`,
);

// ---------------------------------------------------------------------------
console.log("\nLimite do servidor: abrir conexões até o banco recusar");
const maxConnections = Number((await admin.query("SHOW max_connections")).rows[0].max_connections);
const open: pg.Client[] = [];
let refusal = "nenhuma recusa";
try {
  for (let i = 0; i <= maxConnections; i++) {
    const client = new pg.Client(config);
    await client.connect();
    open.push(client);
  }
} catch (error) {
  const { code, message } = error as pg.DatabaseError;
  refusal = `${code} ${message}`;
}
const total = (await admin.query("SELECT count(*)::int AS n FROM pg_stat_activity WHERE backend_type = 'client backend'")).rows[0].n;
await Promise.all(open.map((client) => client.end()));
check(
  refusal.startsWith("53300") && total === maxConnections,
  `max_connections = ${maxConnections}: com ${total} conexões abertas, a seguinte é recusada com ${refusal}`,
);

// ---------------------------------------------------------------------------
console.log(`\nMais conexão não é mais desempenho: ${WORKERS} requisições simultâneas, ${WORKERS * ROUNDS} consultas por tamanho de pool`);
console.log("    pool   consultas/s   espera média no pool   tempo médio no banco");

// Espera o servidor soltar as conexões do pool anterior: o de 100 usa todas as vagas.
// Quem pergunta é a primeira conexão do pool novo, para não ocupar uma vaga a mais.
async function settle(pool: pg.Pool): Promise<void> {
  const others = "SELECT count(*)::int AS n FROM pg_stat_activity WHERE application_name = $1 AND pid <> pg_backend_pid()";
  while ((await pool.query(others, [APP])).rows[0].n > 0) await sleep(20);
}

// Uma rodada da carga: cada requisição pede uma conexão, consulta e devolve.
async function load(pool: pg.Pool, rounds: number): Promise<{ waited: number; inDatabase: number }> {
  let waited = 0;
  let inDatabase = 0;
  await Promise.all(
    Array.from({ length: WORKERS }, async () => {
      for (let i = 0; i < rounds; i++) {
        const asked = performance.now();
        const client = await pool.connect();
        const got = performance.now();
        try {
          await client.query(WORK);
        } finally {
          client.release();
        }
        waited += got - asked;
        inDatabase += performance.now() - got;
      }
    }),
  );
  return { waited, inDatabase };
}

await admin.end(); // a conexão de conferência também ocupa vaga no servidor
let answered = 0;
let withinLimit = true;
for (const size of [1, 2, 5, 10, 20, 50, 100]) {
  pool = new pg.Pool({ ...config, application_name: APP, max: size });
  await settle(pool);
  await load(pool, 2); // aquecimento: abre as conexões, fora da medição
  const start = performance.now();
  const { waited, inDatabase } = await load(pool, ROUNDS);
  const seconds = (performance.now() - start) / 1000;
  const queries = WORKERS * ROUNDS;
  answered += queries;
  withinLimit &&= pool.totalCount <= size;
  console.log(
    `    ${String(size).padStart(4)}${(queries / seconds).toFixed(0).padStart(14)}${`${(waited / queries).toFixed(1)} ms`.padStart(23)}${`${(inDatabase / queries).toFixed(1)} ms`.padStart(22)}`,
  );
  await pool.end();
}
check(answered === 7 * WORKERS * ROUNDS && withinLimit, `as ${answered} consultas responderam e nenhum pool passou do seu max`);
