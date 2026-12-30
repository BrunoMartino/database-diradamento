// O problema do último item · MongoDB · 05: lock otimista
//
// O documento carrega uma versão; ela entra no filtro do update. Com um
// item, funciona: 1 vende, o outro recebe null. Com 5 itens aparece o
// custo: null quer dizer "alguém mexeu", não "esgotou". Sem repetir, 20
// compradores levam 1 item e sobram 4; com retry, os 5 saem, ao preço de
// tentativas refeitas.
//
// Lock otimista só com autorização explícita do desenvolvedor: ver
// ../../concurrency_control.
//
// Rodar: tools/run src/race_conditions/last_item_problem/mongodb/05_optimistic_lock.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.orders.drop();
db.products.insertOne({ _id: 42, name: "last item", stock: 1, version: 7 });

const sell = (version) =>
  db.products.findOneAndUpdate(
    { _id: 42, version },
    { $inc: { stock: -1, version: 1 } },
    { returnDocument: "after" });

print("[A] lê estoque e versão; ninguém trava nada");
const seenByA = db.products.findOne({ _id: 42 });
print("[B] lê a mesma versão");
const seenByB = db.products.findOne({ _id: 42 });
check(seenByA.version === 7 && seenByB.version === 7, "as duas leram a versão 7");

print("[A] grava: a versão ainda é 7");
check(sell(seenByA.version).version === 8, "a venda de A entra e a versão vira 8");
print("[B] tenta com a versão 7");
check(sell(seenByB.version) === null, "null = conflito de versão: alguém mexeu antes");
print("[B] relê");
check(db.products.findOne({ _id: 42 }).stock === 0, "versão 8, estoque 0: agora sim B sabe que esgotou");

const buyOptimistic = async (userId) => {
  for (let attempts = 1; ; attempts += 1) {
    const product = await db.products.findOne({ _id: 42 });
    if (product.stock <= 0) return { answer: "sold_out", attempts };
    await new Promise((resolve) => setTimeout(resolve, 20)); // a aplicação trabalhando, sem lock
    const updated = await db.products.findOneAndUpdate(
      { _id: 42, version: product.version },
      { $inc: { stock: -1, version: 1 } },
      { returnDocument: "after" });
    if (updated) {
      await db.orders.insertOne({ productId: 42, userId });
      return { answer: "sold", attempts };
    }
  }
};

const main = async () => {
  await db.products.updateOne({ _id: 42 }, { $set: { stock: 5, version: 7 } });
  print("[paralelo x20] 5 itens, todos leram a versão 7 e tentam uma vez só");
  const once = await Promise.all(
    [...Array(20)].map(() =>
      db.products.updateOne({ _id: 42, version: 7 }, { $inc: { stock: -1, version: 1 } })));
  const modified = once.reduce((sum, result) => sum + result.modifiedCount, 0);
  const left = (await db.products.findOne({ _id: 42 })).stock;
  print(`    documentos modificados: ${modified}; estoque que sobrou: ${left}`);
  check(modified === 1 && left === 4, "uma venda; 19 ouviram 'conflito' com 4 itens sobrando");

  await db.products.updateOne({ _id: 42 }, { $set: { stock: 5, version: 7 } });
  print("[paralelo x20] buyOptimistic, com retry");
  const results = await Promise.all([...Array(20)].map((_, i) => buyOptimistic(1001 + i)));
  const sold = results.filter((result) => result.answer === "sold").length;
  const attempts = results.reduce((sum, result) => sum + result.attempts, 0);
  print(`    respostas: ${sold} x sold, ${20 - sold} x sold_out; ${attempts} tentativas para 20 compradores`);
  check(sold === 5, "agora os 5 itens saem");
  check((await db.products.findOne({ _id: 42 })).stock === 0, "estoque em 0");
  check(attempts > 20, "o trabalho refeito aparece nas tentativas");
};
main(); // o mongosh espera a promise da última linha do arquivo
