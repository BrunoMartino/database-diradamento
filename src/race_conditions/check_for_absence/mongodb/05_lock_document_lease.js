// Verificar ausência antes de criar · MongoDB · 05: documento de lock com lease
//
// Sem unicidade natural (aqui: no máximo 3 reservas por sala e dia), o
// "mutex" é um documento numa coleção de locks, adquirido atomicamente e
// com prazo de validade (lease), para não travar para sempre se o dono
// morrer. O findOneAndUpdate com upsert tem três desfechos, e é o terceiro
// que a aplicação precisa tratar:
//   lock não existe         o upsert insere: adquirido
//   lock existe, vencido    o filtro casa e o update troca o dono: adquirido
//   lock existe, válido     o filtro não casa, o upsert tenta inserir o
//                           mesmo _id e falha com 11000: lock ocupado
//
// Rodar: tools/run src/race_conditions/check_for_absence/mongodb/05_lock_document_lease.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Devolve true se adquiriu, false se o lock está com outro dono e ainda vale.
const acquire = async (name, owner, leaseMs) => {
  try {
    await db.locks.findOneAndUpdate(
      { _id: name, expiresAt: { $lt: new Date() } },
      { $set: { owner, expiresAt: new Date(Date.now() + leaseMs) } },
      { upsert: true, returnDocument: "after" });
    return true;
  } catch (error) {
    if (error.code === 11000) return false; // ocupado: não é falha, é a resposta
    throw error;
  }
};
// Só o dono solta: o filtro confere o owner.
const release = async (name, owner) => (await db.locks.deleteOne({ _id: name, owner })).deletedCount === 1;

const main = async () => {
  await db.locks.drop();
  await db.bookings.drop();
  const name = "booking:room:1:2027-01-10";

  print("[A] lock não existe");
  check(await acquire(name, "A", 30000), "o upsert insere o documento: A adquiriu");

  print("[B] lock existe e ainda vale: o trecho da síntese, sem tratamento");
  try {
    await db.locks.findOneAndUpdate(
      { _id: name, expiresAt: { $lt: new Date() } },
      { $set: { owner: "B", expiresAt: new Date(Date.now() + 30000) } },
      { upsert: true, returnDocument: "after" });
    check(false, "B deveria ter recebido chave duplicada");
  } catch (error) {
    check(error.code === 11000, "não devolve null: lança o erro 11000 (chave duplicada no _id)");
  }
  check((await acquire(name, "B", 30000)) === false, "tratado, o 11000 vira 'lock ocupado'");
  check((await db.locks.findOne({ _id: name })).owner === "A", "o lock continua com A");

  print("[B] tenta soltar o lock de A");
  check((await release(name, "B")) === false, "não solta: o filtro exige o dono");
  print("[A] solta");
  check(await release(name, "A"), "A soltou o próprio lock");

  print("[A] adquire com lease de 300 ms e trava (ou morre) por 500 ms");
  check(await acquire(name, "A", 300), "A adquiriu");
  await sleep(500);
  print("[B] lock existe, mas venceu");
  check(await acquire(name, "B", 30000), "o filtro casa e o update troca o dono: B adquiriu");
  print("[A] volta e tenta soltar");
  check((await release(name, "A")) === false, "0 documentos apagados: A descobre que perdeu o lock durante o trabalho");
  await release(name, "B");

  // 20 requisições, sala com 3 vagas. Quem não consegue o lock espera 20 ms e tenta de novo.
  const bookWithCapacity = async (guest) => {
    const key = { roomId: 1, day: "2027-01-10" };
    while (!(await acquire(name, guest, 5000))) await sleep(20);
    try {
      if ((await db.bookings.countDocuments(key)) >= 3) return "full";
      await sleep(50); // a aplicação trabalhando com o lock
      await db.bookings.insertOne({ ...key, guest });
      return "booked";
    } finally {
      await release(name, guest);
    }
  };

  print("[paralelo x20] 20 tentam adquirir o lock ao mesmo tempo");
  const acquired = await Promise.all([...Array(20)].map((_, i) => acquire(name, "worker " + (i + 1), 5000)));
  check(acquired.filter(Boolean).length === 1, "um adquire, 19 recebem 'ocupado'");
  await db.locks.deleteMany({});

  print("[paralelo x20] bookWithCapacity");
  const answers = await Promise.all([...Array(20)].map((_, i) => bookWithCapacity("guest " + (i + 1))));
  const booked = answers.filter((answer) => answer === "booked").length;
  print(`    respostas: ${booked} x booked, ${20 - booked} x full`);
  check(booked === 3, "3 vagas, 3 reservas");
  check((await db.locks.countDocuments({})) === 0, "nenhum lock esquecido");
};
main(); // o mongosh espera a promise da última linha do arquivo
