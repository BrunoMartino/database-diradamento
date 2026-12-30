// Indexação no MongoDB · 02: para onde o índice aponta
//
// Numa coleção comum, o documento mora numa estrutura ordenada por RecordId,
// um número interno dado na inserção. Todo índice, inclusive o de _id, guarda
// a chave e o RecordId: achou no índice, um salto até o documento.
// Numa coleção clusterizada, o documento mora na própria árvore do _id: não
// existe índice _id_ separado e os índices secundários guardam o _id.
//
// Os saltos são contados nos cursores do WiredTiger (stats com indexDetails):
// "nexts" são avanços do cursor num índice, "searches" são buscas na
// estrutura dos documentos.
//
// Pressupõe 00_setup.js (coleção mi_orders).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/02_where_the_index_points.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

print("== 1. o RecordId nasce na inserção e não muda no update ==");
db.mi_record_ids.drop();
db.mi_record_ids.insertMany([{ _id: "zeta" }, { _id: "alfa" }, { _id: 77 }]);
const recordIdOf = (id) => db.mi_record_ids.find({ _id: id }).showRecordId().next().$recordId.toNumber();
const inOrder = db.mi_record_ids.find().showRecordId().toArray().map((doc) => `${doc._id} → ${doc.$recordId}`).join(", ");
print("    _id → RecordId, na ordem em que estão guardados: " + inOrder);
check(recordIdOf("zeta") === 1 && recordIdOf("alfa") === 2 && recordIdOf(77) === 3, "RecordId 1, 2, 3 na ordem de inserção, qualquer que seja o _id");
db.mi_record_ids.updateOne({ _id: "zeta" }, { $set: { payload: "x".repeat(5000) } });
check(recordIdOf("zeta") === 1, "update que aumenta o documento em 5 kB: o RecordId continua 1");
db.mi_record_ids.deleteOne({ _id: "alfa" });
db.mi_record_ids.insertOne({ _id: "alfa" });
check(recordIdOf("alfa") === 4, "apagar e inserir de novo o mesmo _id: RecordId novo (4)");

print("== 2. coleção comum: o índice secundário leva ao RecordId ==");
db.mi_orders.dropIndexes();
db.mi_orders.createIndex({ customer_id: 1 });
const sample = db.mi_orders.find({ customer_id: 4242 }, { customer_id: 1 }).limit(3).showRecordId().toArray();
sample.forEach((doc) => print(`    customer_id ${doc.customer_id}, _id ${doc._id} → RecordId ${doc.$recordId}`));
check(sample.every((doc) => typeof doc.$recordId.toNumber() === "number"), "o $recordId é um inteiro de 64 bits");
print("    (aqui ele coincide com o _id porque os pedidos foram inseridos em ordem de _id)");

print("== 3. coleção comum: os saltos de uma leitura ==");
let before = cursorCounters(db.mi_orders);
db.mi_orders.find({ customer_id: 4242 }).toArray();
let touched = countersDiff(before, cursorCounters(db.mi_orders));
print("    find({ customer_id: 4242 }), 25 pedidos: " + JSON.stringify(touched));
check(touched.customer_id_1.nexts >= 25 && touched.coll.searches === 25 && !touched._id_,
  "entradas lidas em customer_id_1 e 25 buscas na coleção: um salto por documento, sem passar pelo _id_");

before = cursorCounters(db.mi_orders);
db.mi_orders.find({ _id: 4242 }).toArray();
touched = countersDiff(before, cursorCounters(db.mi_orders));
print("    find({ _id: 4242 }): " + JSON.stringify(touched));
check(touched._id_.nexts === 1 && touched.coll.searches === 1,
  "busca por _id também são duas estruturas: o índice _id_ e depois a coleção");

print("== 4. coleção clusterizada: o documento mora na árvore do _id ==");
// 100 mil eventos em cada coleção, com ObjectId no formato real
// (4 bytes de segundos, 5 fixos, 3 de contador), um evento por minuto.
const EVENTS = 100000;
const START = Math.floor(new Date("2026-01-01T00:00:00Z").getTime() / 1000);
const objectIdOf = (i) => ObjectId.createFromHexString(
  (START + i * 60).toString(16).padStart(8, "0") + "a1b2c3d4e5" + i.toString(16).padStart(6, "0"));
const eventOf = (i) => ({ _id: objectIdOf(i), customer_id: (i * 7919) % 20000, note: "event " + i });
const fillEvents = (name, options) => {
  db[name].drop();
  db.createCollection(name, options);
  for (let first = 0; first < EVENTS; first += 10000) {
    db[name].insertMany([...Array(10000)].map((_, k) => eventOf(first + k)));
  }
  createIndexInBulk(db[name], { customer_id: 1 }); // ver _helpers.js: garante a carga em massa, para comparar tamanhos
};
fillEvents("mi_events_plain", {});
fillEvents("mi_events_clustered", { clusteredIndex: { key: { _id: 1 }, unique: true } });
db.adminCommand({ fsync: 1 }); // grava o que está em memória, para os tamanhos em disco valerem

