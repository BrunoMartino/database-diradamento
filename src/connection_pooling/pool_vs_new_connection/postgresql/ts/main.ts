// Pool × conexão nova · PostgreSQL · TypeScript (pg.Client × pg.Pool)
//
// Reproduz o experimento do tema: 1.000 consultas triviais abrindo e fechando
// uma conexão a cada uma, e as mesmas 1.000 num pool criado uma vez só. O
// pg_backend_pid() de cada resposta diz qual processo do servidor atendeu:
// conta-se quantas conexões diferentes cada jeito usou. No fim, 50 consultas
// simultâneas num pool de 5 mostram o pool como porteiro: as 50 respondem e o
// servidor não vê mais que 5 conexões.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/postgresql/ts/main.ts
import pg from "pg";

const QUERIES = 1000;
const config = {
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab",
  password: "lab",
  database: "lab",
};
const QUERY = "SELECT name, pg_backend_pid() AS backend FROM pool_employees WHERE id = $1";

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

const setup = new pg.Client(config);
await setup.connect();
await setup.query("DROP TABLE IF EXISTS pool_employees");
await setup.query("CREATE TABLE pool_employees (id int PRIMARY KEY, name text NOT NULL)");
await setup.query("INSERT INTO pool_employees SELECT g, 'employee ' || g FROM generate_series(1, 1000) g");
await setup.end();

console.log("Pool × conexão nova · PostgreSQL · TypeScript (pg.Client × pg.Pool)");
console.log(`\n${QUERIES} consultas, uma depois da outra`);
row("jeito", "média por consulta", "conexões no servidor");

// Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
const oldBackends = new Set<number>();
let start = performance.now();
for (let i = 1; i <= QUERIES; i++) {
  const client = new pg.Client(config);
  await client.connect();
  const { rows } = await client.query(QUERY, [i]);
  oldBackends.add(rows[0].backend);
  await client.end();
}
row("abrir e fechar a cada consulta", `${((performance.now() - start) / QUERIES).toFixed(2)} ms`, String(oldBackends.size));

// Jeito com pool: UM pool, criado na subida da aplicação, nunca por requisição.
const pool = new pg.Pool({ ...config, max: 10 });
const poolBackends = new Set<number>();
start = performance.now();
for (let i = 1; i <= QUERIES; i++) {
  const { rows } = await pool.query(QUERY, [i]); // pega uma conexão livre, executa e devolve
  poolBackends.add(rows[0].backend);
}
row("pool (max 10)", `${((performance.now() - start) / QUERIES).toFixed(2)} ms`, String(poolBackends.size));
await pool.end();

check(oldBackends.size === QUERIES, `abrir e fechar: cada consulta foi atendida por uma conexão diferente (${oldBackends.size})`);
check(poolBackends.size <= 10, `pool: as ${QUERIES} consultas reusaram conexões (${poolBackends.size}, limite 10)`);

// O pool como porteiro: mais requisições simultâneas do que conexões. O Node
// tem uma thread só, mas não bloqueia: as 50 promises avançam juntas.
console.log("\n50 consultas simultâneas num pool de 5");
const small = new pg.Pool({ ...config, max: 5 });
const answers = await Promise.all(
  Array.from({ length: 50 }, (_, i) =>
    small.query("SELECT name, pg_backend_pid() AS backend, pg_sleep(0.01) FROM pool_employees WHERE id = $1", [i + 1]),
  ),
);
const burstBackends = new Set(answers.map((a) => a.rows[0].backend));
await small.end();
check(answers.length === 50 && burstBackends.size <= 5, `as 50 responderam e o servidor atendeu com no máximo 5 conexões (${burstBackends.size})`);
