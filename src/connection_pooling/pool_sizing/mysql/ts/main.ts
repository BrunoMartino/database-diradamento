// Dimensionar o pool · MySQL · TypeScript (mysql2: createPool)
//
// Quatro medições sobre o tamanho do pool:
//   1. Os padrões reais da biblioteca instalada.
//   2. Fila é feature: com o pool saturado, quem chega espera no cliente e o
//      servidor nunca vê mais conexões que o connectionLimit. O mysql2 não
//      limita a espera por tempo, e sim pelo tamanho da fila (queueLimit):
//      fila cheia vira um erro tratável.
//   3. O limite do servidor: a conexão além de max_connections é recusada.
//   4. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
//      100. O pool grande não atende mais consultas por segundo, só troca a
//      espera na fila do pool por espera dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mysql/ts/main.ts
import mysql, { type Pool, type RowDataPacket } from "mysql2/promise";

const config = {
  host: process.env.MYSQL_HOST ?? "127.0.0.1",
  port: Number(process.env.MYSQL_PORT ?? 53306),
  user: "root",
  password: "lab",
  database: "lab",
};
const WORKERS = 100; // requisições simultâneas na carga
const ROUNDS = 10; // consultas que cada uma faz
const WORK = "SELECT COUNT(*) FROM pool_load WHERE payload LIKE '%abc%'"; // varre 5.000 linhas: só CPU

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

const admin = await mysql.createConnection(config);
// Conexões abertas no servidor, contando a de conferência.
const connected = async (): Promise<number> =>
  Number((await admin.query<RowDataPacket[]>("SHOW STATUS LIKE 'Threads_connected'"))[0][0].Value);
// Conexões que estão executando a consulta de 300 ms da demonstração da fila.
const running = async (): Promise<number> =>
  (await admin.query<RowDataPacket[]>("SELECT COUNT(*) AS n FROM performance_schema.processlist WHERE info LIKE 'SELECT SLEEP(0.3)%'"))[0][0].n;
await admin.query("DROP TABLE IF EXISTS pool_load");
await admin.query("CREATE TABLE pool_load (id int PRIMARY KEY, payload varchar(32) NOT NULL)");
await admin.query("SET SESSION cte_max_recursion_depth = 5000");
await admin.query("INSERT INTO pool_load (id, payload) WITH RECURSIVE g (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM g WHERE n < 5000) SELECT n, MD5(n) FROM g");

console.log("Dimensionar o pool · MySQL · TypeScript (mysql2: createPool)");

// ---------------------------------------------------------------------------
console.log("\nPadrões da biblioteca (lidos de createPool().pool.config)");
const unused = mysql.createPool(config);
const defaults = unused.pool.config as unknown as Record<string, unknown>;
await unused.end();
for (const name of ["connectionLimit", "waitForConnections", "queueLimit", "maxIdle", "idleTimeout"]) {
  console.log(`    ${name.padEnd(20)} ${defaults[name]}`);
}
check(
  defaults.connectionLimit === 10 && defaults.waitForConnections === true && defaults.queueLimit === 0 && defaults.maxIdle === 10 && defaults.idleTimeout === 60000,
  "até 10 conexões, espera sem limite de tempo nem de fila, conexão ociosa fechada depois de 60 s",
);

// ---------------------------------------------------------------------------
console.log("\nFila é feature: 6 requisições de 300 ms num pool de 2, com fila de no máximo 2");
let pool = mysql.createPool({ ...config, connectionLimit: 2, queueLimit: 2 });
const requests = Array.from({ length: 6 }, () =>
  pool.query("SELECT SLEEP(0.3)").then(
    () => "atendida",
    (error: Error & { code?: string }) => `${error.name}: ${error.message} (${error.code})`,
  ),
);
await sleep(150); // no meio da primeira leva
const seen = await running();
const outcomes = await Promise.all(requests);
const served = outcomes.filter((outcome) => outcome === "atendida").length;
const refused = outcomes.filter((outcome) => outcome !== "atendida");
await pool.end();
check(seen === 2, `com 6 requisições em andamento, o servidor executa ${seen} consultas desta aplicação: as outras esperam no cliente`);
check(
  served === 4 && refused.length === 2,
  `${served} atendidas; ${refused.length} recusadas na hora porque a fila estava cheia, com um erro que a aplicação trata: ${refused[0]}`,
);

// ---------------------------------------------------------------------------
console.log("\nLimite do servidor: abrir conexões até o banco recusar");
const maxConnections = Number((await admin.query<RowDataPacket[]>("SHOW VARIABLES LIKE 'max_connections'"))[0][0].Value);
const open: mysql.Connection[] = [];
let refusal = "nenhuma recusa";
try {
  for (let i = 0; i <= maxConnections; i++) open.push(await mysql.createConnection(config));
} catch (error) {
  const { errno, code, message } = error as mysql.QueryError;
  refusal = `${errno} ${code}: ${message}`;
}
const total = await connected();
await Promise.all(open.map((connection) => connection.end()));
check(
  refusal.startsWith("1040") && total === maxConnections + 1,
  `max_connections = ${maxConnections}: com ${total} conexões abertas (o root tem direito a uma além do limite), a seguinte é recusada com ${refusal}`,
);

// ---------------------------------------------------------------------------
console.log(`\nMais conexão não é mais desempenho: ${WORKERS} requisições simultâneas, ${WORKERS * ROUNDS} consultas por tamanho de pool`);
console.log("    pool   consultas/s   espera média no pool   tempo médio no banco");

// Uma rodada da carga: cada requisição pede uma conexão, consulta e devolve.
async function load(pool: Pool, rounds: number): Promise<{ waited: number; inDatabase: number }> {
  let waited = 0;
  let inDatabase = 0;
  await Promise.all(
    Array.from({ length: WORKERS }, async () => {
      for (let i = 0; i < rounds; i++) {
        const asked = performance.now();
        const connection = await pool.getConnection();
        const got = performance.now();
        try {
          await connection.query(WORK);
        } finally {
          connection.release();
        }
        waited += got - asked;
        inDatabase += performance.now() - got;
      }
    }),
  );
  return { waited, inDatabase };
}

let answered = 0;
let withinLimit = true;
for (const size of [1, 2, 5, 10, 20, 50, 100]) {
  // Espera o servidor encerrar as conexões do pool anterior: 50 que ainda
  // fecham mais 100 novas chegariam perto demais de max_connections.
  while ((await connected()) > 5) await sleep(20);
  pool = mysql.createPool({ ...config, connectionLimit: size });
  let opened = 0;
  pool.on("connection", () => opened++);
  await load(pool, 2); // aquecimento: abre as conexões, fora da medição
  const start = performance.now();
  const { waited, inDatabase } = await load(pool, ROUNDS);
  const seconds = (performance.now() - start) / 1000;
  const queries = WORKERS * ROUNDS;
  answered += queries;
  withinLimit &&= opened <= size;
  console.log(
    `    ${String(size).padStart(4)}${(queries / seconds).toFixed(0).padStart(14)}${`${(waited / queries).toFixed(1)} ms`.padStart(23)}${`${(inDatabase / queries).toFixed(1)} ms`.padStart(22)}`,
  );
  await pool.end();
}
check(answered === 7 * WORKERS * ROUNDS && withinLimit, `as ${answered} consultas responderam e nenhum pool passou do seu connectionLimit`);
await admin.end();
