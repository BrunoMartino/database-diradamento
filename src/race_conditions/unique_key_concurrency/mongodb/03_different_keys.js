// Chave única e concorrência · MongoDB · 03: chaves diferentes não esperam
//
// A disputa é pela chave, não pela coleção. Com as duas transações
// abertas, A insere o _id 4 e B insere o _id 3: nenhuma espera a outra,
// nenhuma recebe WriteConflict e as duas commitam. Com 20 inserts de _ids
// diferentes ao mesmo tempo, os 20 passam.
//
// Rodar: tools/run src/race_conditions/unique_key_concurrency/mongodb/03_different_keys.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.tickets.drop();
db.tickets.insertMany([{ _id: 1, owner: "ana" }, { _id: 2, owner: "bia" }]);

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const ticketsA = sessionA.getDatabase(db.getName()).tickets;
const ticketsB = sessionB.getDatabase(db.getName()).tickets;

print("[A] abre a transação, insere o _id 4 e não commita");
sessionA.startTransaction();
check(ticketsA.insertOne({ _id: 4, owner: "ana" }).insertedId === 4, "A inseriu o _id 4");

print("[B] abre a transação e insere o _id 3 com A ainda aberta");
sessionB.startTransaction();
check(ticketsB.insertOne({ _id: 3, owner: "bia" }).insertedId === 3, "B inseriu o _id 3 na hora, sem esperar e sem WriteConflict");

print("[B] commita antes de A");
sessionB.commitTransaction();
print("[A] commita");
sessionA.commitTransaction();
check(db.tickets.countDocuments() === 4, "as quatro chaves estão lá");

// Insere e devolve "ok" ou o código do erro.
const tryInsert = async (doc) => {
  try { await db.tickets.insertOne(doc); return "ok"; } catch (error) { return error.code; }
};

const main = async () => {
  print("[paralelo x20] insertOne com _ids diferentes");
  const codes = await Promise.all([...Array(20)].map((_, i) => tryInsert({ _id: 100 + i, owner: "cliente " + (i + 1) })));
  check(codes.every((code) => code === "ok"), "20 inserts, nenhum erro");
  check(await db.tickets.countDocuments() === 24, "24 documentos na coleção");
};
main(); // o mongosh espera a promise da última linha do arquivo
