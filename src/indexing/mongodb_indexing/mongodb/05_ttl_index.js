// Indexação no MongoDB · 05: índice TTL
//
// Um índice de um campo só, com expireAfterSeconds, faz o servidor apagar o
// documento quando a data do campo fica mais velha que o prazo. Quem apaga
// é um monitor em segundo plano que passa a cada 60 segundos
// (ttlMonitorSleepSecs): a remoção não acontece no instante em que o prazo
// vence. Este exemplo espera a passada de verdade, por isso pode levar
// pouco mais de um minuto.
//
// Cria as próprias coleções (mi_sessions e mi_tokens).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/05_ttl_index.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

const HOUR = 3600 * 1000;
const now = new Date();
const idsOf = (coll) => coll.find({}, { _id: 1 }).sort({ _id: 1 }).toArray().map((doc) => doc._id);
const errorOf = (fn) => { try { fn(); } catch (e) { return e; } throw new Error("não confere: a operação deveria falhar"); };

print("== 1. prazo contado a partir de uma data de criação ==");
db.mi_sessions.drop();
db.mi_sessions.insertMany([
  { _id: "old", created_at: new Date(now - HOUR) },                               // venceu há uma hora
  { _id: "fresh", created_at: now },                                              // vence em 5 segundos
  { _id: "future", created_at: new Date(now.getTime() + HOUR) },                  // data no futuro
  { _id: "array", created_at: [new Date(now.getTime() + HOUR), new Date(now - HOUR)] }, // vale a data mais antiga
  { _id: "text", created_at: now.toISOString() },                                 // texto, não data
  { _id: "number", created_at: now.getTime() },                                   // número, não data
  { _id: "missing" },                                                             // sem o campo
]);
db.mi_sessions.createIndex({ created_at: 1 }, { expireAfterSeconds: 5 });
const ttlIndex = db.mi_sessions.getIndexes().find((ix) => ix.name === "created_at_1");
print("    " + JSON.stringify(ttlIndex));
check(ttlIndex.expireAfterSeconds === 5, "o índice guarda o prazo em expireAfterSeconds");

print("== 2. data de validade explícita: expireAfterSeconds 0 ==");
db.mi_tokens.drop();
db.mi_tokens.insertMany([
  { _id: "expired", expires_at: new Date(now - HOUR) },
  { _id: "valid", expires_at: new Date(now.getTime() + HOUR) },
]);
db.mi_tokens.createIndex({ expires_at: 1 }, { expireAfterSeconds: 0 });

print("== 3. quem apaga é o monitor: espera a próxima passada ==");
const passesBefore = db.serverStatus().metrics.ttl.passes;
print("    intervalo do monitor (ttlMonitorSleepSecs): " + db.adminCommand({ getParameter: 1, ttlMonitorSleepSecs: 1 }).ttlMonitorSleepSecs + " s");
const started = Date.now();
let seen = "";
while (Date.now() - started < 130000) {
  const current = idsOf(db.mi_sessions).join(", ");
  if (current !== seen) {
    print(`    ${((Date.now() - started) / 1000).toFixed(1)}s: mi_sessions = ${current}`);
    seen = current;
  }
  if (!idsOf(db.mi_sessions).includes("fresh") && !idsOf(db.mi_tokens).includes("expired")) break;
  sleep(500);
}
const waited = (Date.now() - started) / 1000;
print(`    fresh venceu aos 5 s e saiu aos ${waited.toFixed(1)}s: entre vencer e sumir existe a espera pela passada`);
check(db.serverStatus().metrics.ttl.passes > passesBefore, "o contador de passadas do monitor (metrics.ttl.passes) avançou");

print("== 4. quem saiu e quem ficou ==");
const sessions = idsOf(db.mi_sessions);
check(!sessions.includes("old") && !sessions.includes("fresh"), "old e fresh venceram e foram apagados");
check(!sessions.includes("array"), "array de datas: vale a mais antiga, apagado");
check(sessions.includes("future"), "future ainda não venceu: fica");
check(sessions.includes("text") && sessions.includes("number"), "campo com texto ou número no lugar da data: nunca vence");
check(sessions.includes("missing"), "documento sem o campo: nunca vence");
check(idsOf(db.mi_tokens).join() === "valid", "mi_tokens: o vencido saiu, o válido ficou");

print("== 5. limites do índice TTL ==");
const compound = errorOf(() => db.mi_sessions.createIndex({ created_at: 1, user_id: 1 }, { expireAfterSeconds: 5 }));
print(`    composto: erro ${compound.code} (${compound.codeName})`);
check(compound.code === 67, "índice composto não aceita TTL: erro 67 (CannotCreateIndex)");
const onId = errorOf(() => db.mi_sessions.createIndex({ _id: 1 }, { expireAfterSeconds: 5 }));
print(`    em _id: erro ${onId.code} (${onId.codeName})`);
check(onId.code === 197, "o índice de _id não aceita TTL: erro 197 (InvalidIndexSpecificationOption)");

print("== 6. o prazo muda com collMod, sem recriar o índice ==");
const changed = db.runCommand({ collMod: "mi_sessions", index: { keyPattern: { created_at: 1 }, expireAfterSeconds: 3600 } });
check(Number(changed.expireAfterSeconds_old) === 5 && Number(changed.expireAfterSeconds_new) === 3600, "expireAfterSeconds: 5 → 3600");

print("== 7. fora o prazo, é um índice comum ==");
const plan = db.mi_sessions.find({ created_at: { $gt: now } }).explain("executionStats");
show("find({ created_at: { $gt: agora } })", plan);
check(stagesOf(plan) === "FETCH <- IXSCAN" && ixscanOf(plan).indexName === "created_at_1", "a consulta por data usa o índice TTL");
