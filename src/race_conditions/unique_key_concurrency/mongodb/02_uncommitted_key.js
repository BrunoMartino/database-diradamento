// Chave única e concorrência · MongoDB · 02: escrita não commitada e invisível
//
// A insere o _id 2 dentro de uma transação e não commita. Ninguém enxerga
// esse documento (se enxergasse, seria dirty read), mas a chave já está em
// disputa. O que acontece com quem tenta o MESMO _id depende de onde a
// segunda escrita roda:
//   dentro de outra transação -> não espera: WriteConflict (112) na hora,
//                                marcado como transitório; repetir a transação
//   fora de transação         -> espera A terminar, como no PostgreSQL e no MySQL:
//                                A commita -> DuplicateKey (11000)
//                                A aborta  -> sucesso
// Com cinco escritas na fila e A abortando, uma fica com a chave e quatro
// recebem 11000 (no MySQL, as quatro receberiam deadlock).
//
// Rodar: tools/run src/race_conditions/unique_key_concurrency/mongodb/02_uncommitted_key.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

db.tickets.drop();
db.tickets.insertOne({ _id: 1, owner: "ana" });

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const ticketsA = sessionA.getDatabase(db.getName()).tickets;
const ticketsB = sessionB.getDatabase(db.getName()).tickets;

// Uma escrita fora de transação que fica pendente enquanto o cenário anda.
// Devolve um estado que diz se a escrita já terminou e com que resultado.
const pendingInsert = (doc) => {
  const state = { settled: false, result: null };
  const run = async () => {
    try { await db.tickets.insertOne(doc); state.result = "ok"; } catch (error) { state.result = error.code; }
    state.settled = true;
  };
  run();
  return state;
};
const settle = async (state) => { while (!state.settled) await sleep(20); return state.result; };

const main = async () => {
  print("[A] abre a transação, insere o _id 2 e não commita");
  sessionA.startTransaction();
  await ticketsA.insertOne({ _id: 2, owner: "ana" });
  check(await ticketsA.countDocuments({ _id: 2 }) === 1, "A enxerga o próprio insert");
  check(await db.tickets.countDocuments({ _id: 2 }) === 0, "fora da transação o documento não existe: sem dirty read");

  print("[B] em outra transação, tenta inserir o mesmo _id 2");
  sessionB.startTransaction();
  check(await ticketsB.countDocuments({ _id: 2 }) === 0, "B também não enxerga o documento de A");
  try {
    await ticketsB.insertOne({ _id: 2, owner: "bia" });
    check(false, "B deveria ter recebido WriteConflict");
  } catch (error) {
    check(error.code === 112, "B não espera: WriteConflict (112) na hora");
    check(error.hasErrorLabel("TransientTransactionError"), "o erro vem marcado como transitório: repetir a transação");
    await sessionB.abortTransaction();
  }

  print("[C] fora de transação, tenta inserir o mesmo _id 2");
  const insertC = pendingInsert({ _id: 2, owner: "caio" });
  await sleep(500);
  check(!insertC.settled, "C está congelada: nem erro nem sucesso enquanto A não termina");

  print("[A] confirma");
  await sessionA.commitTransaction();
  check(await settle(insertC) === 11000, "C acorda com DuplicateKey (11000)");

  print("[B] repete a transação, como o erro transitório manda");
  sessionB.startTransaction();
  try {
    await ticketsB.insertOne({ _id: 2, owner: "bia" });
    check(false, "B deveria ter recebido chave duplicada");
  } catch (error) {
    check(error.code === 11000, "agora a chave está commitada: DuplicateKey (11000), tentar outro _id");
    await sessionB.abortTransaction();
  }

  print("[A] abre outra transação, insere o _id 3 e não commita");
  sessionA.startTransaction();
  await ticketsA.insertOne({ _id: 3, owner: "ana" });

  print("[C] fora de transação, tenta inserir o mesmo _id 3");
  const secondC = pendingInsert({ _id: 3, owner: "caio" });
  await sleep(500);
  check(!secondC.settled, "C congela do mesmo jeito");

  print("[A] desiste");
  await sessionA.abortTransaction();
  check(await settle(secondC) === "ok", "a chave ficou livre: o insert de C entra");
  check((await db.tickets.findOne({ _id: 3 })).owner === "caio", "o _id 3 ficou com quem esperou");

  print("[A] abre outra transação, insere o _id 4 e não commita");
  sessionA.startTransaction();
  await ticketsA.insertOne({ _id: 4, owner: "ana" });

  print("[paralelo x5] fora de transação, cinco inserts do mesmo _id 4");
  const queue = [...Array(5)].map((_, i) => pendingInsert({ _id: 4, owner: "cliente " + (i + 1) }));
  await sleep(500);
  check(queue.every((state) => !state.settled), "os cinco estão congelados");

  print("[A] desiste");
  await sessionA.abortTransaction();
  const results = [];
  for (const state of queue) results.push(await settle(state));
  const won = results.filter((result) => result === "ok").length;
  const duplicated = results.filter((result) => result === 11000).length;
  print(`    ${won} sem erro, ${duplicated} x erro 11000`);
  check(won === 1 && duplicated === 4, "um fica com a chave, quatro recebem chave duplicada");

  await sessionA.endSession();
  await sessionB.endSession();
};
main(); // o mongosh espera a promise da última linha do arquivo
