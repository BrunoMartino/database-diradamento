// Transação no pool · MongoDB · TypeScript (MongoClient + ClientSession)
//
// No MongoDB a transação não é amarrada a uma conexão do pool, e sim a uma
// sessão: toda operação que faz parte dela precisa receber { session }.
// Prova três coisas:
//   1. Operação enviada sem a sessão roda fora da transação: o abort não a
//      desfaz.
//   2. A forma certa: a mesma sessão em todas as operações, encerrada no
//      finally. As operações de uma transação podem até passar por conexões
//      diferentes do pool.
//   3. Sessão esquecida com transação aberta não seca o pool, mas deixa a
//      transação aberta no servidor, prendendo os documentos que ela tocou.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/mongodb/ts/main.ts
import { MongoClient, type ClientSession, type MongoServerError } from "mongodb";

const url = process.env.MONGO_URL ?? "mongodb://localhost:57017/?directConnection=true";
type Account = { _id: number; balance: number };

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

// Cliente de conferência, separado do cliente da aplicação.
const admin = new MongoClient(url);
const committed = admin.db("lab").collection<Account>("pool_accounts");
const balances = async (): Promise<string> =>
  (await committed.find().sort({ _id: 1 }).toArray()).map((account) => account.balance).join(", ");
const openTransactions = async (): Promise<number> =>
  Number((await admin.db("admin").command({ serverStatus: 1 })).transactions.currentOpen);
const reset = async (): Promise<void> => {
  await committed.drop();
  await committed.insertMany([1, 2, 3].map((id) => ({ _id: id, balance: 100 })));
};

// A aplicação: um cliente com pool de 2, que anota a conexão do servidor de cada update.
const updateConnections: bigint[] = [];
const client = new MongoClient(url, { maxPoolSize: 2, monitorCommands: true });
client.on("commandStarted", (event) => {
  if (event.commandName === "update" && event.serverConnectionId !== null) updateConnections.push(event.serverConnectionId);
});
const accounts = client.db("lab").collection<Account>("pool_accounts");

console.log("Transação no pool · MongoDB · TypeScript (MongoClient + ClientSession)");

// ---------------------------------------------------------------------------
console.log("\nErrado: uma operação sem a sessão no meio da transação");
await reset();
let session = client.startSession();
try {
  session.startTransaction();
  await accounts.updateOne({ _id: 1 }, { $inc: { balance: -100 } }); // faltou { session }: roda fora da transação
  await accounts.updateOne({ _id: 2 }, { $inc: { balance: 100 } }, { session });
  await session.abortTransaction(); // a aplicação desiste da transferência
} finally {
  await session.endSession();
}
check(
  (await balances()) === "0, 100, 100",
  `depois do abort a conta 1 ficou com saldo 0, não 100: o débito sem a sessão não foi desfeito (saldos: ${await balances()})`,
);

// ---------------------------------------------------------------------------
console.log("\nCerto: a mesma sessão em todas as operações, encerrada no finally");
await reset();

async function transfer(from: number, to: number, amount: number): Promise<void> {
  const session = client.startSession();
  try {
    // withTransaction confirma no fim, aborta se a função lançar e repete em erro transitório
    await session.withTransaction(async () => {
      await accounts.updateOne({ _id: from }, { $inc: { balance: -amount } }, { session });
      const credit = await accounts.updateOne({ _id: to }, { $inc: { balance: amount } }, { session });
      if (credit.matchedCount !== 1) throw new Error(`conta ${to} não existe`);
    });
  } finally {
    await session.endSession(); // sem isto, a sessão e a transação ficam abertas no servidor
  }
}

const failure = await transfer(1, 999, 100).catch((error: Error) => error.message);
check(
  failure === "conta 999 não existe" && (await balances()) === "100, 100, 100",
  `transferência que falha no meio (${failure}): o abort desfez o débito (saldos: ${await balances()})`,
);
await transfer(1, 2, 100);
check((await balances()) === "0, 200, 100", `transferência que dá certo: saldos ${await balances()}`);

// A transação pertence à sessão, não à conexão: entre os dois updates, outra
// requisição ocupa a conexão que atendeu o primeiro.
await reset();
updateConnections.length = 0;
session = client.startSession();
try {
  session.startTransaction();
  await accounts.updateOne({ _id: 1 }, { $inc: { balance: -100 } }, { session });
  const other = accounts.findOne({ _id: 3, $where: "sleep(300) || true" }); // segura a conexão por 300 ms
  await accounts.updateOne({ _id: 2 }, { $inc: { balance: 100 } }, { session });
  await session.commitTransaction();
  await other;
} finally {
  await session.endSession();
}
check(
  updateConnections[0] !== updateConnections[1] && (await balances()) === "0, 200, 100",
  `os dois updates da transação passaram por conexões diferentes (${updateConnections.join(" e ")}) e ela valeu inteira (saldos: ${await balances()})`,
);

// ---------------------------------------------------------------------------
console.log("\nSessão esquecida: 3 transações abertas e nunca encerradas, num cliente com maxPoolSize 2");
await reset();
const openBefore = await openTransactions();
const forgotten: ClientSession[] = [];
for (const id of [1, 2, 3]) {
  const session = client.startSession(); // faltou o endSession()
  session.startTransaction();
  await accounts.updateOne({ _id: id }, { $inc: { balance: -1 } }, { session });
  forgotten.push(session);
}
check((await accounts.findOne({ _id: 1 }))?.balance === 100, "o pool não secou: uma consulta nova responde, porque sessão não segura conexão");
check((await openTransactions()) - openBefore === 3, `o servidor ficou com 3 transações abertas (transactions.currentOpen: +${(await openTransactions()) - openBefore})`);

const plain = await accounts.updateOne({ _id: 1 }, { $inc: { balance: 1 } }, { maxTimeMS: 300 }).then(
  () => "gravou",
  (error: MongoServerError) => `${error.codeName} (${error.code})`,
);
check(plain === "MaxTimeMSExpired (50)", `uma escrita comum num documento preso por elas fica esperando; com maxTimeMS 300 desiste: ${plain}`);

session = client.startSession();
session.startTransaction();
const conflict = await accounts.updateOne({ _id: 1 }, { $inc: { balance: 1 } }, { session }).then(
  () => "gravou",
  (error: MongoServerError) => `${error.codeName} (${error.code})`,
);
await session.endSession();
check(conflict === "WriteConflict (112)", `outra transação no mesmo documento falha na hora: ${conflict}`);

for (const session of forgotten) await session.endSession(); // o que o finally teria feito: aborta a transação aberta
check(
  (await openTransactions()) - openBefore === 0 && (await balances()) === "100, 100, 100",
  `encerradas as sessões, o servidor volta a 0 transações abertas e nada do que elas fizeram vale (saldos: ${await balances()})`,
);
await client.close();
await admin.close();
