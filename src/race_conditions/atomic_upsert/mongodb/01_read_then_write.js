// Upsert atômico · MongoDB · 01: ler, depois inserir ou atualizar
//
// O contador de visitas feito "na mão": busca o documento; se não existe,
// insertOne com 1; se existe, grava com $set o valor lido + 1. Há duas
// corridas aqui. Na criação, as duas requisições não acham o documento e
// as duas inserem: uma recebe 11000. Na atualização, as duas leem o mesmo
// valor e uma visita some (lost update).
//
// Rodar: tools/run src/race_conditions/atomic_upsert/mongodb/01_read_then_write.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.pageViews.drop();

print("[A] [B] consultam: a página ainda não tem contador");
const firstSeenByA = db.pageViews.findOne({ _id: "/home" });
const firstSeenByB = db.pageViews.findOne({ _id: "/home" });
check(firstSeenByA === null && firstSeenByB === null, "as duas receberam null");
print("[A] insere");
db.pageViews.insertOne({ _id: "/home", viewCount: 1 });
print("[B] insere");
try {
  db.pageViews.insertOne({ _id: "/home", viewCount: 1 });
  check(false, "B deveria ter recebido chave duplicada");
} catch (error) {
  check(error.code === 11000, "B decidiu com base numa ausência que já não vale: erro 11000");
}

print("[A] [B] leem o contador e gravam o valor lido + 1");
const seenByA = db.pageViews.findOne({ _id: "/home" }).viewCount;
const seenByB = db.pageViews.findOne({ _id: "/home" }).viewCount;
db.pageViews.updateOne({ _id: "/home" }, { $set: { viewCount: seenByA + 1 } });
db.pageViews.updateOne({ _id: "/home" }, { $set: { viewCount: seenByB + 1 } });
check(db.pageViews.findOne({ _id: "/home" }).viewCount === 2, "quatro visitas (uma delas com erro), contador em 2");

// 50 visitas simultâneas numa página sem contador.
const countViewNaive = async (url) => {
  const page = await db.pageViews.findOne({ _id: url });
  await new Promise((resolve) => setTimeout(resolve, 20)); // a aplicação trabalhando entre ler e gravar
  try {
    if (!page) await db.pageViews.insertOne({ _id: url, viewCount: 1 });
    else await db.pageViews.updateOne({ _id: url }, { $set: { viewCount: page.viewCount + 1 } });
    return "ok";
  } catch (error) {
    if (error.code === 11000) return "duplicate";
    throw error;
  }
};

const main = async () => {
  print("[paralelo x50] countViewNaive");
  const answers = await Promise.all([...Array(50)].map(() => countViewNaive("/pricing")));
  const duplicates = answers.filter((answer) => answer === "duplicate").length;
  const viewCount = (await db.pageViews.findOne({ _id: "/pricing" })).viewCount;
  print(`    ${duplicates} visitas com erro 11000; contador em ${viewCount}`);
  check(duplicates > 0, "várias falham tentando criar o mesmo documento");
  check(viewCount < 50, "50 visitas, e o contador ficou longe de 50");
};
main(); // o mongosh espera a promise da última linha do arquivo
