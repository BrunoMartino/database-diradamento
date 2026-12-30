// Deadlocks · MongoDB · 04: retry como parte do desenho
//
// No MongoDB o retry não é uma defesa extra, é o funcionamento normal de
// uma transação: session.withTransaction repete a função quando o erro
// vem marcado como transitório. 10 pedidos simultâneos, metade em cada
// ordem: todos entram, e o custo aparece no número de tentativas. Travar
// em ordem fixa não elimina a repetição aqui: quem chega depois não entra
// em fila, recebe WriteConflict de qualquer jeito, já na primeira escrita.
//
// Rodar: tools/run src/race_conditions/deadlocks/mongodb/04_retry.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const buyPair = async (first, second) => {
  const session = db.getMongo().startSession();
  const products = session.getDatabase(db.getName()).products;
  let attempts = 0;
  try {
    await session.withTransaction(async () => {
      attempts += 1; // a função roda de novo a cada tentativa: tem de poder repetir
      await products.updateOne({ _id: first }, { $inc: { stock: -1 } });
      await sleep(50); // a aplicação trabalhando entre um item e outro
      await products.updateOne({ _id: second }, { $inc: { stock: -1 } });
    });
  } finally {
    await session.endSession();
  }
  return attempts;
};

const run = async (label, ordered) => {
  await db.products.drop();
  await db.products.insertMany([
    { _id: 1, name: "keyboard", stock: 10 },
    { _id: 2, name: "mouse", stock: 10 },
  ]);
  print(`[paralelo x10] ${label}`);
  const attempts = await Promise.all([...Array(10)].map((_, i) => {
    const [first, second] = i % 2 === 0 ? [1, 2] : [2, 1];
    return ordered ? buyPair(Math.min(first, second), Math.max(first, second)) : buyPair(first, second);
  }));
  const total = attempts.reduce((sum, n) => sum + n, 0);
  const stocks = (await db.products.find().sort({ _id: 1 }).toArray()).map((p) => p.stock).join("/");
  print(`    10 pedidos confirmados em ${total} tentativas; estoque final ${stocks}`);
  check(stocks === "0/0", "os 10 pedidos atendidos, nenhum erro chegou ao cliente");
  return total;
};

const main = async () => {
  const unordered = await run("na ordem em que o pedido chegou", false);
  check(unordered > 10, "houve conflito e repetição");
  const ordered = await run("travando em ordem de _id", true);
  check(ordered > 10, "com ordem fixa também há repetição: quem chega depois não espera, repete");
};
main(); // o mongosh espera a promise da última linha do arquivo
