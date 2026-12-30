// Índices parciais · MongoDB · 01: partialFilterExpression, tamanho e plano
//
// Mesma coleção, mesma consulta quente (os pedidos ativos), com o índice
// cheio em { status: 1 } e com o índice parcial do tema. Prova que o
// parcial guarda só as 10.000 chaves dos ativos, que a consulta quente
// examina as mesmas chaves pelos dois, que o índice cheio é usado até para
// os 99% concluídos e que forçar o parcial com hint devolve resultado
// incompleto, sem erro.
//
// Pressupõe: 00_setup.js
// Rodar: tools/run src/indexing/partial_indexes/mongodb/01_partial_filter.js

load("src/indexing/partial_indexes/mongodb/_helpers.js");

const orders = db.pi_orders;
for (const name of ["pi_status_full", "pi_status_active"]) {
  if (orders.getIndexes().some((index) => index.name === name)) orders.dropIndex(name);
}

print("\n== 1. Índice cheio em { status: 1 }: 1.000.000 de chaves ==");
orders.createIndex({ status: 1 }, { name: "pi_status_full" });

const activeByFull = run(orders.find({ status: "active" }));
show("status = 'active' (1%)", activeByFull);
check(activeByFull.plan === "FETCH ← IXSCAN(pi_status_full)", "ativos: busca pelo índice cheio");

const completedByFull = run(orders.find({ status: "completed" }));
show("status = 'completed' (99%)", completedByFull);
check(completedByFull.plan === "FETCH ← IXSCAN(pi_status_full)" && completedByFull.keys === 990000,
  "concluídos: o índice também é usado, e a consulta passa por 990.000 chaves antes de buscar cada documento");

const completedByScan = run(orders.find({ status: "completed" }).hint({ $natural: 1 }));
show("a mesma consulta forçada a varrer a coleção (hint $natural)", completedByScan);
check(completedByScan.plan === "COLLSCAN" && completedByScan.keys === 0 && completedByScan.docs === 1000000,
  "a varredura lê 1.000.000 de documentos e nenhuma chave");

print("\n== 2. Índice parcial: só os documentos ativos ganham chave ==");
orders.createIndex({ status: 1 }, { name: "pi_status_active", partialFilterExpression: { status: "active" } });

const keys = keysPerIndex(orders);
const sizes = orders.stats().indexSizes;
print(`    pi_status_full     chaves=${keys.pi_status_full}  bytes=${sizes.pi_status_full}`);
print(`    pi_status_active   chaves=${keys.pi_status_active}  bytes=${sizes.pi_status_active}`);
check(keys.pi_status_full === 1000000 && keys.pi_status_active === 10000, "cheio: 1.000.000 de chaves; parcial: 10.000");
check(sizes.pi_status_active * 20 < sizes.pi_status_full, "o parcial é mais de 20 vezes menor que o cheio");

print("\n== 3. Só com o parcial ==");
orders.dropIndex("pi_status_full");

const activeByPartial = run(orders.find({ status: "active" }));
show("status = 'active'", activeByPartial);
check(activeByPartial.plan === "FETCH ← IXSCAN(pi_status_active)", "ativos: busca pelo índice parcial");
check(activeByPartial.keys === activeByFull.keys && activeByPartial.docs === activeByFull.docs,
  "mesmas 10.000 chaves e 10.000 documentos examinados que pelo índice cheio");

const completedByPartial = run(orders.find({ status: "completed" }));
show("status = 'completed'", completedByPartial);
check(completedByPartial.plan === "COLLSCAN", "concluídos: COLLSCAN (não há chave para eles no índice)");

const twoStatuses = run(orders.find({ status: { $in: ["active", "cancelled"] } }));
show("status in ['active', 'cancelled']", twoStatuses);
check(twoStatuses.plan === "COLLSCAN", "o filtro pede mais do que o índice guarda: COLLSCAN");

print("\n== 4. Armadilha: hint no índice parcial devolve resultado incompleto ==");
const total = orders.countDocuments({});
const hinted = orders.find({}).hint("pi_status_active").itcount();
print(`    find({}) sem hint: ${total} documentos; com hint no parcial: ${hinted}`);
check(total === 1000000 && hinted === 10000, "com hint, find({}) devolve só os 10.000 que estão no índice, sem erro");

const completedHinted = orders.find({ status: "completed" }).hint("pi_status_active").itcount();
print(`    find({ status: 'completed' }) com hint no parcial: ${completedHinted} documentos`);
check(completedHinted === 0, "com hint, a busca pelos 990.000 concluídos devolve zero");

orders.dropIndex("pi_status_active");
