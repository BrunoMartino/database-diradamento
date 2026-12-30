// Repeatable read · MongoDB · 03: travar antes de executar
//
// O MongoDB não tem LOCK TABLE nem SELECT ... FOR UPDATE. Para a troca do
// exemplo 01 terminar como se uma transação rodasse depois da outra, as
// duas precisam disputar o MESMO documento antes de olhar para os dados:
// a primeira operação de cada transação é uma escrita num documento de
// guarda. Quem chega depois recebe WriteConflict (112) e repete; na
// repetição o snapshot já inclui o que a primeira gravou. O resultado é
// (aa, aa), o de T1 depois T2.
//
// Rodar: tools/run src/race_conditions/repeatable_read/mongodb/03_lock_first.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.swap_rows.drop();
db.swap_rows.insertMany([{ _id: 1, val: "aa" }, { _id: 2, val: "bb" }]);
db.swap_guards.drop();
db.swap_guards.insertOne({ _id: "swap_rows", holder: null });

const session1 = db.getMongo().startSession();
const session2 = db.getMongo().startSession();
const database1 = session1.getDatabase(db.getName());
const database2 = session2.getDatabase(db.getName());
// a escrita no documento de guarda faz o papel do lock
const takeGuard = (database, holder) =>
  database.swap_guards.updateOne({ _id: "swap_rows" }, { $set: { holder } });

print("[T1] abre a transação, escreve no documento de guarda e troca aa por bb");
session1.startTransaction();
takeGuard(database1, "T1");
check(database1.swap_rows.updateMany({ val: "aa" }, { $set: { val: "bb" } }).modifiedCount === 1, "T1 alterou 1 documento");

print("[T2] abre a transação e tenta o mesmo documento de guarda");
session2.startTransaction();
try {
  takeGuard(database2, "T2");
  check(false, "T2 deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "T2 recebe WriteConflict (112) antes de ler qualquer dado");
  session2.abortTransaction();
}

print("[T1] commit");
session1.commitTransaction();

print("[T2] repete a transação do início");
session2.startTransaction();
takeGuard(database2, "T2");
check(database2.swap_rows.updateMany({ val: "bb" }, { $set: { val: "aa" } }).modifiedCount === 2,
  "o snapshot novo já tem bb nos dois documentos: T2 altera os 2");
session2.commitTransaction();

const values = db.swap_rows.find().sort({ _id: 1 }).toArray().map((row) => row.val);
print("    resultado: (" + values.join(", ") + ")");
check(values[0] === "aa" && values[1] === "aa", "um valor só na coleção: o resultado de T1 depois T2");
