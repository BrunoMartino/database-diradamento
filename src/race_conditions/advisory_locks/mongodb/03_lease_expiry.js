// Advisory locks · MongoDB · 03: a armadilha do lease
//
// No SQL, o lock some quando a conexão cai. Um documento de lock não: se
// o dono morre, o documento fica. Por isso o prazo (lease). E o prazo
// cria a armadilha inversa à do lock de sessão: se o trabalho demora mais
// que o lease, outro processo assume o lock com o primeiro ainda
// trabalhando, e os dois fazem o trabalho. As defesas: renovar o lease
// enquanto trabalha, conferir na hora de soltar se o lock ainda era seu, e
// proteger o resultado com índice único.
//
// Rodar: tools/run src/race_conditions/advisory_locks/mongodb/03_lease_expiry.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const acquire = async (name, owner, leaseMs) => {
  try {
    await db.locks.findOneAndUpdate(
      { _id: name, expiresAt: { $lt: new Date() } },
      { $set: { owner, expiresAt: new Date(Date.now() + leaseMs) } },
      { upsert: true, returnDocument: "after" });
    return true;
  } catch (error) {
    if (error.code === 11000) return false;
    throw error;
  }
};
// Renovar só funciona para quem ainda é o dono: 0 documentos = perdeu o lock.
const renew = async (name, owner, leaseMs) =>
  (await db.locks.updateOne({ _id: name, owner }, { $set: { expiresAt: new Date(Date.now() + leaseMs) } })).modifiedCount === 1;
const release = async (name, owner) => (await db.locks.deleteOne({ _id: name, owner })).deletedCount === 1;

const main = async () => {
  await db.locks.drop();
  await db.dailyReports.drop();
  const name = "report:2027-01-10";

  print("O dono morre: o documento fica, e só o prazo libera");
  check(await acquire(name, "A", 400), "A adquire com lease de 400 ms e morre sem soltar");
  check((await acquire(name, "B", 400)) === false, "dentro do prazo, B recebe 'ocupado'");
  await sleep(500);
  check(await acquire(name, "B", 30000), "vencido o prazo, B assume");
  await release(name, "B");

  print("O trabalho demora mais que o lease, sem renovação");
  check(await acquire(name, "A", 300), "A adquire com lease de 300 ms e começa um trabalho de 600 ms");
  await sleep(400);
  check(await acquire(name, "B", 30000), "aos 400 ms o lease venceu: B assume, com A ainda trabalhando");
  await db.dailyReports.insertOne({ day: "2027-01-10", generatedBy: "B" });
  await sleep(200);
  await db.dailyReports.insertOne({ day: "2027-01-10", generatedBy: "A" });
  check((await db.dailyReports.countDocuments({ day: "2027-01-10" })) === 2, "os dois geraram o relatório: o lock não protegeu");
  check((await release(name, "A")) === false, "A só descobre na hora de soltar: 0 documentos apagados");
  await release(name, "B");

  print("Com renovação: A estende o lease a cada 100 ms enquanto trabalha");
  check(await acquire(name, "A", 300), "A adquire com lease de 300 ms");
  for (let elapsed = 0; elapsed < 600; elapsed += 100) {
    await sleep(100);
    if (!(await renew(name, "A", 300))) throw new Error("A perdeu o lock no meio do trabalho");
  }
  check((await acquire(name, "B", 30000)) === false, "600 ms depois o lock continua com A: B recebe 'ocupado'");
  check(await release(name, "A"), "A termina e solta o próprio lock");

  print("Rede de segurança: índice único no resultado");
  await db.dailyReports.drop();
  await db.dailyReports.createIndex({ day: 1 }, { unique: true });
  await db.dailyReports.insertOne({ day: "2027-01-10", generatedBy: "B" });
  try {
    await db.dailyReports.insertOne({ day: "2027-01-10", generatedBy: "A" });
    check(false, "o segundo relatório deveria ser recusado");
  } catch (error) {
    check(error.code === 11000, "mesmo se o lock falhar, o segundo relatório do dia é recusado (11000)");
  }

  print("Relógio do servidor: $$NOW no lugar do relógio do cliente");
  try {
    await db.locks.findOneAndUpdate(
      { _id: name, $expr: { $lt: ["$expiresAt", "$$NOW"] } },
      [{ $set: { owner: "A", expiresAt: { $add: ["$$NOW", 300] } } }],
      { upsert: true });
    check(false, "$expr com upsert deveria ser recusado");
  } catch (error) {
    check(/\$expr is not allowed in the query predicate for an upsert/.test(error.message),
      "o filtro da síntese não aceita $$NOW: $expr não é permitido em upsert");
  }
  // A saída: o filtro casa sempre pelo _id, e é o pipeline que decide se troca o dono.
  const acquireServerClock = async (owner, leaseMs) => {
    const expired = { $lt: ["$expiresAt", "$$NOW"] }; // campo ausente (documento novo) conta como vencido
    try {
      const lock = await db.locks.findOneAndUpdate(
        { _id: name },
        [{ $set: {
          owner: { $cond: [expired, owner, "$owner"] },
          expiresAt: { $cond: [expired, { $add: ["$$NOW", leaseMs] }, "$expiresAt"] },
        } }],
        { upsert: true, returnDocument: "after" });
      return lock.owner === owner;
    } catch (error) {
      if (error.code === 11000) return false; // dois upserts criando o documento ao mesmo tempo
      throw error;
    }
  };
  await db.locks.deleteMany({});
  check(await acquireServerClock("A", 300), "A adquire");
  check((await acquireServerClock("B", 300)) === false, "B recebe 'ocupado': o documento volta com o dono A");
  await sleep(400);
  check(await acquireServerClock("B", 300), "vencido o prazo pelo relógio do servidor, B assume");
  await db.locks.deleteMany({});
  const acquired = await Promise.all([...Array(20)].map((_, i) => acquireServerClock("worker " + (i + 1), 30000)));
  check(acquired.filter(Boolean).length === 1, "[paralelo x20] um adquire, 19 recebem 'ocupado'");
};
main(); // o mongosh espera a promise da última linha do arquivo
