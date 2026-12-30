// O problema do último item · MongoDB · 04: update atômico condicional
//
// É o padrão natural no MongoDB: a condição (stock > 0) vai no filtro e o
// decremento no update. findOneAndUpdate é atômico num documento só. Quem
// perdeu não recebe erro: recebe null.
//
// Rodar: tools/run src/race_conditions/last_item_problem/mongodb/04_atomic_conditional_update.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.orders.drop();
db.products.insertOne({ _id: 42, name: "last item", stock: 1 });

const takeOne = () =>
  db.products.findOneAndUpdate(
    { _id: 42, stock: { $gt: 0 } },
    { $inc: { stock: -1 } },
    { returnDocument: "after" });

print("[A] decrementa se houver estoque");
const productA = takeOne();
check(productA !== null && productA.stock === 0, "A recebeu o documento já com stock = 0: vendeu");
db.orders.insertOne({ productId: 42, userId: 1001 });

print("[B] a mesma operação");
check(takeOne() === null, "B recebeu null: ninguém decrementou, responde 'esgotado' (409)");
check(db.products.findOne({ _id: 42 }).stock === 0, "estoque em 0");

// 20 compradores e 5 itens: decremento atômico e, se passou, o pedido.
const buyAtomic = async (userId) => {
  const product = await db.products.findOneAndUpdate(
    { _id: 42, stock: { $gt: 0 } },
    { $inc: { stock: -1 } },
    { returnDocument: "after" });
  if (!product) return "sold_out";
  await db.orders.insertOne({ productId: 42, userId });
  return "sold";
};

const main = async () => {
  await db.products.updateOne({ _id: 42 }, { $set: { stock: 1 } });
  print("[paralelo x20] updateOne com stock > 0 no filtro, último item");
  const results = await Promise.all(
    [...Array(20)].map(() => db.products.updateOne({ _id: 42, stock: { $gt: 0 } }, { $inc: { stock: -1 } })));
  const modified = results.reduce((sum, result) => sum + result.modifiedCount, 0);
  print(`    documentos modificados, somando os 20: ${modified}`);
  check(modified === 1, "nenhum erro, uma escrita só");

  await db.orders.deleteMany({});
  await db.products.updateOne({ _id: 42 }, { $set: { stock: 5 } });
  print("[paralelo x20] buyAtomic, 5 itens");
  const answers = await Promise.all([...Array(20)].map((_, i) => buyAtomic(1001 + i)));
  const sold = answers.filter((answer) => answer === "sold").length;
  print(`    respostas: ${sold} x sold, ${20 - sold} x sold_out`);
  check(sold === 5, "5 itens, 5 'vendido', nenhuma tentativa repetida");
  check((await db.products.findOne({ _id: 42 })).stock === 0, "estoque em 0");
  check((await db.orders.countDocuments({ productId: 42 })) === 5, "5 pedidos");
};
main(); // o mongosh espera a promise da última linha do arquivo
