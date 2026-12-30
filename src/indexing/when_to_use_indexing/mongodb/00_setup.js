// Quando usar índice · MongoDB · 00: carga das coleções dos exemplos 01 e 02
//
// wi_t          1.000.000 de documentos, campos f1 e f2, um índice em cada um.
//               f1: o valor 0 ocupa 75% da coleção; 1 a 5 ocupam 5% cada; 99 aparece em 3 documentos.
//               f2: 20 valores, 5% cada, independentes de f1.
// wi_customers  1.000.000 de clientes com índice em state:
//               999.996 na Califórnia (CA), 3 no Texas (TX), 1 na Flórida (FL).
//
// Os valores saem de fórmulas sobre o _id, para os três bancos terem as mesmas contagens.
//
// Rodar: tools/run src/indexing/when_to_use_indexing/mongodb/00_setup.js

load("src/indexing/when_to_use_indexing/mongodb/_helpers.js");

const TOTAL = 1000000, BATCH = 20000;
const rare = new Set([250000, 500000, 750000]);

db.wi_t.drop();
for (let start = 1; start <= TOTAL; start += BATCH) {
  const docs = [];
  for (let g = start; g < start + BATCH; g++) {
    docs.push({
      _id: g,
      f1: rare.has(g) ? 99 : (g % 4 < 3 ? 0 : Math.floor(g / 4) % 5 + 1),
      f2: Math.floor(g / 20) % 20,
      payload: "x".repeat(60),
    });
  }
  db.wi_t.insertMany(docs, { ordered: false });
}
db.wi_t.createIndex({ f1: 1 });
db.wi_t.createIndex({ f2: 1 });

db.wi_customers.drop();
for (let start = 1; start <= TOTAL; start += BATCH) {
  const docs = [];
  for (let g = start; g < start + BATCH; g++) {
    docs.push({ _id: g, name: "customer " + g, state: rare.has(g) ? "TX" : (g === 999999 ? "FL" : "CA") });
  }
  db.wi_customers.insertMany(docs, { ordered: false });
}
db.wi_customers.createIndex({ state: 1 });

print("== distribuição de f1 em wi_t ==");
db.wi_t.aggregate([{ $group: { _id: "$f1", docs: { $sum: 1 } } }, { $sort: { _id: 1 } }])
  .forEach((row) => print(`  f1 = ${String(row._id).padStart(2)}: ${row.docs}`));

check(db.wi_t.countDocuments({ f1: 1, f2: 4 }) === 2500,
      "f1 = 1 (50.000 documentos) e f2 = 4 (50.000 documentos) juntos sobram 2.500");
check(db.wi_customers.countDocuments({ state: { $ne: "CA" } }) === 4,
      "wi_customers: 999.996 em CA, 3 em TX, 1 em FL");
