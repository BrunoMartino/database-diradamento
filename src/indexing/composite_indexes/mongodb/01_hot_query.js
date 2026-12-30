// Índices compostos · MongoDB · 01: a consulta quente, com dois índices simples e com o composto
//
// "Os últimos 20 pedidos pagos de um cliente":
//
//   db.ci_orders.find({ customer_id: 42, status: "paid" }).sort({ created_at: -1 }).limit(20)
//
// Com um índice só em customer_id e outro só em status, o banco usa um, filtra
// o resto no documento e ordena em memória. Com
// { customer_id: 1, status: 1, created_at: 1 } ele desce uma vez até o trecho
// exato e lê 20 chaves já em ordem.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/composite_indexes/mongodb/01_hot_query.js

load("src/indexing/composite_indexes/mongodb/_helpers.js");
const hot = () => run(db.ci_orders, { customer_id: 42, status: "paid" }, { sort: { created_at: -1 }, limit: 20 });

print("== A. dois índices simples: { customer_id: 1 } e { status: 1 } ==");
dropIndexes(db.ci_orders);
db.ci_orders.createIndex({ customer_id: 1 });
db.ci_orders.createIndex({ status: 1 });
const simple = hot();
show("consulta quente", simple);
check(/IXSCAN\(customer_id_1\)/.test(simple.plan) && !/status_1/.test(simple.plan) && simple.docs === 50,
      "A: usa o índice de customer_id, busca os 50 pedidos do cliente e confere o status no documento");
check(/SORT/.test(simple.plan), "A: e ainda ordena em memória (estágio SORT)");

print("== B. um índice composto { customer_id: 1, status: 1, created_at: 1 } ==");
dropIndexes(db.ci_orders);
db.ci_orders.createIndex({ customer_id: 1, status: 1, created_at: 1 });
const compound = hot();
show("consulta quente", compound);
check(compound.plan === "LIMIT <- FETCH <- IXSCAN(customer_id_1_status_1_created_at_1)",
      "B: uma descida no composto, sem SORT");
check(compound.keys === 20 && compound.docs === 20,
      "B: 20 chaves e 20 documentos examinados; o limit para na vigésima chave");
