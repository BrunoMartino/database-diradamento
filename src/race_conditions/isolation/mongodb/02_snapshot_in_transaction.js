// Isolamento · MongoDB · 02: non-repeatable read e phantom read
//
// Fora de transação, cada operação do MongoDB enxerga o que está commitado
// quando ela roda: duas leituras seguidas podem devolver valores
// diferentes (non-repeatable read) e conjuntos diferentes (phantom read),
// como no READ COMMITTED do SQL. Dentro de uma transação as leituras vêm
// de um snapshot tirado na primeira operação: o valor e o conjunto ficam
// estáveis até o fim, como no REPEATABLE READ do PostgreSQL.
//
// Rodar: tools/run src/race_conditions/isolation/mongodb/02_snapshot_in_transaction.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.wallets.drop();
db.wallets.insertMany([{ _id: 1, owner: "ana", balance: 100 }, { _id: 2, owner: "bia", balance: 100 }]);
const rich = { balance: { $gte: 100 } };

print("[R] fora de transação: lê o saldo de ana e conta as carteiras com 100 ou mais");
check(db.wallets.findOne({ _id: 1 }).balance === 100, "saldo 100");
check(db.wallets.countDocuments(rich) === 2, "2 carteiras");

print("[W] outra conexão altera o saldo e insere uma carteira");
db.wallets.updateOne({ _id: 1 }, { $set: { balance: 150 } });
db.wallets.insertOne({ _id: 3, owner: "caio", balance: 500 });

print("[R] repete as mesmas leituras");
check(db.wallets.findOne({ _id: 1 }).balance === 150, "saldo 150: non-repeatable read");
check(db.wallets.countDocuments(rich) === 3, "3 carteiras: phantom read");

const session = db.getMongo().startSession();
const wallets = session.getDatabase(db.getName()).wallets;

print("[R] dentro de uma transação: lê o saldo de ana");
session.startTransaction();
check(wallets.findOne({ _id: 1 }).balance === 150, "saldo 150");

print("[W] outra conexão altera o saldo");
db.wallets.updateOne({ _id: 1 }, { $set: { balance: 999 } });

print("[R] repete a leitura dentro da transação");
check(wallets.findOne({ _id: 1 }).balance === 150, "saldo continua 150: leitura repetível");
session.commitTransaction();
check(db.wallets.findOne({ _id: 1 }).balance === 999, "fora da transação, o saldo é 999");

print("[R] dentro de outra transação: conta as carteiras com 100 ou mais");
session.startTransaction();
check(wallets.countDocuments(rich) === 3, "3 carteiras");

print("[W] outra conexão insere mais uma carteira");
db.wallets.insertOne({ _id: 4, owner: "dani", balance: 900 });

print("[R] repete a contagem e depois grava na mesma faixa");
check(wallets.countDocuments(rich) === 3, "continuam 3 carteiras: sem fantasma");
check(wallets.updateMany(rich, { $set: { audited: true } }).modifiedCount === 3,
  "a escrita na faixa também trabalha sobre o snapshot: altera 3 documentos, não 4");
session.commitTransaction();
check(db.wallets.countDocuments(rich) === 4, "fora da transação são 4 carteiras");
check(db.wallets.findOne({ _id: 4 }).audited === undefined, "a carteira inserida durante a transação ficou intocada");
