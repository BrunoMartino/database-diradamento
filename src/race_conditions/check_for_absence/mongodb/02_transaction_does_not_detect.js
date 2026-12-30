// Verificar ausência antes de criar · MongoDB · 02: a transação não detecta
//
// No decremento de estoque, a transação do MongoDB salva o código ingênuo:
// as duas escrevem no mesmo documento e uma recebe WriteConflict
// (../../last_item_problem/mongodb/02). Aqui não: cada transação insere um
// documento novo, ninguém escreve no que o outro escreveu, e as duas
// confirmam. Para a transação detectar a disputa, as duas precisam
// escrever num documento comum, como o da sala.
//
// Rodar: tools/run src/race_conditions/check_for_absence/mongodb/02_transaction_does_not_detect.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.bookings.drop();
db.rooms.drop();
db.createCollection("bookings");
db.rooms.insertOne({ _id: 1, name: "sala 1", bookingsVersion: 0 });
const key = { roomId: 1, day: "2027-01-10" };

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const dbA = sessionA.getDatabase(db.getName());
const dbB = sessionB.getDatabase(db.getName());

print("[A] [B] cada uma abre a transação e verifica");
sessionA.startTransaction();
sessionB.startTransaction();
check(dbA.bookings.findOne(key) === null && dbB.bookings.findOne(key) === null, "as duas receberam null");
print("[A] insere e confirma");
dbA.bookings.insertOne({ ...key, guest: "ana" });
sessionA.commitTransaction();
print("[B] insere e confirma");
dbB.bookings.insertOne({ ...key, guest: "bia" });
sessionB.commitTransaction();
check(db.bookings.countDocuments(key) === 2, "nenhum WriteConflict: duas reservas, dentro de transações");

print("Com um documento comum: antes de verificar, a transação escreve no documento da sala");
db.bookings.deleteMany({});
const touchRoom = (database) => database.rooms.updateOne({ _id: 1 }, { $inc: { bookingsVersion: 1 } });
sessionA.startTransaction();
touchRoom(dbA);
check(dbA.bookings.findOne(key) === null, "A escreveu na sala e verificou: livre");
sessionB.startTransaction();
try {
  touchRoom(dbB);
  check(false, "B deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112 && error.hasErrorLabel("TransientTransactionError"),
    "B recebe WriteConflict (112) ao escrever na sala: repete a transação");
  sessionB.abortTransaction();
}
dbA.bookings.insertOne({ ...key, guest: "ana" });
sessionA.commitTransaction();
sessionB.startTransaction();
touchRoom(dbB);
check(dbB.bookings.findOne(key) !== null, "na nova tentativa B vê a reserva de ana: 'já reservado'");
sessionB.abortTransaction();

// 20 requisições com withTransaction, com e sem a escrita no documento comum.
const book = async (guest, touch) => {
  const session = db.getMongo().startSession();
  const database = session.getDatabase(db.getName());
  let answer;
  try {
    await session.withTransaction(async () => {
      if (touch) await database.rooms.updateOne({ _id: 1 }, { $inc: { bookingsVersion: 1 } });
      if (await database.bookings.findOne(key)) { answer = "taken"; return; }
      await new Promise((resolve) => setTimeout(resolve, 50));
      await database.bookings.insertOne({ ...key, guest });
      answer = "booked";
    });
  } finally {
    await session.endSession();
  }
  return answer;
};

const main = async () => {
  await db.bookings.deleteMany({});
  print("[paralelo x20] verificar e inserir numa transação");
  let answers = await Promise.all([...Array(20)].map((_, i) => book("guest " + (i + 1), false)));
  let booked = answers.filter((answer) => answer === "booked").length;
  print(`    respostas: ${booked} x booked, ${20 - booked} x taken`);
  check(booked > 1, "a transação sozinha deixou várias reservas entrarem");

  await db.bookings.deleteMany({});
  print("[paralelo x20] a mesma transação escrevendo antes no documento da sala");
  answers = await Promise.all([...Array(20)].map((_, i) => book("guest " + (i + 1), true)));
  booked = answers.filter((answer) => answer === "booked").length;
  print(`    respostas: ${booked} x booked, ${20 - booked} x taken`);
  check(booked === 1, "uma reserva");
};
main(); // o mongosh espera a promise da última linha do arquivo
