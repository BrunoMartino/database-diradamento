// Chave única e concorrência · MongoDB · 04: vale para qualquer índice único, não só para o _id
//
// O _id aqui é o ObjectId gerado pelo driver e nunca colide; a disputa é
// pelo e-mail, protegido por um índice único. 20 inserts cadastram o
// mesmo e-mail no mesmo instante: um vence, 19 recebem 11000. Quem não
// quer tratar erro usa upsert com $setOnInsert: os 20 terminam sem erro e
// só um documento é criado.
//
// Rodar: tools/run src/race_conditions/unique_key_concurrency/mongodb/04_unique_column.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.signups.drop();
db.signups.createIndex({ email: 1 }, { unique: true });

// Insere e devolve "ok" ou o código do erro.
const tryInsert = async (doc) => {
  try { await db.signups.insertOne(doc); return "ok"; } catch (error) { return error.code; }
};
// Cria o documento só se ele não existir; devolve quantos criou (0 ou 1) ou o código do erro.
const tryUpsert = async (email) => {
  try {
    const result = await db.signups.updateOne({ email }, { $setOnInsert: { email } }, { upsert: true });
    return result.upsertedCount;
  } catch (error) {
    return "erro " + error.code;
  }
};

const main = async () => {
  print("[paralelo x20] insertOne({ email: 'ana@example.com' })");
  const codes = await Promise.all([...Array(20)].map(() => tryInsert({ email: "ana@example.com" })));
  const won = codes.filter((code) => code === "ok").length;
  const duplicated = codes.filter((code) => code === 11000).length;
  print(`    ${won} sem erro, ${duplicated} x erro 11000`);
  check(won === 1 && duplicated === 19, "um cadastro, 19 erros de chave duplicada");
  check(await db.signups.countDocuments({ email: "ana@example.com" }) === 1, "o e-mail existe uma vez só");

  print("[paralelo x20] updateOne(..., { $setOnInsert }, { upsert: true })");
  const results = await Promise.all([...Array(20)].map(() => tryUpsert("bia@example.com")));
  const created = results.filter((result) => result === 1).length;
  const untouched = results.filter((result) => result === 0).length;
  print(`    ${created} criou o documento, ${untouched} encontraram o documento pronto`);
  check(created === 1 && untouched === 19, "20 sem erro, um documento criado");
  check(await db.signups.countDocuments({ email: "bia@example.com" }) === 1, "o e-mail existe uma vez só");
};
main(); // o mongosh espera a promise da última linha do arquivo
