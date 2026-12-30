// Isolamento · MongoDB · 03: lost update
//
// Lost update: duas requisições leem o mesmo valor, cada uma calcula o
// novo valor na aplicação e grava. A segunda escrita não leva em conta a
// primeira, que se perde sem erro.
//   Fora de transação: acontece (20 depósitos simultâneos, falta dinheiro).
//   Dentro de transação: o MongoDB detecta. Quem grava um documento que
//     mudou depois do seu snapshot recebe WriteConflict (112);
//     session.withTransaction repete, e nada se perde.
//   Com $inc: a conta é feita dentro da escrita; sem transação, sem erro,
//     sem retry.
//
// Rodar: tools/run src/race_conditions/isolation/mongodb/03_lost_update.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

db.wallets.drop();
db.wallets.insertOne({ _id: 1, owner: "ana", balance: 100 });

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const walletsA = sessionA.getDatabase(db.getName()).wallets;
const walletsB = sessionB.getDatabase(db.getName()).wallets;

print("[A] e [B] abrem transação e leem o saldo");
sessionA.startTransaction();
sessionB.startTransaction();
const balanceA = walletsA.findOne({ _id: 1 }).balance;
const balanceB = walletsB.findOne({ _id: 1 }).balance;
check(balanceA === 100 && balanceB === 100, "as duas leram 100");

print("[A] grava 100 + 10 e commita");
walletsA.updateOne({ _id: 1 }, { $set: { balance: balanceA + 10 } });
sessionA.commitTransaction();

print("[B] tenta gravar 100 + 20");
try {
  walletsB.updateOne({ _id: 1 }, { $set: { balance: balanceB + 20 } });
  check(false, "B deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "B recebe WriteConflict (112): o documento mudou depois do snapshot dela");
  check(error.hasErrorLabel("TransientTransactionError"), "erro transitório: repetir a transação");
  sessionB.abortTransaction();
}
check(db.wallets.findOne({ _id: 1 }).balance === 110, "o depósito de A não foi sobrescrito");

// Os três jeitos de depositar, com 20 clientes ao mesmo tempo.
const depositReadThenWrite = async (amount) => {
  const wallet = await db.wallets.findOne({ _id: 1 });
  await sleep(20); // a aplicação trabalhando entre ler e gravar
  await db.wallets.updateOne({ _id: 1 }, { $set: { balance: wallet.balance + amount } });
};
const depositInTransaction = async (amount) => {
  const session = db.getMongo().startSession();
  const wallets = session.getDatabase(db.getName()).wallets;
  let attempts = 0;
  try {
    await session.withTransaction(async () => {
      attempts += 1;
      const wallet = await wallets.findOne({ _id: 1 });
      await sleep(20);
      await wallets.updateOne({ _id: 1 }, { $set: { balance: wallet.balance + amount } });
    });
  } finally {
    await session.endSession();
  }
  return attempts;
};
const depositAtomic = async (amount) => {
  await db.wallets.updateOne({ _id: 1 }, { $inc: { balance: amount } });
};
const balance = async () => (await db.wallets.findOne({ _id: 1 })).balance;
const reset = async () => { await db.wallets.updateOne({ _id: 1 }, { $set: { balance: 100 } }); };

const main = async () => {
  await reset();
  print("[paralelo x20] ler, calcular e gravar, fora de transação");
  await Promise.all([...Array(20)].map(() => depositReadThenWrite(10)));
  print(`    saldo final: ${await balance()} (deveria ser 300)`);
  check(await balance() < 300, "os 20 depósitos 'deram certo' e faltou dinheiro");

  await reset();
  print("[paralelo x20] ler, calcular e gravar, dentro de transação com retry");
  const attempts = (await Promise.all([...Array(20)].map(() => depositInTransaction(10)))).reduce((a, b) => a + b, 0);
  print(`    saldo final: ${await balance()}, em ${attempts} tentativas`);
  check(await balance() === 300, "nada se perdeu");
  check(attempts > 20, "quem perdeu a disputa recebeu WriteConflict e repetiu");

  await reset();
  print("[paralelo x20] $inc");
  await Promise.all([...Array(20)].map(() => depositAtomic(10)));
  print(`    saldo final: ${await balance()}`);
  check(await balance() === 300, "nada se perdeu, sem transação e sem retry");
};
main(); // o mongosh espera a promise da última linha do arquivo
