// Durabilidade · MongoDB · 01: o write concern decide quando a escrita é confirmada
//
// No MongoDB a durabilidade se escolhe por operação, com o write concern:
//   w  quantos nós precisam ter a escrita (1, um número, ou "majority")
//   j  se a confirmação espera o journal ir para o disco
// O padrão do servidor é w: "majority", que neste replica set inclui o
// journal (writeConcernMajorityJournalDefault: true). Afrouxar é pedir
// menos: com j: false (ou só w: 1) a confirmação volta com a escrita ainda
// na memória, e o journal é sincronizado depois, a cada
// journalCommitInterval. Com w: 0 o servidor nem responde: até um erro de
// chave duplicada passa em silêncio. O que se troca: confirmação mais
// rápida por uma janela em que a escrita confirmada se perde numa queda.
// A contagem de sincronizações do journal durante 100 inserts mostra a
// diferença sem depender de cronômetro.
//
// Rodar: tools/run src/race_conditions/durability/mongodb/01_write_concern.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.durable_events.drop();
db.durable_events.insertOne({ _id: 0, note: "primeiro" });

print("[configuração] o padrão do servidor");
const defaults = db.adminCommand({ getDefaultRWConcern: 1 }).defaultWriteConcern;
const majorityJournals = rs.conf().writeConcernMajorityJournalDefault;
const interval = db.adminCommand({ getParameter: 1, journalCommitInterval: 1 }).journalCommitInterval;
print(`    write concern padrão: w=${defaults.w}; majority espera o journal: ${majorityJournals}; journalCommitInterval: ${interval} ms`);
check(defaults.w === "majority" && majorityJournals === true, "por padrão a escrita só é confirmada depois do journal");

const journalSyncs = () => Number(db.serverStatus().wiredTiger.log["log sync operations"]);
const syncsDuring = (writeConcern) => {
  const before = journalSyncs();
  for (let i = 0; i < 100; i += 1) db.durable_events.insertOne({ note: JSON.stringify(writeConcern) }, { writeConcern });
  return journalSyncs() - before;
};

print("[medição] sincronizações do journal durante 100 inserts confirmados");
const withMajority = syncsDuring({ w: "majority" });
const withJournal = syncsDuring({ w: 1, j: true });
const withoutJournal = syncsDuring({ w: 1, j: false });
const onlyW1 = syncsDuring({ w: 1 });
print(`    w: majority      -> ${withMajority}`);
print(`    w: 1, j: true    -> ${withJournal}`);
print(`    w: 1, j: false   -> ${withoutJournal}`);
print(`    w: 1             -> ${onlyW1}`);
check(withMajority >= 100 && withJournal >= 100, "majority e j: true: cada confirmação esperou o journal (pelo menos 100 sincronizações)");
check(withoutJournal < 50 && onlyW1 < 50, "j: false e w: 1 sozinho: as confirmações voltaram antes do journal");

print("[w: 0] escrita sem confirmação");
const blind = db.durable_events.insertOne({ _id: 0, note: "repetido" }, { writeConcern: { w: 0 } });
check(blind.acknowledged === false, "o driver não espera resposta: acknowledged = false");
check(db.durable_events.countDocuments({ _id: 0 }) === 1 && db.durable_events.findOne({ _id: 0 }).note === "primeiro",
  "o _id 0 já existia: o insert falhou no servidor e ninguém foi avisado");

print("[w: 2] pedir mais nós do que existem");
try {
  db.durable_events.insertOne({ note: "w2" }, { writeConcern: { w: 2, wtimeout: 500 } });
  check(false, "w: 2 deveria falhar num replica set de um nó");
} catch (error) {
  check(error.code === 100, "UnsatisfiableWriteConcern (100): não há 2 nós para confirmar");
}
check(db.durable_events.countDocuments({ note: "w2" }) === 1,
  "mas o documento foi gravado neste nó: o erro de write concern não desfaz a escrita");
