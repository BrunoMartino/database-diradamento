// Dimensionar o pool · MongoDB · 01: o que o servidor diz sobre conexões, e o que acontece no limite
//
// serverStatus().connections mostra as conexões abertas (current), as vagas
// que restam (available) e as recusadas (rejected). O limite efetivo é
// current + available, e acompanha o limite de arquivos abertos do processo
// (ulimit -n). Ao passar do limite o MongoDB não devolve um erro de
// "conexões demais": aceita a conexão e a fecha em seguida. Para o cliente é
// um erro de rede.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mongodb/01_server_limits.js
const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const before = db.serverStatus().connections;
const limit = before.current + before.available;
print(`conexões abertas: ${before.current}; vagas restantes: ${before.available}; recusadas até agora: ${before.rejected}`);
check(limit > 0, `limite efetivo deste servidor: ${limit} conexões (current + available)`);

const warnings = db.adminCommand({ getLog: "startupWarnings" }).log.filter((line) => line.includes("rlimits"));
if (warnings.length > 0) {
  const { currentValue, recommendedMinimum } = JSON.parse(warnings[0]).attr;
  print(`    aviso do servidor na subida: limite de arquivos abertos em ${currentValue}, recomendado ${recommendedMinimum}`);
}

if (limit > 2000) {
  print("    limite alto demais para estourar num exemplo: a segunda parte foi pulada");
  quit(0);
}

print("\nabrir clientes até o servidor recusar (cada cliente abre a sua conexão e as de monitoramento)");
const clients = [];
let error = null;
try {
  for (let i = 0; i <= limit; i++) {
    const client = new Mongo("mongodb://localhost:27017/?directConnection=true&serverSelectionTimeoutMS=2000");
    client.getDB("lab").runCommand({ ping: 1 });
    clients.push(client);
  }
} catch (e) {
  error = e;
}
const atLimit = db.serverStatus().connections;
clients.forEach((client) => client.close());

check(error !== null && atLimit.available <= 1, `com ${atLimit.current} conexões abertas por ${clients.length} clientes (vagas restantes: ${atLimit.available}), o cliente seguinte falha`);
// MongoNetworkError se a conexão recusada foi a do comando; MongoServerSelectionError se foi a de monitoramento
check(/^Mongo(Network|ServerSelection)Error$/.test(error.name) && error.message.includes("closed"), `o cliente não recebe um erro de limite, e sim de rede: ${error.name}: ${error.message}`);
check(atLimit.rejected > before.rejected, `o servidor contou a recusa: connections.rejected foi de ${before.rejected} para ${atLimit.rejected}`);

sleep(500);
const after = db.serverStatus().connections;
check(after.available > atLimit.available, `fechados os clientes, as vagas voltam (available: ${after.available})`);
