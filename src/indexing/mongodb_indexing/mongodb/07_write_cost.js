// Indexação no MongoDB · 07: o custo dos índices na escrita
//
// Insert e delete mexem na coleção e em todos os índices. Update mexe na
// coleção e só nos índices cuja chave mudou. A prova está nos contadores de
// cursor do WiredTiger, lidos por estrutura (a coleção e cada índice) antes
// e depois de cada operação. O tempo de inserir 100 mil documentos com 0, 1,
// 3 e 7 índices secundários é impresso, mas não é conferido: varia com a
// máquina e com a carga.
//
// Cria a própria coleção (mi_write_cost).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/07_write_cost.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

const TOTAL = 100000;
const BATCH = 10000;
const REGIONS = ["north", "south", "east", "west", "center"];
const CHANNELS = ["web", "app", "store", "phone"];
const STATUSES = ["pending", "paid", "shipped", "cancelled"];
const START = new Date("2026-01-01T00:00:00Z").getTime();
const orderOf = (i) => ({
  _id: i + 1,
  customer_id: (i * 7919 + 37 * Math.floor(i / 20000)) % 20000,
  seller_id: (i * 31) % 2000,
  product_id: (i * 17) % 5000,
  region: REGIONS[(i * 3) % 5],
  channel: CHANNELS[Math.floor(i / 5) % 4],
  status: STATUSES[i % 4],
  created_at: new Date(START + i * 60000),
  total: ((i * 37) % 100000) / 100,
  note: "order " + (i + 1),
});
const FIELDS = ["customer_id", "seller_id", "product_id", "region", "channel", "status", "created_at"];
const coll = db.mi_write_cost;

// Os documentos são montados antes, para o relógio medir só o insertMany.
const batches = [];
for (let first = 0; first < TOTAL; first += BATCH) batches.push([...Array(BATCH)].map((_, k) => orderOf(first + k)));

// Recria a coleção com os n primeiros índices e insere os 100 mil documentos.
const insertWith = (n) => {
  coll.drop();
  db.createCollection("mi_write_cost");
  FIELDS.slice(0, n).forEach((field) => coll.createIndex({ [field]: 1 }));
  const before = cursorCounters(coll);
  const started = Date.now();
  batches.forEach((batch) => coll.insertMany(batch));
  const ms = Date.now() - started;
  return { ms, touched: countersDiff(before, cursorCounters(coll)) };
};

print("== 1. insert: 100 mil documentos com 0, 1, 3 e 7 índices secundários ==");
// Três rodadas, com as quatro configurações se alternando dentro de cada uma,
// para a carga da máquina pesar parecido em todas. A última rodada termina na
// coleção com 7 índices, que as seções seguintes usam.
const CONFIGS = [0, 1, 3, 7];
const times = { 0: [], 1: [], 3: [], 7: [] };
const results = {};
for (let round = 1; round <= 3; round++) {
  for (const n of CONFIGS) {
    const run = insertWith(n);
    times[n].push(run.ms);
    if (round < 3) continue;
    const touched = run.touched;
    const indexes = Object.keys(touched).filter((name) => name !== "coll");
    db.adminCommand({ fsync: 1 }); // tamanhos de stats() são de arquivo
    results[n] = {
      ms: median(times[n]),
      structures: Object.keys(touched).filter((name) => touched[name].inserts >= TOTAL).length,
      keyBytes: indexes.reduce((sum, name) => sum + touched[name].insertBytes, 0) / TOTAL,
      docBytes: touched.coll.insertBytes / TOTAL,
      indexSize: coll.stats().totalIndexSize,
    };
  }
}
for (const n of CONFIGS) {
  print(`    ${n} índices secundários: ${results[n].structures} gravações por documento` +
    ` (${results[n].docBytes.toFixed(0)} bytes de documento + ${results[n].keyBytes.toFixed(0)} de chaves)` +
    `   índices em disco ${kb(results[n].indexSize).padStart(8)}   tempo ${String(results[n].ms).padStart(5)} ms`);
}
check(results[0].structures === 2, "sem índice secundário, cada insert grava em 2 estruturas: a coleção e o _id_");
check(results[1].structures === 3, "com 1 índice secundário, em 3");
check(results[3].structures === 5, "com 3, em 5");
check(results[7].structures === 9, "com 7, em 9: uma gravação a mais por índice, em todo insert");
check(results[7].keyBytes < results[7].docBytes, "em bytes, as chaves dos 8 índices somam menos que o documento: o que cresce é o número de árvores em que cada insert mexe");
check(results[7].indexSize > 2 * results[0].indexSize,
  `com 7 índices secundários, os índices ocupam ${(results[7].indexSize / results[0].indexSize).toFixed(1)}x o espaço do _id_ sozinho`);
