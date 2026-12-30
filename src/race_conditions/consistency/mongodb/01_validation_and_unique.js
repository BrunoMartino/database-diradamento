// Consistência · MongoDB · 01: consistência em dados, sem chave estrangeira
//
// O MongoDB aceita qualquer documento em qualquer coleção, a menos que a
// coleção declare regras. O que existe para recusar estado inválido:
//   _id                 sempre único (11000)
//   índice único        o UNIQUE do SQL (11000)
//   validador $jsonSchema   campos obrigatórios, tipos, faixas e enum: o
//                       NOT NULL e o CHECK do SQL (121)
// Chave estrangeira não existe: um pedido que aponta para um cliente
// inexistente é aceito. O que se faz no lugar:
//   1. embutir: se o filho só existe dentro do pai, ele vai dentro do
//      documento do pai, e não há referência para quebrar;
//   2. quando a referência é necessária, quem garante é a aplicação,
//      dentro de uma transação que ESCREVE no documento do pai. A escrita
//      faz o papel do lock: apagar o pai ao mesmo tempo vira WriteConflict;
//   3. auditar: um $lookup encontra os órfãos que já existem.
//
// Rodar: tools/run src/race_conditions/consistency/mongodb/01_validation_and_unique.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const codeOf = (action) => { try { action(); return "ok"; } catch (error) { return error.code; } };

db.shop_customers.drop();
db.shop_orders.drop();
db.createCollection("shop_customers", {
  validator: { $jsonSchema: {
    bsonType: "object",
    required: ["email"],
    properties: { email: { bsonType: "string" }, orders: { bsonType: "int", minimum: 0 } },
  } },
});
db.shop_customers.createIndex({ email: 1 }, { unique: true });
db.createCollection("shop_orders", {
  validator: { $jsonSchema: {
    bsonType: "object",
    required: ["customerId", "quantity", "totalCents"],
    properties: {
      quantity: { bsonType: "int", minimum: 1 },
      totalCents: { bsonType: "int", minimum: 0 },
    },
  } },
});
db.shop_customers.insertMany([
  { _id: 1, email: "ana@example.com", orders: NumberInt(1) },
  { _id: 2, email: "bia@example.com", orders: NumberInt(0) },
]);
const order = (id, customerId, quantity, totalCents) =>
  ({ _id: id, customerId, quantity: NumberInt(quantity), totalCents: NumberInt(totalCents) });
db.shop_orders.insertOne(order(10, 1, 2, 5000));

print("[app] tentativas de gravar estado inválido");
check(codeOf(() => db.shop_customers.insertOne({ _id: 1, email: "outra@example.com" })) === 11000,
  "_id repetido: DuplicateKey (11000)");
check(codeOf(() => db.shop_customers.insertOne({ _id: 3, email: "ana@example.com" })) === 11000,
  "índice único: e-mail repetido, DuplicateKey (11000)");
check(codeOf(() => db.shop_customers.insertOne({ _id: 3 })) === 121,
  "campo obrigatório: cliente sem e-mail, DocumentValidationFailure (121)");
check(codeOf(() => db.shop_orders.insertOne(order(11, 1, 0, 1000))) === 121,
  "faixa: pedido com quantidade zero (121)");
check(codeOf(() => db.shop_orders.updateOne({ _id: 10 }, { $set: { totalCents: NumberInt(-1) } })) === 121,
  "o validador também vale para update: total negativo (121)");
check(db.shop_orders.countDocuments() === 1, "depois de cinco tentativas inválidas, a coleção continua com o único pedido válido");

print("[app] o que o MongoDB NÃO recusa: a referência quebrada");
check(codeOf(() => db.shop_orders.insertOne(order(11, 99, 1, 1000))) === "ok", "pedido de um cliente que não existe: aceito");
check(codeOf(() => db.shop_customers.deleteOne({ _id: 1 })) === "ok", "apagar um cliente que tem pedido: aceito");
const orphans = () => db.shop_orders.aggregate([
  { $lookup: { from: "shop_customers", localField: "customerId", foreignField: "_id", as: "customer" } },
  { $match: { customer: { $size: 0 } } },
]).toArray().map((found) => found._id);
print(`    pedidos órfãos encontrados pelo $lookup: ${orphans().join(", ")}`);
check(orphans().length === 2, "ficaram 2 pedidos órfãos, e só uma auditoria os encontra");

// A referência garantida pela aplicação: a transação escreve no pai.
db.shop_orders.deleteMany({});
const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const databaseA = sessionA.getDatabase(db.getName());
const databaseB = sessionB.getDatabase(db.getName());
const placeOrder = (database, newOrder) => {
  // conta o pedido no cliente: se o cliente não existe, nada é alterado e o pedido não entra
  const touched = database.shop_customers.updateOne({ _id: newOrder.customerId }, { $inc: { orders: NumberInt(1) } });
  if (touched.matchedCount === 0) return "cliente não existe";
  database.shop_orders.insertOne(newOrder);
  return "ok";
};

print("[A] abre a transação e faz um pedido para o cliente 2");
sessionA.startTransaction();
check(placeOrder(databaseA, order(12, 2, 1, 1000)) === "ok", "o pedido entra e o documento do cliente foi escrito");

print("[B] em outra transação, tenta apagar o cliente 2");
sessionB.startTransaction();
check(codeOf(() => databaseB.shop_customers.deleteOne({ _id: 2 })) === 112,
  "WriteConflict (112): o cliente está em uso pela transação de A");
sessionB.abortTransaction();
sessionA.commitTransaction();

print("[A] tenta um pedido para um cliente que não existe");
sessionA.startTransaction();
check(placeOrder(databaseA, order(13, 99, 1, 1000)) === "cliente não existe", "a aplicação recusa: nenhum cliente foi encontrado");
sessionA.abortTransaction();
check(orphans().length === 0, "nenhum pedido órfão");