const clusteredIndexes = db.mi_events_clustered.getIndexes();
printjson(clusteredIndexes);
check(clusteredIndexes.find((ix) => ix.name === "_id_").clustered === true, "getIndexes() lista o _id_ marcado como clustered");
const keysPlain = db.mi_events_plain.validate().keysPerIndex;
const keysClustered = db.mi_events_clustered.validate().keysPerIndex;
print("    chaves por índice, coleção comum:        " + JSON.stringify(keysPlain));
print("    chaves por índice, coleção clusterizada: " + JSON.stringify(keysClustered));
check(keysPlain._id_ === EVENTS && keysClustered._id_ === undefined, "na clusterizada não existe a estrutura _id_: só o índice secundário tem chaves");

const dropClustered = (() => { try { db.mi_events_clustered.dropIndex("_id_"); } catch (e) { return e; } })();
print(`    dropIndex('_id_'): erro ${dropClustered.code}: ${dropClustered.message}`);
check(dropClustered && dropClustered.code === 5979800, "o índice clusterizado também não pode ser removido (erro 5979800)");

const clusteredDoc = db.mi_events_clustered.find({ customer_id: 4242 }, { customer_id: 1 }).limit(1).showRecordId().next();
const recordIdHex = clusteredDoc.$recordId.toString("hex");
print(`    _id ${clusteredDoc._id.toHexString()} → RecordId (hex) ${recordIdHex}`);
check(recordIdHex.endsWith(clusteredDoc._id.toHexString()), "na clusterizada o $recordId é o próprio _id (um byte de tipo e os 12 bytes do ObjectId)");

print("== 5. coleção clusterizada: os saltos de uma leitura ==");
const byId = db.mi_events_clustered.find({ _id: objectIdOf(4242) }).explain("executionStats");
const byIdWork = show("find({ _id: ... })", byId);
check(stagesOf(byId) === "EXPRESS_CLUSTERED_IXSCAN" && byIdWork.keys === 0 && byIdWork.docs === 1,
  "EXPRESS_CLUSTERED_IXSCAN: nenhuma chave de índice examinada, 1 documento");
before = cursorCounters(db.mi_events_clustered);
db.mi_events_clustered.find({ _id: objectIdOf(4242) }).toArray();
touched = countersDiff(before, cursorCounters(db.mi_events_clustered));
print("    find({ _id: ... }): " + JSON.stringify(touched));
check(touched.coll.searches === 1 && Object.keys(touched).length === 1, "busca por _id toca uma estrutura só: a coleção");

before = cursorCounters(db.mi_events_clustered);
db.mi_events_clustered.find({ customer_id: 4242 }).toArray();
touched = countersDiff(before, cursorCounters(db.mi_events_clustered));
print("    find({ customer_id: 4242 }), 5 eventos: " + JSON.stringify(touched));
check(touched.customer_id_1.nexts >= 5 && touched.coll.searches === 5, "índice secundário: continua um salto por documento, agora pela chave _id");

const idRange = db.mi_events_clustered.find({ _id: { $gte: objectIdOf(100), $lt: objectIdOf(200) } }).explain("executionStats");
const idRangeWork = show("find({ _id: { $gte: ..., $lt: ... } })  -- faixa de 100 eventos", idRange);
check(stagesOf(idRange) === "CLUSTERED_IXSCAN" && idRangeWork.keys === 0 && idRangeWork.docs <= 101,
  "faixa de _id: CLUSTERED_IXSCAN, lê só aquele trecho da coleção, sem chave de índice");

const withId = db.mi_events_clustered.find({ customer_id: 4242 }, { _id: 1, customer_id: 1 }).explain("executionStats");
const withIdWork = show("find({ customer_id: 4242 }, { _id: 1, customer_id: 1 })", withId);
check(stagesOf(withId) === "PROJECTION_SIMPLE <- FETCH <- IXSCAN" && withIdWork.docs === 5,
  "o índice secundário carrega o _id, mas a projeção com _id ainda busca o documento");

const sorted = db.mi_events_clustered.find().sort({ _id: 1 }).limit(5).explain("executionStats");
show("find().sort({ _id: 1 }).limit(5)", sorted);
check(stagesOf(sorted) === "LIMIT <- COLLSCAN", "ordenar por _id é ler a coleção na ordem em que ela está guardada");

print("== 6. o que cada desenho custa em disco (100 mil documentos) ==");
const plain = db.mi_events_plain.stats();
const clustered = db.mi_events_clustered.stats();
print(`    comum:        documentos ${kb(plain.storageSize)}, _id_ ${kb(plain.indexSizes._id_)}, customer_id_1 ${kb(plain.indexSizes.customer_id_1)}`);
print(`    clusterizada: documentos ${kb(clustered.storageSize)}, sem _id_, customer_id_1 ${kb(clustered.indexSizes.customer_id_1)}`);
check(clustered.indexSizes._id_ === undefined && clustered.totalIndexSize < plain.totalIndexSize,
  "a clusterizada economiza o índice _id_ inteiro");
check(clustered.indexSizes.customer_id_1 > plain.indexSizes.customer_id_1,
  "e paga no índice secundário, que guarda o _id (12 bytes) no lugar do RecordId");
