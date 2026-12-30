// O problema do último item · MongoDB · 01: check-then-act
//
// Estoque = 1 e dois cliques ao mesmo tempo. As duas requisições leem
// stock = 1, as duas decidem vender na aplicação e as duas gravam: dois
// pedidos para um item e estoque em -1 (overselling).
//
// Rodar: tools/run src/race_conditions/last_item_problem/mongodb/01_check_then_act.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.orders.drop();
db.products.insertOne({ _id: 42, name: "last item", stock: 1 });

print("[A] lê o estoque");
const seenByA = db.products.findOne({ _id: 42 });
print("[B] lê o mesmo estado, antes de A gravar");
const seenByB = db.products.findOne({ _id: 42 });
check(seenByA.stock === 1 && seenByB.stock === 1, "as duas leram stock = 1");

print("[A] a aplicação viu stock > 0: vende");
db.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
db.orders.insertOne({ productId: 42, userId: 1001 });
print("[B] a aplicação decidiu com um valor que já não vale: vende também");
db.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
db.orders.insertOne({ productId: 42, userId: 1002 });

check(db.products.findOne({ _id: 42 }).stock === -1, "estoque em -1");
check(db.orders.countDocuments({ productId: 42 }) === 2, "dois pedidos para um item");

// A mesma corrida com 20 compradores de uma vez: cada um lê, "pensa" 50 ms e grava.
const buyNaive = async (userId) => {
  const product = await db.products.findOne({ _id: 42 });
  if (product.stock <= 0) return "sold_out";
  await new Promise((resolve) => setTimeout(resolve, 50)); // a aplicação trabalhando entre ler e gravar
  await db.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
  await db.orders.insertOne({ productId: 42, userId });
  return "sold";
};

const main = async () => {
  await db.orders.deleteMany({});
  await db.products.updateOne({ _id: 42 }, { $set: { stock: 1 } });
  print("[paralelo x20] buyNaive");
  const answers = await Promise.all([...Array(20)].map((_, i) => buyNaive(1001 + i)));
  const sold = answers.filter((answer) => answer === "sold").length;
  const stock = (await db.products.findOne({ _id: 42 })).stock;
  print(`    respostas: ${sold} x sold, ${20 - sold} x sold_out; estoque final ${stock}`);
  check(sold > 1, "um item, vários 'vendido'");
  check(stock < 0, "o estoque ficou negativo");
};
main(); // o mongosh espera a promise da última linha do arquivo
