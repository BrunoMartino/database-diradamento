// Indexação no MongoDB · 00: carga dos dados usados pelos exemplos seguintes
//
// Cria a coleção mi_orders com 500 mil pedidos e nenhum índice além do de
// _id. Os valores saem de fórmulas sobre o número do pedido, para a carga
// ser a mesma em toda execução. Os exemplos 01 a 03 e 06 pressupõem esta
// coleção e criam (e recriam) os índices de que precisam.
//
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/00_setup.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

const TOTAL = 500000;
const BATCH = 10000;
const REGIONS = ["north", "south", "east", "west", "center"];
const CHANNELS = ["web", "app", "store", "phone"];
const START = new Date("2026-01-01T00:00:00Z").getTime();

// Distribuição de status: 1% pending, 4% cancelled, 20% shipped, 75% paid.
const statusOf = (i) => {
  const r = i % 100;
  return r === 0 ? "pending" : r < 5 ? "cancelled" : r < 25 ? "shipped" : "paid";
};

const orderOf = (i) => ({
  _id: i + 1,
  // 20 mil clientes, 25 pedidos cada. O segundo termo desloca a sequência a
  // cada 20 mil pedidos, para os pedidos de um cliente não repetirem os
  // mesmos valores nos outros campos.
  customer_id: (i * 7919 + 37 * Math.floor(i / 20000)) % 20000,
  seller_id: (i * 31) % 2000,                // 2 mil vendedores
  product_id: (i * 17) % 5000,               // 5 mil produtos
  region: REGIONS[(i * 3) % 5],              // 5 valores
  channel: CHANNELS[Math.floor(i / 5) % 4],  // 4 valores
  status: statusOf(i),                       // 4 valores, um deles domina
  created_at: new Date(START + i * 60000),   // um pedido por minuto
  total: ((i * 37) % 100000) / 100,
  note: "order " + (i + 1),
});

db.mi_orders.drop();
print(`== carregando ${TOTAL} pedidos em mi_orders ==`);
const started = Date.now();
for (let first = 0; first < TOTAL; first += BATCH) {
  db.mi_orders.insertMany([...Array(BATCH)].map((_, k) => orderOf(first + k)), { ordered: false });
}
print(`    carga em ${((Date.now() - started) / 1000).toFixed(1)}s`);

check(db.mi_orders.countDocuments({}) === TOTAL, `${TOTAL} documentos em mi_orders`);
check(db.mi_orders.countDocuments({ customer_id: 4242 }) === 25, "o cliente 4242 tem 25 pedidos");
check(db.mi_orders.countDocuments({ status: "pending" }) === TOTAL / 100, "1% dos pedidos está pending");
check(db.mi_orders.countDocuments({ status: "paid" }) === TOTAL * 0.75, "75% dos pedidos estão paid");
check(db.mi_orders.getIndexes().length === 1, "só existe o índice de _id");
