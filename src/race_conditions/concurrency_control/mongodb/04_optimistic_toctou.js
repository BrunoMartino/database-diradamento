// Controle de concorrência · MongoDB · 04: otimista conferido na aplicação (TOCTOU)
//
// A variante "ler de novo antes de gravar e comparar" não fecha a corrida:
// entre a conferência e a escrita ainda existe uma janela (time of check
// to time of use). As duas conferem, as duas veem a versão 7, as duas gravam.
//
// Rodar: tools/run src/race_conditions/concurrency_control/mongodb/04_optimistic_toctou.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.seats.drop();
db.seats.insertOne({ _id: 42, status: "free", bookedBy: null, version: 7 });

const version = () => db.seats.findOne({ _id: 42 }).version;
// a versão NÃO vai no filtro: a conferência ficou na aplicação
const book = (customer) =>
  db.seats.updateOne({ _id: 42 }, { $set: { status: "booked", bookedBy: customer, version: 8 } });

print("[A] lê e trabalha");
const firstA = version();
print("[B] lê e trabalha");
const firstB = version();

print("[A] confere de novo antes de gravar");
check(version() === firstA, "continua 7: A pode seguir");
print("[B] confere de novo antes de gravar");
check(version() === firstB, "também 7: B pode seguir");

print("[A] grava");
check(book("ana").modifiedCount === 1, "a escrita de A entra");
print("[B] grava por cima: a conferência dele já estava vencida");
check(book("bia").modifiedCount === 1, "a escrita de B também entra");

check(db.seats.findOne({ _id: 42 }).bookedBy === "bia", "lost update, mesmo com a segunda leitura");
