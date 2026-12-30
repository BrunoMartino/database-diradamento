// Consistência · MongoDB · 02: consistência em leitura com um nó só
//
// A pergunta: se uma operação commitou uma mudança, a leitura seguinte
// precisa ver isso imediatamente? Com um nó só, a resposta é SIM sem
// esforço: a escrita confirmada com o write concern padrão (w: majority,
// que aqui é o único nó) aparece na leitura seguinte, com read concern
// local ou majority. Quem decide NÃO ver é a transação: ela lê do snapshot
// tirado na sua primeira operação e fica com ele até terminar.
//
// Com réplicas a resposta muda: uma leitura feita num secundário pode vir
// atrasada. Isso não é medido neste arquivo (o laboratório tem um nó); ver
// o README do tema.
//
// Rodar: tools/run src/race_conditions/consistency/mongodb/02_read_your_writes.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.stock_levels.drop();
db.stock_levels.insertOne({ _id: "teclado", quantity: 10 });
const quantity = (readConcern) =>
  db.runCommand({ find: "stock_levels", filter: { _id: "teclado" }, readConcern: { level: readConcern } }).cursor.firstBatch[0].quantity;

print("[configuração] quantos nós confirmam uma escrita e de onde vem uma leitura, por padrão");
const defaults = db.adminCommand({ getDefaultRWConcern: 1 });
const members = rs.status().members.length;
print(`    nós no replica set: ${members}; write concern padrão: w=${defaults.defaultWriteConcern.w}; read concern padrão: ${defaults.defaultReadConcern.level}`);
check(members === 1, "um nó só: não existe réplica para ficar atrasada");

print("[writer] vende 3 e recebe a confirmação");
const sold = db.stock_levels.updateOne({ _id: "teclado" }, { $inc: { quantity: -3 } });
check(sold.acknowledged && sold.modifiedCount === 1, "escrita confirmada");

print("[reader] lê logo em seguida");
check(quantity("local") === 7, "read concern local: 7");
check(quantity("majority") === 7, "read concern majority: 7");

const session = db.getMongo().startSession();
const stock = session.getDatabase(db.getName()).stock_levels;

print("[reader] abre uma transação e lê");
session.startTransaction();
check(stock.findOne({ _id: "teclado" }).quantity === 7, "dentro da transação: 7");

print("[writer] outra venda de 3, confirmada");
db.stock_levels.updateOne({ _id: "teclado" }, { $inc: { quantity: -3 } });
check(quantity("local") === 4, "fora da transação o estoque já é 4");

print("[reader] relê dentro da transação");
check(stock.findOne({ _id: "teclado" }).quantity === 7, "a transação continua vendo 7: o dado commitado existe, ela é que não olha");
session.commitTransaction();
check(stock.findOne({ _id: "teclado" }).quantity === 4, "terminada a transação, a mesma sessão lê 4");
