// Transação no pool · MongoDB · 01: a transação esquecida, vista do servidor
//
// A sessão que abriu uma transação e nunca foi encerrada não segura conexão
// do pool, mas a transação fica aberta no servidor e prende os documentos que
// tocou. Diferente do PostgreSQL e do MySQL, o MongoDB tem um limite de vida
// para toda transação: transactionLifetimeLimitSeconds, 60 s por padrão.
// Passado o limite, o servidor aborta a transação sozinho. O exemplo baixa o
// limite para 2 s antes de abrir a transação, só para não esperar um minuto,
// e o restaura no fim (o limite vale para as transações abertas depois dele).
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/mongodb/01_forgotten_transaction.js
const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const admin = db.getSiblingDB("admin");
const openTransactions = () => Number(db.serverStatus().transactions.currentOpen);

db.pool_accounts.drop();
db.pool_accounts.insertMany([{ _id: 1, balance: 100 }, { _id: 2, balance: 100 }]);

const limit = admin.runCommand({ getParameter: 1, transactionLifetimeLimitSeconds: 1 }).transactionLifetimeLimitSeconds;
check(limit === 60, `transactionLifetimeLimitSeconds = ${limit}: por padrão, nenhuma transação vive mais que um minuto`);

const openBefore = openTransactions();
const session = db.getMongo().startSession(); // faltou o endSession()
try {
  admin.runCommand({ setParameter: 1, transactionLifetimeLimitSeconds: 2 });
  session.startTransaction();
  session.getDatabase("lab").pool_accounts.updateOne({ _id: 1 }, { $inc: { balance: -100 } });

  check(openTransactions() - openBefore === 1, "o servidor mostra 1 transação aberta (serverStatus().transactions.currentOpen)");
  const idle = admin
    .aggregate([{ $currentOp: { allUsers: true, idleSessions: true } }, { $match: { active: false, transaction: { $exists: true } } }])
    .toArray();
  check(idle.length === 1, "$currentOp com idleSessions lista a sessão parada com a transação aberta");
  check(db.pool_accounts.findOne({ _id: 1 }).balance === 100, "fora da transação, a conta 1 continua com saldo 100: o débito não foi confirmado");

  for (let waited = 0; openTransactions() - openBefore > 0 && waited < 20000; waited += 250) sleep(250);
  check(openTransactions() - openBefore === 0, "passado o limite (2 s neste exemplo), o servidor abortou a transação sozinho");
} finally {
  admin.runCommand({ setParameter: 1, transactionLifetimeLimitSeconds: limit });
}

let error = null;
try {
  session.commitTransaction();
} catch (e) {
  error = e;
}
check(error !== null && error.code === 251, `o commit tardio falha: ${error.codeName} (${error.code})`);
check(db.pool_accounts.updateOne({ _id: 1 }, { $inc: { balance: 1 } }).modifiedCount === 1, "o documento que ela prendia volta a aceitar escrita");
check(db.pool_accounts.findOne({ _id: 1 }).balance === 101, "o débito da transação abortada não vale: saldo 101");
session.endSession();
