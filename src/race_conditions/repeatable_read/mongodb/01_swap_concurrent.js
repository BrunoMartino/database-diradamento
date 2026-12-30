// Repeatable read · MongoDB · 01: a troca de aa por bb com as duas transações abertas
//
// O MongoDB não tem um nível chamado REPEATABLE READ. O equivalente é a
// transação multi-documento, que lê de um snapshot (snapshot isolation).
// Dois documentos, um com aa e outro com bb. T1 troca todo aa por bb; T2
// troca todo bb por aa, as duas abertas ao mesmo tempo. Como no
// PostgreSQL, cada uma trabalha sobre o próprio snapshot, ninguém espera,
// ninguém recebe erro, e o resultado é a troca (bb, aa), que nenhuma ordem
// serial produziria.
//
// Rodar: tools/run src/race_conditions/repeatable_read/mongodb/01_swap_concurrent.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.swap_rows.drop();
db.swap_rows.insertMany([{ _id: 1, val: "aa" }, { _id: 2, val: "bb" }]);

const session1 = db.getMongo().startSession();
const session2 = db.getMongo().startSession();
const rows1 = session1.getDatabase(db.getName()).swap_rows;
const rows2 = session2.getDatabase(db.getName()).swap_rows;

print("[T1] abre a transação e troca aa por bb");
session1.startTransaction();
check(rows1.updateMany({ val: "aa" }, { $set: { val: "bb" } }).modifiedCount === 1, "T1 alterou 1 documento: só o _id 1 tem aa");

print("[T2] abre a transação e troca bb por aa");
session2.startTransaction();
check(rows2.updateMany({ val: "bb" }, { $set: { val: "aa" } }).modifiedCount === 1,
  "T2 alterou 1 documento, sem esperar T1: no snapshot dela só o _id 2 tem bb");

check(rows1.countDocuments({ val: "aa" }) === 0, "para T1 não sobrou nenhum aa");
check(rows2.countDocuments({ val: "bb" }) === 0, "para T2 não sobrou nenhum bb");

print("[T1] commit");
session1.commitTransaction();
print("[T2] commit");
session2.commitTransaction();
print("    nenhum erro no commit: as duas escreveram em documentos diferentes");

const values = db.swap_rows.find().sort({ _id: 1 }).toArray().map((row) => row.val);
print("    resultado: (" + values.join(", ") + ")");
check(values[0] === "bb" && values[1] === "aa", "os valores trocaram de lugar, o que nenhuma ordem serial deixaria");