print(`    tempo (mediana de 3, visto do mongosh): com 7 índices, ${(results[7].ms / results[0].ms).toFixed(1)}x o tempo sem índice secundário; varia com a máquina e a carga`);

// A coleção ficou com os 7 índices e 100 mil documentos. Mais um composto:
coll.createIndex({ customer_id: 1, status: 1 });
// Roda a operação e devolve em quais índices ela escreveu. Num índice, trocar
// uma chave é uma remoção e uma inserção. O que aconteceu na coleção sai do
// resultado da própria operação (modifiedCount, deletedCount).
const touchedBy = (label, operation) => {
  const before = cursorCounters(coll);
  const result = operation();
  const touched = countersDiff(before, cursorCounters(coll));
  const written = {};
  for (const name in touched) {
    const { inserts = 0, removes = 0 } = touched[name];
    if (name !== "coll" && (inserts || removes)) written[name] = { ...(removes && { removes }), ...(inserts && { inserts }) };
  }
  print(`    ${label}`);
  const counts = ["matchedCount", "modifiedCount", "deletedCount"].filter((key) => key in result).map((key) => `${key} ${result[key]}`);
  print(`      documentos: ${counts.join(", ")}`);
  print(`      índices escritos: ${JSON.stringify(written)}`);
  return { written, result };
};
const only = (written, names) => Object.keys(written).sort().join() === [...names].sort().join();
const swapped = (counters) => counters.removes >= 1000 && counters.inserts >= 1000;

print("== 2. update de campo não indexado: nenhum índice é tocado ==");
let op = touchedBy("updateMany({ _id: 1..1000 }, { $set: { note: 'changed' } })",
  () => coll.updateMany({ _id: { $lte: 1000 } }, { $set: { note: "changed" } }));
check(op.result.modifiedCount === 1000 && only(op.written, []),
  "1.000 documentos modificados; nenhum dos 9 índices recebeu escrita");

print("== 3. update de campo indexado: só os índices que têm o campo ==");
op = touchedBy("updateMany({ _id: 1..1000 }, { $set: { region: 'overseas' } })",
  () => coll.updateMany({ _id: { $lte: 1000 } }, { $set: { region: "overseas" } }));
check(op.result.modifiedCount === 1000 && only(op.written, ["region_1"]) && swapped(op.written.region_1),
  "region está em um índice: as 1.000 chaves saem e entram em region_1, e mais nenhum índice é escrito");

op = touchedBy("updateMany({ _id: 1..1000 }, { $set: { status: 'refunded' } })",
  () => coll.updateMany({ _id: { $lte: 1000 } }, { $set: { status: "refunded" } }));
check(only(op.written, ["status_1", "customer_id_1_status_1"]) && swapped(op.written.status_1) && swapped(op.written.customer_id_1_status_1),
  "status está em dois índices (status_1 e o composto): os dois são regravados, os outros 7 não");

print("== 4. update que não muda o valor não escreve nada ==");
op = touchedBy("updateMany({ _id: 1..1000 }, { $set: { status: 'refunded' } })  -- de novo",
  () => coll.updateMany({ _id: { $lte: 1000 } }, { $set: { status: "refunded" } }));
check(op.result.matchedCount === 1000 && op.result.modifiedCount === 0 && only(op.written, []),
  "1.000 documentos encontrados, 0 modificados, nenhum índice escrito");

print("== 5. delete: todos os índices ==");
op = touchedBy("deleteMany({ _id: 1..1000 })", () => coll.deleteMany({ _id: { $lte: 1000 } }));
check(op.result.deletedCount === 1000 && Object.keys(op.written).length === 9 && Object.values(op.written).every((w) => w.removes >= 1000),
  "1.000 documentos apagados e 1.000 chaves removidas em cada um dos 9 índices (o _id_ e os 8 secundários)");
