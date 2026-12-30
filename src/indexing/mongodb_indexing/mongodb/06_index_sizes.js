// Indexação no MongoDB · 06: quanto os índices ocupam
//
// stats() devolve o tamanho em disco de cada índice (indexSizes) e a soma
// (totalIndexSize). Três coisas medidas aqui: os índices juntos passam do
// tamanho dos próprios documentos; a compressão de prefixo do WiredTiger
// encolhe índice de campo com poucos valores distintos; e o mesmo índice
// sai menor quando é construído de uma vez do que quando é mantido insert a
// insert.
//
// Pressupõe 00_setup.js (coleção mi_orders, 500 mil pedidos).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/06_index_sizes.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

const orders = db.mi_orders;
const FIELDS = ["customer_id", "seller_id", "product_id", "region", "channel", "status", "created_at"];
// Grava em disco o que ainda está só em memória: os tamanhos de stats() são de arquivo.
const flush = () => db.adminCommand({ fsync: 1 });

print("== 1. sete índices de um campo e um composto, em 500 mil pedidos ==");
orders.dropIndexes();
// createIndexInBulk (em _helpers.js) é o createIndex, refeito se o servidor
// não tiver conseguido carregar as chaves em massa.
FIELDS.forEach((field) => createIndexInBulk(orders, { [field]: 1 }));
createIndexInBulk(orders, { customer_id: 1, status: 1, created_at: 1 });
flush();
let stats = orders.stats();
print(`    documentos: ${kb(stats.size)} sem compressão, ${kb(stats.storageSize)} em disco`);
Object.entries(stats.indexSizes).forEach(([name, bytes]) => print(`    ${name.padEnd(36)} ${kb(bytes).padStart(9)}`));
print(`    ${"totalIndexSize".padEnd(36)} ${kb(stats.totalIndexSize).padStart(9)}`);
const sum = Object.values(stats.indexSizes).reduce((a, b) => a + b, 0);
check(stats.totalIndexSize === sum, "totalIndexSize é a soma de indexSizes, com o _id_ na conta");
check(stats.totalIndexSize > stats.storageSize, "os nove índices juntos ocupam mais disco que os documentos");
check(stats.indexSizes._id_ > stats.indexSizes.created_at_1, "o _id_, que recebeu as chaves insert a insert, é o maior dos índices de um campo");
check(stats.indexSizes["customer_id_1_status_1_created_at_1"] > stats.indexSizes.customer_id_1,
  "o composto de três campos é maior que o índice só do primeiro campo");

print("== 2. poucos valores distintos: a compressão de prefixo encolhe o índice ==");
const withPrefix = { status: stats.indexSizes.status_1, created_at: stats.indexSizes.created_at_1 };
check(withPrefix.status < withPrefix.created_at,
  `status (4 valores): ${kb(withPrefix.status)}; created_at (500 mil valores): ${kb(withPrefix.created_at)}`);
const noPrefix = { storageEngine: { wiredTiger: { configString: "prefix_compression=false" } } };
orders.dropIndex("status_1");
orders.dropIndex("created_at_1");
createIndexInBulk(orders, { status: 1 }, noPrefix);
createIndexInBulk(orders, { created_at: 1 }, noPrefix);
flush();
stats = orders.stats();
print(`    sem compressão de prefixo: status ${kb(stats.indexSizes.status_1)}, created_at ${kb(stats.indexSizes.created_at_1)}`);
check(stats.indexSizes.status_1 > 2 * withPrefix.status,
  `o mesmo índice de status sem a compressão: ${(stats.indexSizes.status_1 / withPrefix.status).toFixed(1)}x maior`);
check(stats.indexSizes.created_at_1 / withPrefix.created_at < stats.indexSizes.status_1 / withPrefix.status,
  `em created_at o ganho é menor (${(stats.indexSizes.created_at_1 / withPrefix.created_at).toFixed(1)}x): chaves vizinhas têm menos prefixo em comum`);
orders.dropIndexes();

print("== 3. construído de uma vez x mantido insert a insert (200 mil pedidos) ==");
const TOTAL = 200000;
const START = new Date("2026-01-01T00:00:00Z").getTime();
const orderOf = (i) => ({
  _id: i + 1,
  customer_id: (i * 7919 + 37 * Math.floor(i / 20000)) % 20000,
  status: ["pending", "paid", "shipped", "cancelled"][i % 4],
  created_at: new Date(START + i * 60000),
});
const fill = (coll) => {
  for (let first = 0; first < TOTAL; first += 10000) coll.insertMany([...Array(10000)].map((_, k) => orderOf(first + k)));
};
const KEYS = ["customer_id", "status", "created_at"];
db.mi_sizes_incremental.drop();
KEYS.forEach((field) => db.mi_sizes_incremental.createIndex({ [field]: 1 })); // índices antes da carga
fill(db.mi_sizes_incremental);
db.mi_sizes_bulk.drop();
fill(db.mi_sizes_bulk);
KEYS.forEach((field) => createIndexInBulk(db.mi_sizes_bulk, { [field]: 1 })); // índices depois da carga
flush();
const incremental = db.mi_sizes_incremental.stats().indexSizes;
const bulk = db.mi_sizes_bulk.stats().indexSizes;
KEYS.forEach((field) => {
  const name = field + "_1";
  print(`    ${name.padEnd(14)} criado depois da carga ${kb(bulk[name]).padStart(8)}   criado antes da carga ${kb(incremental[name]).padStart(8)}   (${(incremental[name] / bulk[name]).toFixed(1)}x)`);
});
const keysIncremental = db.mi_sizes_incremental.validate().keysPerIndex;
const keysBulk = db.mi_sizes_bulk.validate().keysPerIndex;
check(KEYS.every((field) => keysIncremental[field + "_1"] === TOTAL && keysBulk[field + "_1"] === TOTAL),
  "os dois lados têm as mesmas 200.000 chaves por índice");
check(KEYS.every((field) => incremental[field + "_1"] > 1.5 * bulk[field + "_1"]),
  "o índice que recebeu as chaves uma a uma ocupa mais disco que o construído de uma vez");

db.mi_sizes_incremental.dropIndex("customer_id_1");
createIndexInBulk(db.mi_sizes_incremental, { customer_id: 1 });
flush();
const rebuilt = db.mi_sizes_incremental.stats().indexSizes.customer_id_1;
print(`    customer_id_1 removido e recriado na coleção que cresceu por insert: ${kb(rebuilt)}`);
check(rebuilt < 1.1 * bulk.customer_id_1, "recriar o índice devolve o tamanho do construído de uma vez");
