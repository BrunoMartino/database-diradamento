// O problema do último item · MongoDB · 02: a transação detecta o conflito
//
// Aqui o MongoDB difere do InnoDB. O mesmo código ingênuo (ler, decidir,
// gravar) dentro de uma transação multi-documento não vende duas vezes: a
// escrita de quem leu um snapshot vencido recebe WriteConflict (112),
// marcado como transitório, e a transação repete do início. Ninguém fica
// esperando: é detectar e repetir, não fila.
//
// Rodar: tools/run src/race_conditions/last_item_problem/mongodb/02_transaction_write_conflict.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.orders.drop();
db.products.insertOne({ _id: 42, name: "last item", stock: 1 });
db.createCollection("orders");

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const dbA = sessionA.getDatabase(db.getName());
const dbB = sessionB.getDatabase(db.getName());

print("[A] abre a transação e lê");
sessionA.startTransaction();
check(dbA.products.findOne({ _id: 42 }).stock === 1, "A leu stock = 1");

print("[B] abre a transação e lê o mesmo estado");
sessionB.startTransaction();
check(dbB.products.findOne({ _id: 42 }).stock === 1, "B leu stock = 1: a leitura de A não travou nada");

print("[A] decide, grava e confirma");
dbA.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
dbA.orders.insertOne({ productId: 42, userId: 1001 });
sessionA.commitTransaction();

print("[B] relê dentro da transação");
check(dbB.products.findOne({ _id: 42 }).stock === 1, "o snapshot de B continua mostrando 1");

print("[B] tenta gravar a decisão tomada com o valor vencido");
try {
  dbB.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
  check(false, "B deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "a escrita de B é recusada: WriteConflict (112)");
  check(error.hasErrorLabel("TransientTransactionError"), "erro transitório: repetir a transação inteira");
  sessionB.abortTransaction();
}

print("[B] repete do início");
sessionB.startTransaction();
check(dbB.products.findOne({ _id: 42 }).stock === 0, "agora B lê 0 e responde 'esgotado' (409)");
sessionB.abortTransaction();

check(db.products.findOne({ _id: 42 }).stock === 0, "estoque em 0");
check(db.orders.countDocuments({ productId: 42 }) === 1, "um pedido só");

// Estoque e pedido são dois documentos: a transação os torna tudo-ou-nada.
// withTransaction repete a função sozinho quando o erro é transitório.
const buyInTransaction = async (userId) => {
  const session = db.getMongo().startSession();
  const database = session.getDatabase(db.getName());
  let answer;
  let attempts = 0;
  try {
    await session.withTransaction(async () => {
      attempts += 1;
      const product = await database.products.findOne({ _id: 42 });
      if (!product || product.stock <= 0) { answer = "sold_out"; return; }
      await new Promise((resolve) => setTimeout(resolve, 50)); // a aplicação trabalhando entre ler e gravar
      await database.products.updateOne({ _id: 42 }, { $inc: { stock: -1 } });
      await database.orders.insertOne({ productId: 42, userId });
      answer = "sold";
    });
  } finally {
    await session.endSession();
  }
  return { answer, attempts };
};

const main = async () => {
  await db.orders.deleteMany({});
  await db.products.updateOne({ _id: 42 }, { $set: { stock: 1 } });
  print("[paralelo x20] buyInTransaction");
  const results = await Promise.all([...Array(20)].map((_, i) => buyInTransaction(1001 + i)));
  const sold = results.filter((result) => result.answer === "sold").length;
  const attempts = results.reduce((sum, result) => sum + result.attempts, 0);
  print(`    respostas: ${sold} x sold, ${20 - sold} x sold_out; ${attempts} tentativas para 20 compradores`);
  check(sold === 1, "um item, um 'vendido'");
  check((await db.products.findOne({ _id: 42 })).stock === 0, "estoque em 0");
  check((await db.orders.countDocuments({ productId: 42 })) === 1, "um pedido");
  check(attempts > 20, "quem perdeu a disputa repetiu a transação");
};
main(); // o mongosh espera a promise da última linha do arquivo
