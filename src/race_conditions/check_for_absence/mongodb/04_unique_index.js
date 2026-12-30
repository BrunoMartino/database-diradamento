// Verificar ausência antes de criar · MongoDB · 04: índice único
//
// O equivalente direto da constraint UNIQUE, e a solução mais forte para
// "verificar ausência e criar" também no MongoDB. Sem verificação prévia:
// insere e trata o erro de chave duplicada, código 11000 (E11000).
//
// Rodar: tools/run src/race_conditions/check_for_absence/mongodb/04_unique_index.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.bookings.drop();
db.bookings.createIndex({ roomId: 1, day: 1 }, { unique: true });

const book = async (day, guest) => {
  try {
    await db.bookings.insertOne({ roomId: 1, day, guest });
    return "booked";
  } catch (error) {
    if (error.code === 11000) return "taken"; // duplicate key: "já reservado", 409
    throw error;
  }
};

print("[A] insere");
db.bookings.insertOne({ roomId: 1, day: "2027-01-10", guest: "ana" });
print("[B] insere a mesma chave");
try {
  db.bookings.insertOne({ roomId: 1, day: "2027-01-10", guest: "bia" });
  check(false, "B deveria ter recebido chave duplicada");
} catch (error) {
  check(error.code === 11000, "B recebe o erro 11000 (E11000 duplicate key)");
  print("    " + error.message.slice(0, 110));
}

const main = async () => {
  print("[paralelo x20] insertOne, sem verificar antes");
  const answers = await Promise.all([...Array(20)].map((_, i) => book("2027-01-12", "guest " + (i + 1))));
  const booked = answers.filter((answer) => answer === "booked").length;
  print(`    respostas: ${booked} x booked, ${20 - booked} x taken (11000)`);
  check(booked === 1, "uma entra, 19 recebem chave duplicada");
  check((await db.bookings.countDocuments({ roomId: 1, day: "2027-01-12" })) === 1, "uma reserva gravada");
};
main(); // o mongosh espera a promise da última linha do arquivo
