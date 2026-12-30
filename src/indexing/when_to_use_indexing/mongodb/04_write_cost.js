// Quando usar índice · MongoDB · 04: quanto cada índice custa na escrita, e o que ele devolve na leitura
//
// Mede a regra "todo índice custa na escrita, mas é ínfimo comparado ao custo
// de leitura". wi_orders começa com 500.000 documentos e recebe três lotes de
// 100.000, com 0, 1, 3 e 7 índices secundários (o índice de _id existe
// sempre). O tempo é a mediana dos três lotes. A inserção roda dentro do
// servidor ($merge), para medir o banco e não o mongosh.
// Depois, a leitura: buscar os pedidos de um cliente com e sem o índice.
//
// Inserções por índice (contador do WiredTiger) não dependem da carga da
// máquina; o tempo depende, e está aqui para dar ordem de grandeza.
//
// Rodar: tools/run src/indexing/when_to_use_indexing/mongodb/04_write_cost.js

load("src/indexing/when_to_use_indexing/mongodb/_helpers.js");

const FIELDS = ["customer_id", "seller_id", "product_id", "created_on", "region", "status", "channel"];
buildOrders();

print("== 1. inserts de 100.000 documentos numa coleção de 500.000, com 0, 1, 3 e 7 índices secundários ==");
const results = [];
for (const count of [0, 1, 3, 7]) {
  const indexes = FIELDS.slice(0, count).map((field) => ({ [field]: 1 }));
  resetOrders(indexes);
  // Inserções que o WiredTiger fez em cada índice secundário, contadas antes e depois dos
  // lotes: a diferença é o trabalho dos inserts (a construção do índice fica de fora).
  const secondaryInserts = () => Object.entries(db.wi_orders.stats({ indexDetails: true }).indexDetails)
    .filter(([name]) => name !== "_id_")
    .reduce((sum, [, detail]) => sum + detail.cursor["insert calls"], 0);
  const insertsBefore = secondaryInserts();
  const times = [0, 1, 2].map((batch) => insertNewOrders(batch));
  const indexInserts = secondaryInserts() - insertsBefore;
  const stats = db.wi_orders.stats();
  const secondaryBytes = Object.entries(stats.indexSizes)
    .filter(([name]) => name !== "_id_")
    .reduce((sum, [, bytes]) => sum + bytes, 0);
  results.push({ count, ms: times.sort((a, b) => a - b)[1], indexInserts, mb: secondaryBytes / 1024 / 1024 });
}
print("  índices | insert (ms) | vezes mais lento | µs a mais por documento | inserções em índice secundário | índices secundários (MB)");
results.forEach((r) => print(
  `  ${String(r.count).padStart(7)} | ${String(r.ms).padStart(11)} | ${(r.ms / results[0].ms).toFixed(1).padStart(16)} | ` +
  `${((r.ms - results[0].ms) * 1000 / 100000).toFixed(1).padStart(23)} | ${String(r.indexInserts).padStart(30)} | ${r.mb.toFixed(1).padStart(24)}`));
print("  (tempo: mediana dos 3 lotes; varia com a carga da máquina. Inserções: soma dos 3 lotes)");
check(results.every((r) => r.indexInserts === r.count * 300000),
      "cada documento inserido custa uma inserção a mais por índice secundário: 300.000 por índice nos 3 lotes");

print("== 2. o que o índice devolve: pedidos de um cliente (40 documentos de 800.000) ==");
// A coleção está com os 7 índices do último cenário.
const byIndex = run(db.wi_orders, { customer_id: 4242 });
show("find({ customer_id: 4242 })", byIndex);
const byScan = run(db.wi_orders, { customer_id: 4242 }, { hint: { $natural: 1 } });
show("find({ customer_id: 4242 }).hint({ $natural: 1 })   (sem o índice)", byScan);
print(`    tempo no servidor: pelo índice ${serverMs(db.wi_orders, { customer_id: 4242 })} ms | ` +
      `varredura ${serverMs(db.wi_orders, { customer_id: 4242 }, { hint: { $natural: 1 } })} ms (mediana de 3)`);
check(byIndex.docs === 40 && byScan.docs === 800000,
      "com o índice, 40 documentos examinados; sem ele, 800.000");
