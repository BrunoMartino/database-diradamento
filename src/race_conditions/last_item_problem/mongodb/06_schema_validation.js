// O problema do último item · MongoDB · 06: o que a validação de schema segura
//
// O equivalente ao CHECK (stock >= 0) é um validator com $jsonSchema na
// coleção. Como o CHECK, ele confere o documento gravado, não a decisão.
// Barra o estoque negativo quando a escrita é relativa ($inc): a venda a
// mais vira o erro 121. Não barra o lost update de quem grava com $set o
// valor que calculou na aplicação.
//
// Rodar: tools/run src/race_conditions/last_item_problem/mongodb/06_schema_validation.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.orders.drop();
db.createCollection("products", {
  validator: { $jsonSchema: { bsonType: "object", properties: { stock: { bsonType: "int", minimum: 0 } } } },
});
db.products.insertOne({ _id: 42, name: "last item", stock: NumberInt(1) });

print("[A] e [B] leem stock = 1");
const seenByA = db.products.findOne({ _id: 42 });
const seenByB = db.products.findOne({ _id: 42 });
check(seenByA.stock === 1 && seenByB.stock === 1, "as duas leram 1");

print("[A] decrementa com $inc");
check(db.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } }).modifiedCount === 1, "a venda de A entra");
print("[B] decrementa com $inc");
try {
  db.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
  check(false, "B deveria ter sido barrado pelo validator");
} catch (error) {
  check(error.code === 121, "1 - 1 - 1 = -1: DocumentValidationFailure (121)");
}
check(db.products.findOne({ _id: 42 }).stock === 0, "não vendeu a mais, mas B recebeu um erro em vez de 'esgotado'");

print("estoque 10; [A] e [B] leem 10 e gravam com $set o valor que calcularam");
db.products.updateOne({ _id: 42 }, { $set: { stock: NumberInt(10) } });
const stockSeenByA = db.products.findOne({ _id: 42 }).stock;
const stockSeenByB = db.products.findOne({ _id: 42 }).stock;
db.products.updateOne({ _id: 42 }, { $set: { stock: NumberInt(stockSeenByA - 1) } });
db.orders.insertOne({ productId: 42, userId: 1001 });
db.products.updateOne({ _id: 42 }, { $set: { stock: NumberInt(stockSeenByB - 1) } });
db.orders.insertOne({ productId: 42, userId: 1002 });
check(db.products.findOne({ _id: 42 }).stock === 9, "o validator aceita (9 >= 0): dois pedidos, um decremento");
check(db.orders.countDocuments({ productId: 42 }) === 2, "sumiu uma unidade");
