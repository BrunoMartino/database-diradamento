// Índices compostos · MongoDB · 05: manter { customer_id } e { customer_id, status, created_at } ao mesmo tempo
//
// O composto já atende tudo que o índice só em customer_id atende, porque
// customer_id é o prefixo dele. Este arquivo mede o que se paga por manter
// os dois (espaço e uma inserção a mais por documento) e o efeito de um
// update no campo status, que faz parte da chave do composto.
//
// Remover um índice existente que ficou redundante NÃO é o padrão: é uma das
// decisões que se leva ao desenvolvedor (ver "Regra de conduta" no README).
//
// Os contadores por índice vêm do WiredTiger (stats({ indexDetails: true })).
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/composite_indexes/mongodb/05_redundant_prefix_index.js

load("src/indexing/composite_indexes/mongodb/_helpers.js");

// Cópia de 500.000 pedidos, para as escritas do teste não mexerem em ci_orders.
db.ci_dup.drop();
db.ci_orders.aggregate([{ $match: { _id: { $lte: 500000 } } }, { $out: "ci_dup" }]);
db.ci_dup.createIndex({ customer_id: 1, status: 1, created_at: 1 });
db.ci_dup.createIndex({ customer_id: 1 });
const COMPOUND = "customer_id_1_status_1_created_at_1", SIMPLE = "customer_id_1";
const cursorStats = () => {
  const details = db.ci_dup.stats({ indexDetails: true }).indexDetails;
  return Object.fromEntries(Object.entries(details).map(([name, detail]) =>
    [name, { inserts: detail.cursor["insert calls"], removes: detail.cursor["remove calls"] }]));
};

print("== 1. insert de 100.000 pedidos com os dois índices ==");
const beforeInsert = cursorStats();
db.ci_orders.aggregate([{ $match: { _id: { $gt: 500000, $lte: 600000 } } },
                        { $merge: { into: "ci_dup", whenMatched: "fail", whenNotMatched: "insert" } }]);
const afterInsert = cursorStats();
const inserted = (name) => afterInsert[name].inserts - beforeInsert[name].inserts;
print(`  inserções por índice: _id_ ${inserted("_id_")} | composto ${inserted(COMPOUND)} | { customer_id } ${inserted(SIMPLE)}`);
check(inserted(COMPOUND) === 100000 && inserted(SIMPLE) === 100000,
      "cada documento novo entra nos dois índices: 100.000 inserções em cada, o dobro do trabalho de índice");

print("== 2. espaço ==");
const sizes = db.ci_dup.stats().indexSizes;
print(`  ${COMPOUND}: ${(sizes[COMPOUND] / 1024 / 1024).toFixed(1)} MB | ${SIMPLE}: ${(sizes[SIMPLE] / 1024 / 1024).toFixed(1)} MB`);
check(db.ci_dup.validate().keysPerIndex[SIMPLE] === 600000, "o índice simples guarda 600.000 chaves que o composto já tem como prefixo");

print("== 3. a consulta só por cliente, com os dois índices e só com o composto ==");
const withBoth = run(db.ci_dup, { customer_id: 42 });
show("com os dois índices", withBoth);
db.ci_dup.dropIndex(SIMPLE);
const withCompound = run(db.ci_dup, { customer_id: 42 });
show("só com o composto", withCompound);
check(withCompound.plan === `FETCH <- IXSCAN(${COMPOUND})` && withCompound.keys === withBoth.keys && withCompound.docs === withBoth.docs,
      "sem o simples, a mesma consulta é atendida pelo prefixo do composto, com as mesmas chaves e documentos examinados");

print("== 4. efeito na escrita: update em status (campo da chave) e em total (fora da chave) ==");
db.ci_dup.createIndex({ created_at: 1 });
const beforeTotal = cursorStats();
db.ci_dup.updateMany({ _id: { $lte: 10000 } }, { $inc: { total: 1 } });
const afterTotal = cursorStats();
db.ci_dup.updateMany({ _id: { $lte: 10000 } }, { $set: { status: "archived" } });
const afterStatus = cursorStats();
const delta = (after, before, name) => `${after[name].removes - before[name].removes} remoções e ${after[name].inserts - before[name].inserts} inserções`;
print(`  update de total em 10.000 documentos:  composto ${delta(afterTotal, beforeTotal, COMPOUND)} | { created_at } ${delta(afterTotal, beforeTotal, "created_at_1")}`);
print(`  update de status em 10.000 documentos: composto ${delta(afterStatus, afterTotal, COMPOUND)} | { created_at } ${delta(afterStatus, afterTotal, "created_at_1")}`);
check(afterTotal[COMPOUND].inserts === beforeTotal[COMPOUND].inserts && afterTotal["created_at_1"].inserts === beforeTotal["created_at_1"].inserts,
      "campo fora de qualquer índice: nenhum índice é tocado");
check(afterStatus[COMPOUND].inserts - afterTotal[COMPOUND].inserts === 10000 && afterStatus[COMPOUND].removes - afterTotal[COMPOUND].removes === 10000,
      "campo da chave do composto: a chave antiga sai e a nova entra (10.000 remoções e 10.000 inserções)");
check(afterStatus["created_at_1"].inserts === afterTotal["created_at_1"].inserts,
      "e o índice de created_at, que não contém status, não é tocado");
