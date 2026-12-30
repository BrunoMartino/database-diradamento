// Isolamento · MongoDB · 01: dirty read
//
// O MongoDB não tem os quatro níveis do SQL. O que uma leitura enxerga é
// definido pelo read concern (local, majority, snapshot), e uma transação
// multi-documento lê de um snapshot. Em nenhum deles a escrita de uma
// transação ainda aberta aparece para os outros: nem para uma leitura
// solta com o read concern mais fraco (local), nem para outra transação.
// Se a transação aborta, o valor que ela escreveu nunca existiu para
// ninguém além dela.
//
// Rodar: tools/run src/race_conditions/isolation/mongodb/01_no_dirty_read.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.wallets.drop();
db.wallets.insertMany([{ _id: 1, owner: "ana", balance: 100 }, { _id: 2, owner: "bia", balance: 100 }]);

const sessionW = db.getMongo().startSession();
const sessionR = db.getMongo().startSession();
const walletsW = sessionW.getDatabase(db.getName()).wallets;
const walletsR = sessionR.getDatabase(db.getName()).wallets;

print("[W] abre a transação, zera o saldo de ana e não commita");
sessionW.startTransaction();
walletsW.updateOne({ _id: 1 }, { $set: { balance: 0 } });
check(walletsW.findOne({ _id: 1 }).balance === 0, "W enxerga a própria escrita");

print("[R] leituras de fora da transação");
check(db.wallets.findOne({ _id: 1 }).balance === 100, "leitura solta (read concern padrão) lê 100");
check(db.wallets.find({ _id: 1 }).readConcern("local").next().balance === 100, "read concern local, o mais fraco: 100");
check(db.wallets.find({ _id: 1 }).readConcern("majority").next().balance === 100, "read concern majority: 100");

print("[R] leitura de dentro de outra transação");
sessionR.startTransaction();
check(walletsR.findOne({ _id: 1 }).balance === 100, "outra transação também lê 100");
sessionR.commitTransaction();

print("[W] desiste");
sessionW.abortTransaction();
check(db.wallets.findOne({ _id: 1 }).balance === 100, "o saldo 0 nunca existiu fora da transação de W");
