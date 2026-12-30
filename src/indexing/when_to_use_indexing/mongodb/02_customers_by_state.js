// Quando usar índice · MongoDB · 02: seletividade manda (clientes por estado)
//
// wi_customers tem 1.000.000 de clientes e um índice em state. Quase todos
// estão na Califórnia. Para 'TX' (3 documentos) e 'FL' (1 documento) o índice
// resolve a busca examinando 3 e 1 chaves. Para 'CA' (a coleção inteira) o
// MongoDB usa o índice do mesmo jeito: examina 999.996 chaves e depois busca
// os 999.996 documentos, um a um.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/when_to_use_indexing/mongodb/02_customers_by_state.js

load("src/indexing/when_to_use_indexing/mongodb/_helpers.js");

print("== 1. antes de criar (ou julgar) um índice: a distribuição real dos valores ==");
db.wi_customers.aggregate([{ $group: { _id: "$state", docs: { $sum: 1 } } }, { $sort: { docs: -1 } }])
  .forEach((row) => print(`  ${row._id}: ${row.docs}`));

print("== 2. state = 'TX': 3 documentos ==");
const texas = run(db.wi_customers, { state: "TX" });
show('find({ state: "TX" })', texas);
check(texas.plan === "FETCH <- IXSCAN(state_1)" && texas.keys === 3 && texas.docs === 3,
      "TX: 3 chaves e 3 documentos examinados");

print("== 3. state = 'FL': 1 documento, com e sem o índice ==");
const florida = run(db.wi_customers, { state: "FL" });
show('find({ state: "FL" })', florida);
const floridaScan = run(db.wi_customers, { state: "FL" }, { hint: { $natural: 1 } });
show('find({ state: "FL" }).hint({ $natural: 1 })   (varredura forçada)', floridaScan);
check(florida.keys === 1 && florida.docs === 1 && floridaScan.docs === 1000000,
      "FL: 1 documento examinado pelo índice; 1.000.000 na varredura");
print(`    tempo no servidor: pelo índice ${serverMs(db.wi_customers, { state: "FL" })} ms | ` +
      `varredura ${serverMs(db.wi_customers, { state: "FL" }, { hint: { $natural: 1 } })} ms`);

print("== 4. state = 'CA': 999.996 de 1.000.000 ==");
const california = run(db.wi_customers, { state: "CA" });
show('find({ state: "CA" })', california);
check(california.plan === "FETCH <- IXSCAN(state_1)" && california.keys === 999996 && california.docs === 999996,
      "CA: o índice é usado mesmo assim: 999.996 chaves e 999.996 documentos examinados");
const californiaScan = run(db.wi_customers, { state: "CA" }, { hint: { $natural: 1 } });
show('find({ state: "CA" }).hint({ $natural: 1 })   (varredura forçada)', californiaScan);
check(californiaScan.keys === 0 && californiaScan.docs === 1000000,
      "a varredura lê os mesmos documentos sem passar por nenhuma chave de índice");
print(`    tempo no servidor: pelo índice ${serverMs(db.wi_customers, { state: "CA" })} ms | ` +
      `varredura ${serverMs(db.wi_customers, { state: "CA" }, { hint: { $natural: 1 } })} ms`);
print("    (mediana de 3 execuções, com a coleção em cache; varia de máquina para máquina)");

print("== 5. o preço: o índice guarda 1.000.000 de chaves para servir 4 documentos ==");
const stats = db.wi_customers.stats();
print(`  coleção: ${(stats.storageSize / 1024 / 1024).toFixed(1)} MB em disco | índice state_1: ` +
      `${(stats.indexSizes.state_1 / 1024 / 1024).toFixed(1)} MB em disco`);
check(db.wi_customers.validate().keysPerIndex.state_1 === 1000000,
      "state_1 tem 1.000.000 de chaves, mantidas em toda escrita");
