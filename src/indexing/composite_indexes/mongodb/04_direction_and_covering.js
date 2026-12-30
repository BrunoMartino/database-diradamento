// Índices compostos · MongoDB · 04: direção do sort e covered query
//
// Direção: um índice composto atende o sort na ordem em que foi declarado e
// na ordem exatamente inversa. Sort que mistura direções de outro jeito
// precisa de um índice declarado com essas direções.
//
// Covered query: se o filtro e a projeção só usam campos do índice, nenhum
// documento é lido (estágio PROJECTION_COVERED, totalDocsExamined 0). O _id
// não faz parte do índice secundário: a projeção precisa excluí-lo.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/composite_indexes/mongodb/04_direction_and_covering.js

load("src/indexing/composite_indexes/mongodb/_helpers.js");
dropIndexes(db.ci_orders);
db.ci_orders.createIndex({ customer_id: 1, status: 1, created_at: 1 });

print("== 1. sort em uma direção só: o mesmo índice serve para os dois sentidos ==");
const asc = run(db.ci_orders, { customer_id: 42, status: "paid" }, { sort: { created_at: 1 }, limit: 5 });
const desc = run(db.ci_orders, { customer_id: 42, status: "paid" }, { sort: { created_at: -1 }, limit: 5 });
check(!/SORT/.test(asc.plan) && !/SORT/.test(desc.plan) && asc.keys === 5 && desc.keys === 5,
      "sort created_at 1 e -1: sem SORT, 5 chaves examinadas em cada um");

print("== 2. sort com direções misturadas: { status: 1, created_at: -1 } ==");
const mixed = { sort: { status: 1, created_at: -1 }, limit: 20 };
const plain = run(db.ci_orders, { customer_id: 0 }, mixed);
show("índice { customer_id: 1, status: 1, created_at: 1 }", plain);
check(/SORT/.test(plain.plan) && plain.keys === 100050,
      "índice todo ascendente: examina as 100.050 chaves do cliente e ordena em memória");
db.ci_orders.createIndex({ customer_id: 1, status: 1, created_at: -1 });
const declared = run(db.ci_orders, { customer_id: 0 }, mixed);
show("índice { customer_id: 1, status: 1, created_at: -1 }", declared);
check(!/SORT/.test(declared.plan) && declared.keys === 20,
      "índice declarado com created_at: -1: lê na ordem pedida, 20 chaves, sem SORT");
const inverse = run(db.ci_orders, { customer_id: 0 }, { sort: { status: -1, created_at: 1 }, limit: 20 });
check(!/SORT/.test(inverse.plan) && inverse.keys === 20,
      "o mesmo índice também atende o sort inverso { status: -1, created_at: 1 }");
db.ci_orders.dropIndex("customer_id_1_status_1_created_at_-1");

print("== 3. covered query: a consulta quente pede total e created_at ==");
const hot = (projection) => run(db.ci_orders, { customer_id: 42, status: "paid" },
                                { sort: { created_at: -1 }, limit: 20, projection });
const fetched = hot({ _id: 0, total: 1, created_at: 1 });
show("índice sem total, projeção { _id: 0, total: 1, created_at: 1 }", fetched);
check(/FETCH/.test(fetched.plan) && fetched.docs === 20, "total não está no índice: 20 documentos lidos");
const sizeBefore = db.ci_orders.stats().indexSizes["customer_id_1_status_1_created_at_1"];

dropIndexes(db.ci_orders);
db.ci_orders.createIndex({ customer_id: 1, status: 1, created_at: 1, total: 1 });
const covered = hot({ _id: 0, total: 1, created_at: 1 });
show("índice com total, projeção { _id: 0, total: 1, created_at: 1 }", covered);
check(/PROJECTION_COVERED/.test(covered.plan) && !/FETCH/.test(covered.plan) && covered.docs === 0,
      "com total na chave: PROJECTION_COVERED, nenhum documento lido");
const withId = hot({ total: 1, created_at: 1 });
show("o mesmo índice, projeção { total: 1, created_at: 1 } (o _id vem por padrão)", withId);
check(/FETCH/.test(withId.plan) && withId.docs === 20,
      "sem excluir o _id a cobertura se perde: o _id não está no índice secundário, e os 20 documentos são lidos");
const sizeAfter = db.ci_orders.stats().indexSizes["customer_id_1_status_1_created_at_1_total_1"];
print(`  tamanho em disco: índice sem total ${(sizeBefore / 1024 / 1024).toFixed(1)} MB | com total ${(sizeAfter / 1024 / 1024).toFixed(1)} MB`);
