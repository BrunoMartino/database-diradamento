// Upsert atômico · MongoDB · 03: upsert só é seguro com índice único
//
// O upsert é "procure pelo filtro; se não achar, insira". Se o campo do
// filtro não tem índice único, dois upserts simultâneos não acham nada e
// os dois inserem: nasce um documento duplicado, sem erro nenhum. O
// índice único é o que transforma o upsert em prevenção de duplicidade.
// Com ele, $setOnInsert sozinho faz o papel do ON CONFLICT DO NOTHING:
// cria se não existe, não toca se existe.
//
// Rodar: tools/run src/race_conditions/atomic_upsert/mongodb/03_upsert_needs_unique_index.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const subscribe = (email, name) =>
  db.subscribers.updateOne({ email }, { $setOnInsert: { name } }, { upsert: true });

const run = async (email) => {
  let duplicateKeyErrors = 0;
  const attempt = async (name) => {
    try {
      return await subscribe(email, name);
    } catch (error) {
      if (error.code !== 11000) throw error;
      duplicateKeyErrors += 1;
      return { upsertedCount: 0 };
    }
  };
  const results = await Promise.all([...Array(20)].map((_, i) => attempt("inscrição " + (i + 1))));
  const upserted = results.reduce((sum, result) => sum + result.upsertedCount, 0);
  const stored = await db.subscribers.countDocuments({ email });
  return { upserted, stored, duplicateKeyErrors };
};

const main = async () => {
  await db.subscribers.drop();
  print("[paralelo x20] upsert pelo e-mail, SEM índice único em email (até 10 rodadas)");
  let withoutIndex;
  for (let round = 1; round <= 10; round += 1) {
    withoutIndex = await run(`ana${round}@example.com`);
    if (withoutIndex.stored > 1) break;
  }
  print(`    ${withoutIndex.upserted} upserts criaram documento; ${withoutIndex.stored} documentos com o mesmo e-mail`);
  check(withoutIndex.stored > 1, "sem índice único, o upsert duplicou a inscrição, sem erro");

  await db.subscribers.drop();
  await db.subscribers.createIndex({ email: 1 }, { unique: true });
  print("[paralelo x20] o mesmo upsert, COM índice único em email (10 rodadas)");
  let created = 0;
  let stored = 0;
  let duplicateKeyErrors = 0;
  for (let round = 1; round <= 10; round += 1) {
    const result = await run(`bia${round}@example.com`);
    created += result.upserted;
    stored += result.stored;
    duplicateKeyErrors += result.duplicateKeyErrors;
  }
  print(`    10 e-mails, 200 upserts: ${created} criaram documento, ${stored} documentos gravados, ${duplicateKeyErrors} erros 11000`);
  check(stored === 10 && created === 10, "um documento por e-mail");
  check(duplicateKeyErrors === 0, "nenhum erro de chave duplicada chegou à aplicação");

  print("[A] a mesma inscrição de novo, com outro nome");
  const again = await subscribe("bia1@example.com", "outro nome");
  check(again.upsertedCount === 0 && again.modifiedCount === 0, "não cria nem altera: $setOnInsert só vale na criação");
  check((await db.subscribers.findOne({ email: "bia1@example.com" })).name !== "outro nome", "o documento original não foi tocado");
};
main(); // o mongosh espera a promise da última linha do arquivo
