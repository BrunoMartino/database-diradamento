// Índices parciais · MongoDB · 00: carga
//
// Cria pi_orders com 1.000.000 de pedidos. Os 10.000 mais recentes (1%)
// estão "active"; os outros 990.000 estão "completed". É a coleção que os
// exemplos 01 e 02 pressupõem. Os valores saem de fórmulas sobre o _id,
// para PostgreSQL, MySQL e MongoDB terem exatamente os mesmos pedidos.
//
// Rodar: tools/run src/indexing/partial_indexes/mongodb/00_setup.js

load("src/indexing/partial_indexes/mongodb/_helpers.js");

db.pi_orders.drop();

const START = Date.UTC(2026, 0, 1);
const BATCH = 50000;
for (let first = 1; first <= 1000000; first += BATCH) {
  const batch = [];
  for (let g = first; g < first + BATCH; g++) {
    batch.push({
      _id: g,
      customer_id: (g * 7919) % 20000 + 1,            // 20.000 clientes, 50 pedidos cada
      status: g > 990000 ? "active" : "completed",
      total: ((g * 37) % 50000) / 100 + 10,           // de 10,00 a 509,99
      created_at: new Date(START + g * 30000),
    });
  }
  db.pi_orders.insertMany(batch, { ordered: false });
}

printjson(db.pi_orders.aggregate([{ $group: { _id: "$status", orders: { $sum: 1 } } }, { $sort: { _id: 1 } }]).toArray());

check(db.pi_orders.countDocuments({}) === 1000000, "1.000.000 de pedidos carregados");
check(db.pi_orders.countDocuments({ status: "active" }) === 10000, "10.000 ativos (1%); o resto está concluído");
