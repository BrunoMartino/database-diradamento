// Upsert atômico · MongoDB · 02: updateOne com upsert e $inc
//
// Uma operação só, sem leitura prévia: se o documento existe, $inc soma;
// se não existe, o upsert cria o documento a partir do filtro e aplica o
// $inc sobre zero. $setOnInsert grava campos só na criação. Com o _id no
// filtro, a unicidade vem do índice do próprio _id: 50 visitas ao mesmo
// tempo numa página nova não geram erro e o contador fecha.
//
// Rodar: tools/run src/race_conditions/atomic_upsert/mongodb/02_upsert_inc.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.pageViews.drop();

const countView = (url) =>
  db.pageViews.updateOne(
    { _id: url },
    { $inc: { viewCount: 1 }, $set: { lastViewed: new Date() }, $setOnInsert: { firstViewed: new Date() } },
    { upsert: true });

print("[A] primeira visita: o documento não existe");
const first = countView("/home");
check(first.upsertedCount === 1 && first.modifiedCount === 0, "o upsert criou o documento (upsertedCount = 1)");
const firstViewed = db.pageViews.findOne({ _id: "/home" }).firstViewed;
print("[A] segunda visita: o documento existe");
const second = countView("/home");
check(second.upsertedCount === 0 && second.modifiedCount === 1, "a mesma operação atualizou (modifiedCount = 1)");
const page = db.pageViews.findOne({ _id: "/home" });
check(page.viewCount === 2, "contador em 2");
check(page.firstViewed.getTime() === firstViewed.getTime(), "$setOnInsert não mexeu em firstViewed na atualização");

const main = async () => {
  print("[paralelo x50] 50 visitas simultâneas numa página sem contador");
  const results = await Promise.all([...Array(50)].map(() => countView("/pricing")));
  const upserted = results.reduce((sum, result) => sum + result.upsertedCount, 0);
  const modified = results.reduce((sum, result) => sum + result.modifiedCount, 0);
  print(`    nenhum erro; ${upserted} criou o documento, ${modified} atualizaram`);
  check(upserted === 1 && modified === 49, "uma criação, 49 atualizações");
  check((await db.pageViews.findOne({ _id: "/pricing" })).viewCount === 50, "e o contador fecha: 50");
};
main(); // o mongosh espera a promise da última linha do arquivo
