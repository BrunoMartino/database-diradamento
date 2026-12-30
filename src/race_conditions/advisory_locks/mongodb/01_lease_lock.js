// Advisory locks · MongoDB · 01: documento de lock com lease
//
// "Gerar o relatório do dia uma vez só." O MongoDB não tem advisory lock;
// o equivalente é um documento numa coleção de locks, com dono e prazo de
// validade (lease). Adquirir é um findOneAndUpdate com upsert:
//   lock não existe         o upsert insere: adquirido
//   lock existe, vencido    o filtro casa e troca o dono: adquirido
//   lock existe, válido     o filtro não casa, o upsert tenta inserir o
//                           mesmo _id e falha com 11000: ocupado
// Soltar é apagar o documento, conferindo o dono no filtro.
//
// Rodar: tools/run src/race_conditions/advisory_locks/mongodb/01_lease_lock.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// true = adquiriu; false = está com outro dono e ainda vale.
const acquire = async (name, owner, leaseMs) => {
  try {
    await db.locks.findOneAndUpdate(
      { _id: name, expiresAt: { $lt: new Date() } },
      { $set: { owner, expiresAt: new Date(Date.now() + leaseMs) } },
      { upsert: true, returnDocument: "after" });
    return true;
  } catch (error) {
    if (error.code === 11000) return false; // chave duplicada no _id = lock ocupado
    throw error;
  }
};
const release = async (name, owner) => (await db.locks.deleteOne({ _id: name, owner })).deletedCount === 1;

const generateReport = async (day, worker, useLock) => {
  const name = "report:" + day;
  if (useLock) while (!(await acquire(name, worker, 30000))) await sleep(20); // espera e tenta de novo
  try {
    if (await db.dailyReports.findOne({ day })) return "already_done";
    await sleep(100); // o trabalho caro de gerar o relatório
    await db.dailyReports.insertOne({ day, generatedBy: worker });
    return "generated";
  } finally {
    if (useLock) await release(name, worker);
  }
};

// Singleton: quem não consegue o lock desiste em vez de esperar.
const runBillingSync = async (worker) => {
  if (!(await acquire("singleton:billing-sync", worker, 30000))) return "busy";
  try {
    await sleep(200); // o trabalho do processo
    return "ran";
  } finally {
    await release("singleton:billing-sync", worker);
  }
};

const main = async () => {
  await db.locks.drop();
  await db.dailyReports.drop();

  print("[A] adquire o lock do relatório");
  check(await acquire("report:2027-01-10", "A", 30000), "lock não existia: A adquiriu");
  print("[B] tenta o mesmo lock");
  check((await acquire("report:2027-01-10", "B", 30000)) === false, "lock válido com A: B recebe 'ocupado' (erro 11000 tratado)");
  check((await acquire("report:2027-01-10", "A", 30000)) === false, "não é reentrante: o próprio A, pedindo de novo, também recebe 'ocupado'");
  print("[B] tenta soltar o lock de A");
  check((await release("report:2027-01-10", "B")) === false, "não solta: só o dono apaga");
  print("[A] gera o relatório e solta");
  await db.dailyReports.insertOne({ day: "2027-01-10", generatedBy: "A" });
  check(await release("report:2027-01-10", "A"), "A soltou");
  print("[B] adquire, confere e não gera de novo");
  check(await acquire("report:2027-01-10", "B", 30000), "agora B adquire");
  check((await db.dailyReports.countDocuments({ day: "2027-01-10" })) === 1, "o relatório já existe");
  await release("report:2027-01-10", "B");

  print("[paralelo x20] gerar o relatório do dia 12, sem lock");
  let answers = await Promise.all([...Array(20)].map((_, i) => generateReport("2027-01-12", "worker " + (i + 1), false)));
  let generated = answers.filter((answer) => answer === "generated").length;
  print(`    respostas: ${generated} x generated, ${20 - generated} x already_done`);
  check(generated > 1, "sem lock: o relatório é gerado várias vezes");

  print("[paralelo x20] gerar o relatório do dia 13, com lock");
  answers = await Promise.all([...Array(20)].map((_, i) => generateReport("2027-01-13", "worker " + (i + 1), true)));
  generated = answers.filter((answer) => answer === "generated").length;
  print(`    respostas: ${generated} x generated, ${20 - generated} x already_done`);
  check(generated === 1, "com lock: uma vez");
  check((await db.dailyReports.countDocuments({ day: "2027-01-13" })) === 1, "um relatório gravado");

  print("[paralelo x20] processo singleton");
  answers = await Promise.all([...Array(20)].map((_, i) => runBillingSync("worker " + (i + 1))));
  const ran = answers.filter((answer) => answer === "ran").length;
  print(`    respostas: ${ran} x ran, ${20 - ran} x busy`);
  check(ran === 1, "20 disparos simultâneos: uma instância roda");
  check((await db.locks.countDocuments({})) === 0, "nenhum lock esquecido");
};
main(); // o mongosh espera a promise da última linha do arquivo
