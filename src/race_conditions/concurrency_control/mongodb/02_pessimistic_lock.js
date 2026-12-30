// Controle de concorrência · MongoDB · 02: lock pessimista
//
// O MongoDB não tem SELECT ... FOR UPDATE. O equivalente é abrir uma
// transação e fazer de uma ESCRITA no documento a primeira operação: quem
// escreve primeiro fica dono do documento até o commit. A diferença para o
// SQL é o que acontece com quem chega depois: outra transação não entra em
// fila, recebe WriteConflict (112) na hora e repete a transação inteira;
// uma escrita fora de transação, essa sim, espera.
//
// Rodar: tools/run src/race_conditions/concurrency_control/mongodb/02_pessimistic_lock.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.seats.drop();
db.seats.insertOne({ _id: 42, status: "free", bookedBy: null, version: 1 });

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const seatsA = sessionA.getDatabase(db.getName()).seats;
const seatsB = sessionB.getDatabase(db.getName()).seats;
const lock = (seats, owner) =>
  seats.findOneAndUpdate({ _id: 42 }, { $set: { lockedBy: owner } }, { returnDocument: "after" });

print("[A] abre a transação e escreve no documento: é essa escrita que trava");
sessionA.startTransaction();
check(lock(seatsA, "A").status === "free", "A leu status free com o documento travado");

print("[B] abre a transação e tenta travar o mesmo documento");
sessionB.startTransaction();
try {
  lock(seatsB, "B");
  check(false, "B deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "B recebe WriteConflict (112) na hora, sem entrar em fila");
  check(error.hasErrorLabel("TransientTransactionError"), "o erro vem marcado como transitório: repetir a transação");
  sessionB.abortTransaction();
}

print("[C] escrita fora de transação no mesmo documento, com limite de 300 ms");
try {
  db.runCommand({
    update: "seats",
    updates: [{ q: { _id: 42 }, u: { $set: { bookedBy: "caio" } } }],
    maxTimeMS: 300,
  });
  check(false, "C deveria ter ficado esperando");
} catch (error) {
  check(error.code === 50, "C ficou esperando a transação de A e estourou o limite (MaxTimeMSExpired, 50)");
}

print("[A] decide com o documento travado e confirma");
seatsA.updateOne({ _id: 42 }, { $set: { status: "booked", bookedBy: "ana" }, $unset: { lockedBy: "" } });
sessionA.commitTransaction();

print("[B] repete a transação do início");
sessionB.startTransaction();
check(lock(seatsB, "B").status === "booked", "agora B lê booked: assento ocupado, responde 409");
sessionB.abortTransaction();
check(db.seats.findOne({ _id: 42 }).bookedBy === "ana", "o assento ficou com ana");

// Os mesmos 20 clientes do exemplo 01. withTransaction repete a função
// sozinho quando o erro é transitório (o WriteConflict acima).
const bookLocked = async (customer) => {
  const session = db.getMongo().startSession();
  const seats = session.getDatabase(db.getName()).seats;
  let answer;
  let attempts = 0;
  try {
    await session.withTransaction(async () => {
      attempts += 1;
      const seat = await seats.findOneAndUpdate(
        { _id: 42 }, { $set: { lockedBy: customer } }, { returnDocument: "after" });
      if (seat.status !== "free") { answer = "taken"; return; }
      await new Promise((resolve) => setTimeout(resolve, 50)); // a aplicação trabalhando com o documento travado
      await seats.updateOne({ _id: 42 }, { $set: { status: "booked", bookedBy: customer }, $unset: { lockedBy: "" } });
      answer = "booked";
    });
  } finally {
    await session.endSession();
  }
  return { answer, attempts };
};

const main = async () => {
  await db.seats.updateOne({ _id: 42 }, { $set: { status: "free", bookedBy: null } });
  print("[paralelo x20] bookLocked");
  const results = await Promise.all([...Array(20)].map((_, i) => bookLocked("cliente " + (i + 1))));
  const booked = results.filter((result) => result.answer === "booked").length;
  const attempts = results.reduce((sum, result) => sum + result.attempts, 0);
  print(`    respostas: ${booked} x booked, ${20 - booked} x taken; ${attempts} tentativas para 20 clientes`);
  check(booked === 1, "um assento, um 'reservado'");
  check(attempts > 20, "quem perdeu a disputa repetiu a transação");
};
main(); // o mongosh espera a promise da última linha do arquivo
