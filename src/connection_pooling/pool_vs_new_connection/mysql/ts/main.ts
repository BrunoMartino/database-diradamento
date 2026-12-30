// Pool × conexão nova · MySQL · TypeScript (mysql2: createConnection × createPool)
//
// Reproduz o experimento do tema: 1.000 consultas triviais abrindo e fechando
// uma conexão a cada uma, e as mesmas 1.000 num pool criado uma vez só. O
// CONNECTION_ID() de cada resposta diz qual conexão do servidor atendeu:
// conta-se quantas conexões diferentes cada jeito usou. No fim, 50 consultas
// simultâneas num pool de 5 mostram o pool como porteiro: as 50 respondem e o
// servidor não vê mais que 5 conexões.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mysql/ts/main.ts
import mysql, { type RowDataPacket } from "mysql2/promise";

const QUERIES = 1000;
const config = {
  host: process.env.MYSQL_HOST ?? "127.0.0.1",
  port: Number(process.env.MYSQL_PORT ?? 53306),
  user: "root",
  password: "lab",
  database: "lab",
};
const QUERY = "SELECT name, CONNECTION_ID() AS backend FROM pool_employees WHERE id = ?";

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

function row(label: string, mean: string, connections: string): void {
  console.log(`    ${label.padEnd(32)}${mean.padStart(18)}${connections.padStart(22)}`);
}

const setup = await mysql.createConnection(config);
await setup.query("DROP TABLE IF EXISTS pool_employees");
await setup.query("CREATE TABLE pool_employees (id int PRIMARY KEY, name varchar(40) NOT NULL)");
await setup.query("INSERT INTO pool_employees VALUES ?", [Array.from({ length: 1000 }, (_, i) => [i + 1, `employee ${i + 1}`])]);
await setup.end();

console.log("Pool × conexão nova · MySQL · TypeScript (mysql2: createConnection × createPool)");
console.log(`\n${QUERIES} consultas, uma depois da outra`);
row("jeito", "média por consulta", "conexões no servidor");

// Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
const oldBackends = new Set<number>();
let start = performance.now();
for (let i = 1; i <= QUERIES; i++) {
  const connection = await mysql.createConnection(config);
  const [rows] = await connection.query<RowDataPacket[]>(QUERY, [i]);
  oldBackends.add(rows[0].backend);
  await connection.end();
}
row("abrir e fechar a cada consulta", `${((performance.now() - start) / QUERIES).toFixed(2)} ms`, String(oldBackends.size));

// Jeito com pool: UM pool, criado na subida da aplicação, nunca por requisição.
const pool = mysql.createPool({ ...config, connectionLimit: 10 });
const poolBackends = new Set<number>();
start = performance.now();
for (let i = 1; i <= QUERIES; i++) {
  const [rows] = await pool.query<RowDataPacket[]>(QUERY, [i]); // pega uma conexão livre, executa e devolve
  poolBackends.add(rows[0].backend);
}
row("pool (connectionLimit 10)", `${((performance.now() - start) / QUERIES).toFixed(2)} ms`, String(poolBackends.size));
await pool.end();

check(oldBackends.size === QUERIES, `abrir e fechar: cada consulta foi atendida por uma conexão diferente (${oldBackends.size})`);
check(poolBackends.size <= 10, `pool: as ${QUERIES} consultas reusaram conexões (${poolBackends.size}, limite 10)`);

// O pool como porteiro: mais requisições simultâneas do que conexões. O Node
// tem uma thread só, mas não bloqueia: as 50 promises avançam juntas.
console.log("\n50 consultas simultâneas num pool de 5");
const small = mysql.createPool({ ...config, connectionLimit: 5 });
const answers = await Promise.all(
  Array.from({ length: 50 }, (_, i) =>
    small.query<RowDataPacket[]>("SELECT name, CONNECTION_ID() AS backend, SLEEP(0.01) FROM pool_employees WHERE id = ?", [i + 1]),
  ),
);
const burstBackends = new Set(answers.map(([rows]) => rows[0].backend));
await small.end();
check(answers.length === 50 && burstBackends.size <= 5, `as 50 responderam e o servidor atendeu com no máximo 5 conexões (${burstBackends.size})`);
