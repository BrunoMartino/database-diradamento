// Controle de concorrência · MongoDB · 03: lock otimista
//
// Ninguém trava nada. As duas leem a versão 7 e trabalham em paralelo; a
// escrita só passa se a versão ainda for a que foi lida. Conferir e gravar
// acontecem na mesma operação (a versão vai no filtro), então não sobra
// janela entre os dois.
//
// Rodar: tools/run src/race_conditions/concurrency_control/mongodb/03_optimistic_lock.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.seats.drop();
db.seats.insertOne({ _id: 42, status: "free", bookedBy: null, version: 7 });

const book = (customer, version) =>
  db.seats.updateOne(
    { _id: 42, version },
    { $set: { status: "booked", bookedBy: customer }, $inc: { version: 1 } });

print("[A] lê o assento e guarda a versão");
const seenByA = db.seats.findOne({ _id: 42 });
print("[B] lê a mesma versão; ninguém espera ninguém");
const seenByB = db.seats.findOne({ _id: 42 });
check(seenByA.version === 7 && seenByB.version === 7, "as duas leram a versão 7");

print("[A] grava: a versão ainda é 7");
check(book("ana", seenByA.version).modifiedCount === 1, "a reserva de A entra e a versão vira 8");

print("[B] tenta com a versão 7");
check(book("bia", seenByB.version).modifiedCount === 0, "0 documentos modificados = alguém mudou antes");

print("[B] conflito: relê e decide de novo");
const again = db.seats.findOne({ _id: 42 });
check(again.version === 8 && again.bookedBy === "ana", "B vê a versão 8 e o assento de ana: responde 409");

// 20 clientes que leram a versão 7 tentando gravar ao mesmo tempo.
const main = async () => {
  await db.seats.updateOne({ _id: 42 }, { $set: { status: "free", bookedBy: null, version: 7 } });
  print("[paralelo x20] updateOne com a versão no filtro");
  const results = await Promise.all(
    [...Array(20)].map((_, i) =>
      db.seats.updateOne(
        { _id: 42, version: 7 },
        { $set: { status: "booked", bookedBy: "cliente " + (i + 1) }, $inc: { version: 1 } })));
  const modified = results.reduce((sum, result) => sum + result.modifiedCount, 0);
  print(`    documentos modificados, somando os 20: ${modified}`);
  check(modified === 1, "nenhum erro, e só uma escrita entra");
};
main(); // o mongosh espera a promise da última linha do arquivo
