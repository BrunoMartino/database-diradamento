// Índices parciais · MongoDB · 02: a consulta precisa incluir a condição do filtro
//
// O MongoDB só usa um índice parcial quando o filtro da consulta garante
// que todo documento pedido está dentro do índice. Aqui a chave é outro
// campo (customer_id) e a condição continua sendo status = "active": "os
// pedidos ativos de um cliente". Prova o que casa, o que não casa, a
// implicação em faixas, a consulta coberta pelo índice parcial e o
// contador que mostra se o índice continua em uso.
//
// Pressupõe: 00_setup.js
// Rodar: tools/run src/indexing/partial_indexes/mongodb/02_query_must_match.js

load("src/indexing/partial_indexes/mongodb/_helpers.js");

const orders = db.pi_orders;
for (const name of ["pi_active_customer", "pi_big_total"]) {
  if (orders.getIndexes().some((index) => index.name === name)) orders.dropIndex(name);
}

orders.createIndex({ customer_id: 1 }, { name: "pi_active_customer", partialFilterExpression: { status: "active" } });

print("\n== 1. A consulta repete a condição do índice: usa ==");
const matching = run(orders.find({ customer_id: 4242, status: "active" }));
show("{ customer_id: 4242, status: 'active' }", matching);
check(matching.plan === "FETCH ← IXSCAN(pi_active_customer)" && matching.keys === 1,
  "IXSCAN no parcial: uma chave examinada, um documento buscado");

print("\n== 2. A consulta não cita a condição: não usa ==");
const customerOnly = run(orders.find({ customer_id: 4242 }));
show("{ customer_id: 4242 }", customerOnly);
check(customerOnly.plan === "COLLSCAN" && customerOnly.docs === 1000000,
  "só customer_id: COLLSCAN, 1.000.000 de documentos examinados para devolver 50");

print("\n== 3. Filtro que dá o mesmo resultado nos dados, mas não garante a condição: não usa ==");
const notCompleted = run(orders.find({ customer_id: 4242, status: { $ne: "completed" } }));
show("{ customer_id: 4242, status: { $ne: 'completed' } }", notCompleted);
check(notCompleted.plan === "COLLSCAN", "status ≠ 'completed' devolve o mesmo documento hoje, mas não implica status = 'active'");

const inActive = run(orders.find({ customer_id: 4242, status: { $in: ["active"] } }));
show("{ customer_id: 4242, status: { $in: ['active'] } }", inActive);
check(inActive.plan === "FETCH ← IXSCAN(pi_active_customer)", "$in com um valor só equivale à igualdade: usa");

print("\n== 4. Faixa: a consulta usa o índice se o filtro dela implica o do índice ==");
orders.createIndex({ total: 1 }, { name: "pi_big_total", partialFilterExpression: { total: { $gt: 500 } } });
const above505 = run(orders.find({ total: { $gt: 505 } }));
show("{ total: { $gt: 505 } }", above505);
check(above505.plan === "FETCH ← IXSCAN(pi_big_total)", "total > 505 implica total > 500: usa");
const above499 = run(orders.find({ total: { $gt: 499 } }));
show("{ total: { $gt: 499 } }", above499);
check(above499.plan === "COLLSCAN", "total > 499 pede documentos que o índice não tem: COLLSCAN");
orders.dropIndex("pi_big_total");

print("\n== 5. Consulta coberta: a projeção só pede o que está na chave ==");
const covered = run(orders.find({ customer_id: 4242, status: "active" }, { _id: 0, customer_id: 1 }));
show("{ customer_id: 4242, status: 'active' }, projeção { _id: 0, customer_id: 1 }", covered);
check(covered.plan === "PROJECTION_COVERED ← IXSCAN(pi_active_customer)" && covered.docs === 0,
  "PROJECTION_COVERED: nenhum documento examinado, e status nem está na chave (o filtro do índice já o garante)");

print("\n== 6. O índice parcial ainda está sendo usado? $indexStats responde ==");
const uses = () => Number(orders.aggregate([{ $indexStats: {} }, { $match: { name: "pi_active_customer" } }]).toArray()[0].accesses.ops);
const before = uses();
orders.find({ customer_id: 4242, status: "active" }).itcount();
orders.find({ customer_id: 4243, status: "active" }).itcount();
orders.find({ customer_id: 4242 }).itcount();
print(`    accesses.ops: ${before} → ${uses()}`);
check(uses() - before === 2, "três consultas, duas com a condição: o contador subiu 2; a consulta sem cobertura não conta");

orders.dropIndex("pi_active_customer");
