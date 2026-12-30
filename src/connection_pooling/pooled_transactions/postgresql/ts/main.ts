// Transação no pool · PostgreSQL · TypeScript (pg.Pool)
//
// Consulta avulsa (pool.query) roda em qualquer conexão do pool. Transação
// precisa da mesma conexão do início ao fim. Prova três coisas:
//   1. BEGIN, UPDATE e ROLLBACK enviados como consultas avulsas caem em
//      conexões diferentes: o UPDATE fica fora da transação e o ROLLBACK não
//      o desfaz.
//   2. A forma certa: pool.connect() entrega um cliente dedicado, e o
//      release() vai no finally.
//   3. O vazamento: cliente que não é devolvido seca o pool. Com tempo de
//      espera finito o próximo pedido falha; sem ele, fica na fila.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/postgresql/ts/main.ts
import pg from "pg";

const APP = "pooled_transactions";
const config = {
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab",
  password: "lab",
  database: "lab",
};

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

// Conexão de conferência, fora do pool: enxerga só o que foi confirmado.
const admin = new pg.Client(config);
await admin.connect();
const balances = async (): Promise<string> =>
  (await admin.query("SELECT string_agg(balance::text, ', ' ORDER BY id) AS all FROM pool_accounts")).rows[0].all;
// Conexões desta aplicação paradas com uma transação aberta.
const openTransactions = async (): Promise<number[]> =>
  (await admin.query("SELECT pid FROM pg_stat_activity WHERE application_name = $1 AND state = 'idle in transaction'", [APP])).rows.map((r) => r.pid);
const reset = async (): Promise<void> => {
  await admin.query("DROP TABLE IF EXISTS pool_accounts");
  await admin.query("CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL)");
  await admin.query("INSERT INTO pool_accounts VALUES (1, 100), (2, 100), (3, 100)");
};

console.log("Transação no pool · PostgreSQL · TypeScript (pg.Pool)");

// ---------------------------------------------------------------------------
console.log("\nErrado: BEGIN, UPDATE e ROLLBACK como consultas avulsas ao pool");
await reset();
let pool = new pg.Pool({ ...config, application_name: APP, max: 2 });

await pool.query("BEGIN"); // vai para a única conexão do pool, que volta a ele com a transação aberta
const [beginBackend] = await openTransactions();
console.log(`    BEGIN avulso: o servidor mostra a transação aberta na conexão ${beginBackend}`);

// Outra requisição da aplicação chega e ocupa essa conexão por 300 ms.
const other = pool.query("SELECT pg_backend_pid() AS backend, pg_sleep(0.3)");
const debit = await pool.query("UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1 RETURNING pg_backend_pid() AS backend");
await pool.query("ROLLBACK"); // "desfaz" na conexão que estiver livre: a do UPDATE, que não tem transação
const updateBackend: number = debit.rows[0].backend;
console.log(`    UPDATE avulso: rodou na conexão ${updateBackend}, porque a ${(await other).rows[0].backend} estava ocupada com outra requisição`);

check(updateBackend !== beginBackend, `o UPDATE rodou fora da transação, em outra conexão (${updateBackend} ≠ ${beginBackend})`);
check((await balances()) === "0, 100, 100", `depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: ${await balances()})`);
check(
  (await openTransactions()).includes(beginBackend),
  `a transação do BEGIN continua aberta numa conexão ociosa do pool (${beginBackend}: idle in transaction)`,
);

// Quem pegar essa conexão herda a transação: duas escritas avulsas simultâneas
// ocupam as duas conexões do pool, e a que cai na conexão suja nunca é confirmada.
await Promise.all([
  pool.query("UPDATE pool_accounts SET balance = balance + 1 WHERE id = 2 RETURNING pg_sleep(0.05)"),
  pool.query("UPDATE pool_accounts SET balance = balance + 1 WHERE id = 3 RETURNING pg_sleep(0.05)"),
]);
await pool.end(); // fecha as conexões: o servidor desfaz o que estava na transação pendurada
const after = await balances();
check(
  after === "0, 101, 100" || after === "0, 100, 101",
  `de duas escritas avulsas seguintes, uma caiu na transação pendurada e se perdeu (saldos: ${after})`,
);

// ---------------------------------------------------------------------------
console.log("\nCerto: um cliente dedicado do início ao fim, devolvido no finally");
await reset();
pool = new pg.Pool({ ...config, application_name: APP, max: 2 });

// Transfere e devolve as conexões do servidor que executaram cada comando.
async function transfer(from: number, to: number, amount: number): Promise<number[]> {
  const client = await pool.connect(); // um cliente só para esta transação
  try {
    await client.query("BEGIN");
    const debit = await client.query("UPDATE pool_accounts SET balance = balance - $1 WHERE id = $2 RETURNING pg_backend_pid() AS backend", [amount, from]);
    const credit = await client.query("UPDATE pool_accounts SET balance = balance + $1 WHERE id = $2 RETURNING pg_backend_pid() AS backend", [amount, to]);
    if (credit.rowCount !== 1) throw new Error(`conta ${to} não existe`);
    await client.query("COMMIT");
    return [debit.rows[0].backend, credit.rows[0].backend];
  } catch (error) {
    await client.query("ROLLBACK");
    throw error;
  } finally {
    client.release(); // sem isto, o pool seca
  }
}

const failure = await transfer(1, 999, 100).catch((error: Error) => error.message);
check(
  failure === "conta 999 não existe" && (await balances()) === "100, 100, 100",
  `transferência que falha no meio (${failure}): o ROLLBACK desfez o débito (saldos: ${await balances()})`,
);
const backends = await transfer(1, 2, 100);
check(
  backends[0] === backends[1] && (await balances()) === "0, 200, 100",
  `transferência que dá certo: os dois UPDATE na mesma conexão (${backends[0]}) e saldos ${await balances()}`,
);
check(pool.totalCount - pool.idleCount === 0, `nos dois casos o cliente voltou ao pool (em uso: ${pool.totalCount - pool.idleCount})`);
await pool.end();

// ---------------------------------------------------------------------------
console.log("\nVazamento: pool de 2, dois clientes pegos e nunca devolvidos");
pool = new pg.Pool({ ...config, application_name: APP, max: 2, connectionTimeoutMillis: 300 });
let leaked = [await pool.connect(), await pool.connect()]; // faltou o release()
const timeout = await pool.query("SELECT 1").then(
  () => "respondeu",
  (error: Error) => `${error.name}: ${error.message}`,
);
check(timeout !== "respondeu", `com connectionTimeoutMillis 300, o pedido seguinte falha depois de 300 ms: ${timeout}`);
leaked.forEach((client) => client.release());
await pool.end();

pool = new pg.Pool({ ...config, application_name: APP, max: 2 }); // connectionTimeoutMillis padrão: espera para sempre
leaked = [await pool.connect(), await pool.connect()];
const pending = pool.query("SELECT 'atendido' AS answer");
const state = await Promise.race([pending.then(() => "respondeu"), sleep(500).then(() => "na fila")]);
check(state === "na fila" && pool.waitingCount === 1, `sem tempo de espera, o pedido seguinte continua na fila depois de 500 ms (na fila: ${pool.waitingCount})`);
leaked[0].release();
check((await pending).rows[0].answer === "atendido", "devolvido um cliente, o pedido que estava na fila é atendido");
leaked[1].release();
await pool.end();
await admin.end();
