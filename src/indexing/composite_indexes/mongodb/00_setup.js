// Índices compostos · MongoDB · 00: carga de ci_orders
//
// ci_orders  1.100.000 pedidos.
//   _id 1 a 1.000.000: 20.000 clientes (customer_id 0 a 19.999) com 50 pedidos cada,
//                      espalhados pela coleção: 30 paid, 10 shipped, 5 pending, 5 canceled.
//   _id acima disso:   100.000 pedidos a mais do cliente 0 (60% paid), o "cliente grande" que os
//                      exemplos usam quando o trecho lido do índice precisa ser grande.
//   created_at:        um minuto qualquer de 2026, sem relação com cliente ou status.
//   total:             0,00 a 999,90.
//
// Os valores saem de fórmulas sobre o _id, para os três bancos terem as mesmas contagens.
// Os exemplos seguintes criam e removem os próprios índices.
//
// Rodar: tools/run src/indexing/composite_indexes/mongodb/00_setup.js

load("src/indexing/composite_indexes/mongodb/_helpers.js");

const STATUSES = ["paid", "paid", "paid", "paid", "paid", "paid", "shipped", "shipped", "pending", "canceled"];
const START = Date.UTC(2026, 0, 1);

db.ci_orders.drop();
for (let first = 1; first <= 1100000; first += 20000) {
  const docs = [];
  for (let g = first; g < first + 20000; g++) {
    docs.push({
      _id: g,
      customer_id: g > 1000000 ? 0 : g % 20000,
      status: STATUSES[g > 1000000 ? g % 10 : Math.floor(g / 20000) % 10],
      total: ((g * 7907) % 99991) / 100,
      created_at: new Date(START + ((g * 7919) % 525600) * 60000),
    });
  }
  db.ci_orders.insertMany(docs, { ordered: false });
}

print("== pedidos do cliente 42, por status ==");
db.ci_orders.aggregate([{ $match: { customer_id: 42 } }, { $group: { _id: "$status", orders: { $sum: 1 } } }, { $sort: { orders: -1, _id: 1 } }])
  .forEach((row) => print(`  ${row._id}: ${row.orders}`));
check(db.ci_orders.countDocuments({ customer_id: 42, status: "paid" }) === 30, "cliente 42: 50 pedidos, 30 deles paid");
check(db.ci_orders.countDocuments({ customer_id: 0 }) === 100050, "cliente 0: 100.050 pedidos");
