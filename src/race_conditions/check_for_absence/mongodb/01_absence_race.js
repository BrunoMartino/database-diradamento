// Verificar ausência antes de criar · MongoDB · 01: a corrida
//
// "Já existe reserva para esta sala neste dia? Se não, insertOne." As duas
// requisições consultam, as duas recebem null e as duas inserem.
//
// Rodar: tools/run src/race_conditions/check_for_absence/mongodb/01_absence_race.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.bookings.drop();
const key = { roomId: 1, day: "2027-01-10" };

print("[A] verifica: ninguém reservou");
const seenByA = db.bookings.findOne(key);
print("[B] verifica: ninguém reservou");
const seenByB = db.bookings.findOne(key);
check(seenByA === null && seenByB === null, "as duas receberam null");

print("[A] insere");
db.bookings.insertOne({ ...key, guest: "ana" });
print("[B] insere");
db.bookings.insertOne({ ...key, guest: "bia" });
check(db.bookings.countDocuments(key) === 2, "duas reservas para a mesma sala no mesmo dia");

// 20 requisições de uma vez: cada uma verifica, "pensa" 50 ms e insere.
const bookNaive = async (guest) => {
  if (await db.bookings.findOne(key)) return "taken";
  await new Promise((resolve) => setTimeout(resolve, 50)); // a aplicação trabalhando entre verificar e criar
  await db.bookings.insertOne({ ...key, guest });
  return "booked";
};

const main = async () => {
  await db.bookings.deleteMany({});
  print("[paralelo x20] bookNaive");
  const answers = await Promise.all([...Array(20)].map((_, i) => bookNaive("guest " + (i + 1))));
  const booked = answers.filter((answer) => answer === "booked").length;
  print(`    respostas: ${booked} x booked, ${20 - booked} x taken`);
  check(booked > 1, "uma sala, um dia, várias reservas");
};
main(); // o mongosh espera a promise da última linha do arquivo
