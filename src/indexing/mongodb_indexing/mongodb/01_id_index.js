// Indexação no MongoDB · 01: o índice de _id
//
// Toda coleção nasce com um índice único em _id, chamado _id_. Ele não pode
// ser removido nem escondido, e a busca por _id tem um caminho próprio no
// plano (EXPRESS_IXSCAN no MongoDB 8).
//
// Pressupõe 00_setup.js (coleção mi_orders).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/01_id_index.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

// Devolve o erro de uma operação que tem de falhar.
const errorOf = (fn) => { try { fn(); } catch (e) { return e; } throw new Error("não confere: a operação deveria falhar"); };

print("== 1. a coleção recém-carregada já tem um índice ==");
db.mi_orders.dropIndexes(); // remove todos os índices, menos o de _id
const indexes = db.mi_orders.getIndexes();
printjson(indexes);
check(indexes.length === 1 && indexes[0].name === "_id_", "dropIndexes() removeu os outros e o _id_ ficou");

print("== 2. ele é único ==");
const dup = errorOf(() => db.mi_orders.insertOne({ _id: 42 }));
print(`    erro ${dup.code}: ${dup.message}`);
check(dup.code === 11000, "segundo documento com _id 42: E11000 (duplicate key)");

print("== 3. não pode ser removido nem escondido ==");
const drop = errorOf(() => db.mi_orders.dropIndex("_id_"));
print(`    dropIndex: erro ${drop.code} (${drop.codeName}): ${drop.message}`);
check(drop.code === 72, "dropIndex('_id_') falha com o erro 72 (InvalidOptions)");
const hide = errorOf(() => db.mi_orders.hideIndex("_id_"));
print(`    hideIndex: erro ${hide.code} (${hide.codeName}): ${hide.message}`);
check(hide.code === 2, "hideIndex('_id_') falha com o erro 2 (BadValue)");

print("== 4. busca por um _id: caminho expresso ==");
const one = db.mi_orders.find({ _id: 42 }).explain("executionStats");
const work = show("find({ _id: 42 })", one);
check(stagesOf(one) === "EXPRESS_IXSCAN", "o plano é EXPRESS_IXSCAN, sem estágio FETCH separado");
check(work.keys === 1 && work.docs === 1, "1 chave e 1 documento examinados para 1 devolvido");

print("== 5. faixa de _id: o mesmo índice, pelo caminho comum ==");
const range = db.mi_orders.find({ _id: { $gte: 100, $lt: 200 } }).explain("executionStats");
const rangeWork = show("find({ _id: { $gte: 100, $lt: 200 } })", range);
check(stagesOf(range) === "FETCH <- IXSCAN" && ixscanOf(range).indexName === "_id_", "FETCH <- IXSCAN no índice _id_");
check(rangeWork.keys === 100 && rangeWork.docs === 100, "100 chaves e 100 documentos examinados para 100 devolvidos");
