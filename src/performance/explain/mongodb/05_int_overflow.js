// EXPLAIN · MongoDB · 05: o contador que estoura não é a chave
//
// O _id padrão do MongoDB é um ObjectId de 12 bytes, gerado pelo cliente:
// não existe sequência para estourar. O risco do int de 32 bits aparece
// quando a aplicação mantém um contador próprio. Aqui o servidor ajuda:
// $inc num Int32 que passa de 2.147.483.647 promove o campo para Int64 em
// vez de falhar. O Int64, esse sim, falha no limite.
//
// Rodar: tools/run src/performance/explain/mongodb/05_int_overflow.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.notification_counters.drop();

print("[1] _id padrão");
const inserted = db.notification_counters.insertOne({ kind: "padrão" });
print("    _id gerado: " + inserted.insertedId);
check(inserted.insertedId instanceof ObjectId && bsonsize({ _id: inserted.insertedId }) === 22,
  "ObjectId de 12 bytes (documento { _id } com 22 bytes), sem sequência");

print("[2] contador Int32 no limite");
db.notification_counters.insertOne({ _id: "int32", next: NumberInt(2147483647) });
db.notification_counters.updateOne({ _id: "int32" }, { $inc: { next: 1 } });
const promoted = db.notification_counters.aggregate([
  { $match: { _id: "int32" } }, { $project: { next: 1, type: { $type: "$next" } } },
]).toArray()[0];
print(`    depois do $inc: ${promoted.next} (${promoted.type})`);
check(promoted.type === "long" && promoted.next.toString() === "2147483648", "$inc promoveu o campo de int para long: 2147483648");

print("[3] contador Int64 no limite");
db.notification_counters.insertOne({ _id: "int64", next: NumberLong("9223372036854775807") });
try {
  db.notification_counters.updateOne({ _id: "int64" }, { $inc: { next: 1 } });
  check(false, "o $inc deveria ter falhado");
} catch (error) {
  print("    erro: " + error.message);
  check(error.code === 2, "no limite do Int64 o $inc falha (BadValue, 2)");
}

db.notification_counters.drop();
