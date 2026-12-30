// Serializable · MongoDB · 01: não existe SERIALIZABLE; a ordem serial vem de um conflito forçado
//
// A transação do MongoDB lê de um snapshot e só detecta conflito entre
// escritas no mesmo documento. Não há nível SERIALIZABLE, nem detecção
// como a do PostgreSQL, nem lock de leitura como o do InnoDB: a troca de
// aa por bb com duas transações abertas termina em (bb, aa) sem erro
// nenhum (ver repeatable_read/mongodb/01).
//
// Para o resultado ser o de uma transação depois da outra, as transações
// que não podem se cruzar escrevem primeiro num mesmo documento de guarda.
// A escrita simultânea vira WriteConflict (112), e session.withTransaction
// repete quem perdeu. Aqui 20 clientes rodam ao mesmo tempo uma transação
// que sorteia a direção (todo aa vira bb, ou todo bb vira aa) sobre dez
// documentos, cinco de cada. Em qualquer ordem serial a coleção termina
// com um valor só; é o que se confere.
//
// Rodar: tools/run src/race_conditions/serializable/mongodb/01_serial_by_conflict.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

db.swap_rows.drop();
db.swap_rows.insertMany([...Array(10)].map((_, i) => ({ _id: i + 1, val: i < 5 ? "aa" : "bb" })));
db.swap_guards.drop();
db.swap_guards.insertOne({ _id: "swap_rows", turns: 0 });

const swapStep = async (client) => {
  const session = db.getMongo().startSession();
  const database = session.getDatabase(db.getName());
  const from = Math.random() < 0.5 ? "aa" : "bb";
  const to = from === "aa" ? "bb" : "aa";
  let attempts = 0;
  try {
    await session.withTransaction(async () => {
      attempts += 1;
      // a primeira operação é a escrita no documento de guarda: é ela que força a fila
      await database.swap_guards.updateOne({ _id: "swap_rows" }, { $inc: { turns: 1 } });
      await database.swap_rows.countDocuments({ val: from });                 // a aplicação lê...
      await sleep(20);                                                        // ...trabalha...
      await database.swap_rows.updateMany({ val: from }, { $set: { val: to } }); // ...e grava
    });
  } finally {
    await session.endSession();
  }
  return { client, attempts };
};

const main = async () => {
  print("[paralelo x20] swapStep, com escrita no documento de guarda");
  const results = await Promise.all([...Array(20)].map((_, i) => swapStep("cliente " + (i + 1))));
  const attempts = results.reduce((sum, result) => sum + result.attempts, 0);
  const values = await db.swap_rows.distinct("val");
  const turns = (await db.swap_guards.findOne({ _id: "swap_rows" })).turns;
  print(`    20 transações commitadas em ${attempts} tentativas; valores na coleção: ${values.join(", ")}`);
  check(turns === 20, "as 20 transações commitaram, uma de cada vez (o contador da guarda marca 20)");
  check(attempts > 20, "quem perdeu a disputa pela guarda recebeu WriteConflict e repetiu");
  check(values.length === 1, "um valor só na coleção, como em qualquer execução uma depois da outra");
};
main(); // o mongosh espera a promise da última linha do arquivo
