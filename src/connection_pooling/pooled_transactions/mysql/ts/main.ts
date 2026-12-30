// Transação no pool · MySQL · TypeScript (mysql2: createPool)
//
// Consulta avulsa (pool.query) roda em qualquer conexão do pool. Transação
// precisa da mesma conexão do início ao fim. Prova três coisas:
//   1. BEGIN, UPDATE e ROLLBACK enviados como consultas avulsas caem em
//      conexões diferentes: o UPDATE fica fora da transação e o ROLLBACK não
//      o desfaz.
//   2. A forma certa: pool.getConnection() entrega uma conexão dedicada, e o
//      release() vai no finally.
//   3. O vazamento: conexão que não é devolvida seca o pool. O mysql2 não tem
//      tempo máximo de espera: ou o pedido seguinte falha na hora
//      (waitForConnections false), ou fica na fila.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/mysql/ts/main.ts
import mysql, { type ResultSetHeader, type RowDataPacket } from "mysql2/promise";

const config = {
  host: process.env.MYSQL_HOST ?? "127.0.0.1",
  port: Number(process.env.MYSQL_PORT ?? 53306),
  user: "root",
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
const admin = await mysql.createConnection(config);
const balances = async (): Promise<string> =>
  (await admin.query<RowDataPacket[]>("SELECT GROUP_CONCAT(balance ORDER BY id SEPARATOR ', ') AS `all` FROM pool_accounts"))[0][0].all;
// A conexão que executou a última escrita em cada conta fica gravada na linha.
const touchedBy = async (id: number): Promise<number> =>
  (await admin.query<RowDataPacket[]>("SELECT touched_by FROM pool_accounts WHERE id = ?", [id]))[0][0].touched_by;
// Conexões (fora esta) com uma transação aberta, segundo o servidor.
const openTransactions = async (): Promise<number[]> =>
  (
    await admin.query<RowDataPacket[]>(
      `SELECT t.PROCESSLIST_ID AS id FROM performance_schema.events_transactions_current e
         JOIN performance_schema.threads t USING (THREAD_ID)
        WHERE e.STATE = 'ACTIVE' AND t.PROCESSLIST_ID <> CONNECTION_ID()`,
    )
  )[0].map((r) => r.id);
const reset = async (): Promise<void> => {
  await admin.query("DROP TABLE IF EXISTS pool_accounts");
  await admin.query("CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL, touched_by bigint)");
  await admin.query("INSERT INTO pool_accounts (id, balance) VALUES (1, 100), (2, 100), (3, 100)");
};

console.log("Transação no pool · MySQL · TypeScript (mysql2: createPool)");

// ---------------------------------------------------------------------------
console.log("\nErrado: BEGIN, UPDATE e ROLLBACK como consultas avulsas ao pool");
await reset();
let pool = mysql.createPool({ ...config, connectionLimit: 2 });

await pool.query("BEGIN"); // vai para a única conexão do pool, que volta a ele com a transação aberta
const [beginBackend] = await openTransactions();
console.log(`    BEGIN avulso: o servidor mostra a transação aberta na conexão ${beginBackend}`);

// Outra requisição da aplicação chega e ocupa essa conexão por 300 ms.
const other = pool.query<RowDataPacket[]>("SELECT CONNECTION_ID() AS backend, SLEEP(0.3)");
await pool.query("UPDATE pool_accounts SET balance = balance - 100, touched_by = CONNECTION_ID() WHERE id = 1");
await pool.query("ROLLBACK"); // "desfaz" na conexão que estiver livre: a do UPDATE, que não tem transação
const updateBackend = await touchedBy(1);
console.log(`    UPDATE avulso: rodou na conexão ${updateBackend}, porque a ${(await other)[0][0].backend} estava ocupada com outra requisição`);

check(updateBackend !== beginBackend, `o UPDATE rodou fora da transação, em outra conexão (${updateBackend} ≠ ${beginBackend})`);
check((await balances()) === "0, 100, 100", `depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: ${await balances()})`);
check(
  (await openTransactions()).includes(beginBackend),
  `a transação do BEGIN continua aberta numa conexão ociosa do pool (${beginBackend})`,
);

// Quem pegar essa conexão herda a transação: duas escritas avulsas simultâneas
// ocupam as duas conexões do pool, e a que cai na conexão suja nunca é confirmada.
await Promise.all([
  pool.query("UPDATE pool_accounts SET balance = balance + 1 WHERE id = 2 AND SLEEP(0.05) = 0"),
  pool.query("UPDATE pool_accounts SET balance = balance + 1 WHERE id = 3 AND SLEEP(0.05) = 0"),
]);
await pool.end(); // fecha as conexões: o servidor desfaz o que estava na transação pendurada
const after = await balances();
check(
  after === "0, 101, 100" || after === "0, 100, 101",
  `de duas escritas avulsas seguintes, uma caiu na transação pendurada e se perdeu (saldos: ${after})`,
);

// ---------------------------------------------------------------------------
console.log("\nCerto: uma conexão dedicada do início ao fim, devolvida no finally");
await reset();
pool = mysql.createPool({ ...config, connectionLimit: 2 });
let inUse = 0;
pool.on("acquire", () => inUse++);
pool.on("release", () => inUse--);

async function transfer(from: number, to: number, amount: number): Promise<void> {
  const connection = await pool.getConnection(); // uma conexão só para esta transação
  try {
    await connection.beginTransaction();
    await connection.query("UPDATE pool_accounts SET balance = balance - ?, touched_by = CONNECTION_ID() WHERE id = ?", [amount, from]);
    const [credit] = await connection.query<ResultSetHeader>(
      "UPDATE pool_accounts SET balance = balance + ?, touched_by = CONNECTION_ID() WHERE id = ?",
      [amount, to],
    );
    if (credit.affectedRows !== 1) throw new Error(`conta ${to} não existe`);
    await connection.commit();
  } catch (error) {
    await connection.rollback();
    throw error;
  } finally {
    connection.release(); // sem isto, o pool seca
  }
}

const failure = await transfer(1, 999, 100).catch((error: Error) => error.message);
check(
  failure === "conta 999 não existe" && (await balances()) === "100, 100, 100",
  `transferência que falha no meio (${failure}): o ROLLBACK desfez o débito (saldos: ${await balances()})`,
);
await transfer(1, 2, 100);
check(
  (await touchedBy(1)) === (await touchedBy(2)) && (await balances()) === "0, 200, 100",
  `transferência que dá certo: os dois UPDATE na mesma conexão (${await touchedBy(1)}) e saldos ${await balances()}`,
);
check(inUse === 0, `nos dois casos a conexão voltou ao pool (em uso: ${inUse})`);
await pool.end();

// ---------------------------------------------------------------------------
console.log("\nVazamento: pool de 2, duas conexões pegas e nunca devolvidas");
pool = mysql.createPool({ ...config, connectionLimit: 2, waitForConnections: false });
let leaked = [await pool.getConnection(), await pool.getConnection()]; // faltou o release()
const refused = await pool.query("SELECT 1").then(
  () => "respondeu",
  (error: Error & { code?: string }) => `${error.name}: ${error.message} (${error.code})`,
);
check(refused !== "respondeu", `com waitForConnections false, o pedido seguinte falha na hora: ${refused}`);
leaked.forEach((connection) => connection.release());
await pool.end();

pool = mysql.createPool({ ...config, connectionLimit: 2 }); // waitForConnections padrão: espera para sempre
let queued = 0;
pool.on("enqueue", () => queued++);
leaked = [await pool.getConnection(), await pool.getConnection()];
const pending = pool.query<RowDataPacket[]>("SELECT 'atendido' AS answer");
const state = await Promise.race([pending.then(() => "respondeu"), sleep(500).then(() => "na fila")]);
check(state === "na fila" && queued === 1, `com o padrão (waitForConnections true), o pedido seguinte continua na fila depois de 500 ms (na fila: ${queued})`);
leaked[0].release();
check((await pending)[0][0].answer === "atendido", "devolvida uma conexão, o pedido que estava na fila é atendido");
leaked[1].release();
await pool.end();
await admin.end();
