// Isolamento · MongoDB · 05: read concern
//
// No lugar dos níveis de isolamento, o MongoDB tem o read concern, que se
// escolhe por operação ou por transação, sem mudar o padrão do servidor:
//   local     o padrão; devolve o dado mais recente deste nó, sem garantia
//             de que a maioria do replica set já o tem
//   majority  só devolve o que a maioria dos nós confirmou
//   snapshot  dentro de transação: todas as leituras vêm do mesmo snapshot;
//             fora de transação: uma leitura num instante escolhido
//             (atClusterTime), inclusive no passado recente
// O laboratório tem um nó só, então local e majority devolvem a mesma
// coisa: a diferença entre eles só aparece com réplicas e não é medida
// aqui. O que dá para medir num nó: o padrão, a escolha por operação e a
// leitura num ponto do passado.
//
// Rodar: tools/run src/race_conditions/isolation/mongodb/05_read_concern.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.wallets.drop();
db.wallets.insertOne({ _id: 1, owner: "ana", balance: 100 }, { writeConcern: { w: "majority" } });

print("[padrão] read e write concern do servidor");
const defaults = db.adminCommand({ getDefaultRWConcern: 1 });
print(`    defaultReadConcern: ${defaults.defaultReadConcern.level}, defaultWriteConcern: w=${defaults.defaultWriteConcern.w}`);
check(defaults.defaultReadConcern.level === "local", "o read concern padrão é local");

print("[por operação] a mesma leitura com cada read concern");
const read = (readConcern) =>
  db.runCommand({ find: "wallets", filter: { _id: 1 }, readConcern }).cursor;
check(read({ level: "local" }).firstBatch[0].balance === 100, "local: 100");
check(read({ level: "majority" }).firstBatch[0].balance === 100, "majority: 100");
const snapshot = read({ level: "snapshot" });
check(snapshot.firstBatch[0].balance === 100, "snapshot: 100");
check(snapshot.atClusterTime !== undefined, "a leitura snapshot devolve o instante em que foi feita (atClusterTime)");

print("[escrita] o saldo muda para 50");
db.wallets.updateOne({ _id: 1 }, { $set: { balance: 50 } }, { writeConcern: { w: "majority" } });
check(read({ level: "local" }).firstBatch[0].balance === 50, "uma leitura comum vê 50");

print("[snapshot no passado] a mesma leitura, pedindo o instante anterior à escrita");
const past = read({ level: "snapshot", atClusterTime: snapshot.atClusterTime });
check(past.firstBatch[0].balance === 100, "com atClusterTime a leitura devolve 100, o valor daquele instante");

print("[por transação] read concern snapshot declarado na transação");
const session = db.getMongo().startSession();
const wallets = session.getDatabase(db.getName()).wallets;
session.startTransaction({ readConcern: { level: "snapshot" }, writeConcern: { w: "majority" } });
check(wallets.findOne({ _id: 1 }).balance === 50, "a transação lê 50");
db.wallets.updateOne({ _id: 1 }, { $set: { balance: 10 } });
check(wallets.findOne({ _id: 1 }).balance === 50, "e continua lendo 50 depois de uma escrita de fora");
session.commitTransaction();
check(db.adminCommand({ getDefaultRWConcern: 1 }).defaultReadConcern.level === "local", "o padrão do servidor não mudou");
