// Repeatable read · MongoDB · 02: quando as duas querem o MESMO documento
//
// O exemplo 01 passou sem erro porque T1 e T2 escreveram em documentos
// diferentes. Quando as duas tentam gravar o mesmo documento, a segunda
// não espera: recebe WriteConflict (112) na hora, marcado como
// TransientTransactionError. O tratamento é abortar e repetir a transação
// inteira, que então parte de um snapshot novo. No PostgreSQL a segunda
// espera e só recebe o 40001 se a primeira commitar; aqui o erro vem antes
// de a primeira terminar.
//
// Rodar: tools/run src/race_conditions/repeatable_read/mongodb/02_same_document_conflict.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.swap_rows.drop();
db.swap_rows.insertMany([{ _id: 1, val: "aa" }, { _id: 2, val: "bb" }]);

const session1 = db.getMongo().startSession();
const session2 = db.getMongo().startSession();
const rows1 = session1.getDatabase(db.getName()).swap_rows;
const rows2 = session2.getDatabase(db.getName()).swap_rows;

print("[T1] abre a transação e troca aa por bb");
session1.startTransaction();
check(rows1.updateMany({ val: "aa" }, { $set: { val: "bb" } }).modifiedCount === 1, "T1 alterou o _id 1");

print("[T2] abre a transação e troca aa por cc: quer o mesmo documento");
session2.startTransaction();
try {
  rows2.updateMany({ val: "aa" }, { $set: { val: "cc" } });
  check(false, "T2 deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "T2 recebe WriteConflict (112) na hora, com T1 ainda aberta");
  check(error.hasErrorLabel("TransientTransactionError"), "o erro vem marcado como transitório: repetir a transação");
  session2.abortTransaction();
}

print("[T1] commit");
session1.commitTransaction();

print("[T2] repete a transação do início");
session2.startTransaction();
check(rows2.updateMany({ val: "aa" }, { $set: { val: "cc" } }).modifiedCount === 0,
  "o snapshot é novo: não existe mais aa para trocar");
session2.commitTransaction();
check(db.swap_rows.findOne({ _id: 1 }).val === "bb", "a escrita de T1 não foi sobrescrita");

// O conflito também aparece quando a outra escrita já commitou, se ela
// aconteceu depois do snapshot da transação.
print("[T2] abre a transação e lê o _id 2 (o snapshot nasce aqui)");
session2.startTransaction();
check(rows2.findOne({ _id: 2 }).val === "bb", "T2 leu bb");

print("[fora de transação] outra escrita altera o _id 2 e termina");
db.swap_rows.updateOne({ _id: 2 }, { $set: { val: "zz" } });
check(rows2.findOne({ _id: 2 }).val === "bb", "T2 continua lendo bb: a leitura é repetível");

print("[T2] tenta gravar o _id 2 com base no que leu");
try {
  rows2.updateOne({ _id: 2 }, { $set: { val: "cc" } });
  check(false, "T2 deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "WriteConflict (112): o documento mudou depois do snapshot de T2");
  session2.abortTransaction();
}
check(db.swap_rows.findOne({ _id: 2 }).val === "zz", "a escrita que T2 não viu não foi sobrescrita");
