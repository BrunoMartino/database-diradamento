// SELECT FOR UPDATE · MongoDB · 01: lost update, e o que entra no lugar do FOR UPDATE
//
// A mesma linha do tempo dos exemplos SQL. Sem controle, as duas requisições
// leem stock = 1, as duas gravam stock = 0 e uma atualização se perde: dois
// pedidos, um decremento. O MongoDB não tem lock de linha para pedir na
// leitura; para um documento só, o equivalente é não separar leitura e
// escrita: a condição vai no filtro, e quem chega depois recebe null em
// vez de esperar. (Travar de verdade, com transação: ../../concurrency_control.)
//
// Rodar: tools/run src/race_conditions/select_for_update/mongodb/01_lost_update_timeline.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.orders.drop();
db.products.insertOne({ _id: 1, name: "widget", stock: 1 });

print("Sem controle");
print("[T1] t1: lê stock");
const seenByT1 = db.products.findOne({ _id: 1 }).stock;
print("[T2] t2: lê stock");
const seenByT2 = db.products.findOne({ _id: 1 }).stock;
check(seenByT1 === 1 && seenByT2 === 1, "as duas leram stock = 1");
print("[T1] t3: calculou 1 - 1 e grava 0");
db.products.updateOne({ _id: 1 }, { $set: { stock: seenByT1 - 1 } });
print("[T2] t4: calculou o mesmo e grava 0 por cima");
db.products.updateOne({ _id: 1 }, { $set: { stock: seenByT2 - 1 } });
print("[T1] [T2] t5: os dois inserem o pedido");
db.orders.insertOne({ productId: 1, userId: 1001, quantity: 1 });
db.orders.insertOne({ productId: 1, userId: 1002, quantity: 1 });
check(db.orders.countDocuments({ productId: 1 }) === 2, "dois pedidos...");
check(db.products.findOne({ _id: 1 }).stock === 0, "...e um decremento só");

print("Com a condição dentro da escrita");
db.orders.deleteMany({});
db.products.updateOne({ _id: 1 }, { $set: { stock: 1 } });
const takeOne = () =>
  db.products.findOneAndUpdate(
    { _id: 1, stock: { $gt: 0 } },
    { $inc: { stock: -1 } },
    { returnDocument: "after" });
print("[T1] decrementa se houver estoque");
check(takeOne().stock === 0, "T1 recebe o documento com stock = 0 e cria o pedido");
db.orders.insertOne({ productId: 1, userId: 1001, quantity: 1 });
print("[T2] a mesma operação");
check(takeOne() === null, "T2 recebe null, sem esperar: 'esgotado'");
check(db.orders.countDocuments({ productId: 1 }) === 1, "um pedido");
check(db.products.findOne({ _id: 1 }).stock === 0, "um decremento");
