// Controle de concorrência · MongoDB · 01: sem controle nenhum
//
// Duas requisições leem o assento como livre, as duas decidem reservar e as
// duas gravam. O banco aceita as duas escritas: a segunda sobrescreve a
// primeira (lost update) e os dois clientes recebem "reservado".
//
// Rodar: tools/run src/race_conditions/concurrency_control/mongodb/01_no_control.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.seats.drop();
db.seats.insertOne({ _id: 42, status: "free", bookedBy: null, version: 1 });

print("[A] lê o assento");
const seenByA = db.seats.findOne({ _id: 42 });
print("[B] lê o mesmo estado, antes de A gravar");
const seenByB = db.seats.findOne({ _id: 42 });
check(seenByA.status === "free" && seenByB.status === "free", "as duas leram status free");

print("[A] a aplicação decidiu com o que leu: reserva");
const writeA = db.seats.updateOne({ _id: 42 }, { $set: { status: "booked", bookedBy: "ana" } });
print("[B] a aplicação decidiu com um valor que já não vale: reserva também");
const writeB = db.seats.updateOne({ _id: 42 }, { $set: { status: "booked", bookedBy: "bia" } });
check(writeA.modifiedCount === 1 && writeB.modifiedCount === 1, "o banco aceitou as duas escritas");
check(db.seats.findOne({ _id: 42 }).bookedBy === "bia", "ana recebeu 'reservado', mas o assento é de bia");

// A mesma corrida com 20 clientes de uma vez: cada um lê, "pensa" 50 ms e grava.
const bookNaive = async (customer) => {
  const seat = await db.seats.findOne({ _id: 42 });
  if (seat.status !== "free") return "taken";
  await new Promise((resolve) => setTimeout(resolve, 50)); // a aplicação trabalhando entre ler e gravar
  await db.seats.updateOne({ _id: 42 }, { $set: { status: "booked", bookedBy: customer } });
  return "booked";
};

const main = async () => {
  await db.seats.updateOne({ _id: 42 }, { $set: { status: "free", bookedBy: null } });
  print("[paralelo x20] bookNaive");
  const answers = await Promise.all([...Array(20)].map((_, i) => bookNaive("cliente " + (i + 1))));
  const booked = answers.filter((answer) => answer === "booked").length;
  print(`    respostas: ${booked} x booked, ${20 - booked} x taken`);
  check(booked > 1, "um assento, vários 'reservado'");
};
main(); // o mongosh espera a promise da última linha do arquivo
