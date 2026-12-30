// Quando usar índice · MongoDB · 05: um índice composto contra sete índices simples
//
// Mede a regra "um índice composto é sempre melhor que 7 índices simples" na
// consulta para a qual o composto foi desenhado:
//
//   db.wi_orders.find({ seller_id: 77, status: "paid" }).sort({ created_on: -1 }).limit(20)
//
// Cenário A: um índice simples em cada um dos 7 campos filtráveis.
// Cenário B: um índice composto { seller_id: 1, status: 1, created_on: 1 }.
// Compara tamanho, custo de escrita (insert de 100.000 documentos) e o plano.
// No fim, o limite da regra: uma consulta fora do prefixo do composto.
//
// Rodar: tools/run src/indexing/when_to_use_indexing/mongodb/05_compound_vs_singles.js

load("src/indexing/when_to_use_indexing/mongodb/_helpers.js");

const FIELDS = ["customer_id", "seller_id", "product_id", "created_on", "region", "status", "channel"];
const hot = () => run(db.wi_orders, { seller_id: 77, status: "paid" }, { sort: { created_on: -1 }, limit: 20 });
const secondaryMb = () => {
  const sizes = db.wi_orders.stats().indexSizes;
  return Object.keys(sizes).filter((name) => name !== "_id_").reduce((sum, name) => sum + sizes[name], 0) / 1024 / 1024;
};
const secondaryKeys = () => {
  const keys = db.wi_orders.validate().keysPerIndex;
  return Object.keys(keys).filter((name) => name !== "_id_").reduce((sum, name) => sum + keys[name], 0);
};
buildOrders();

print("== A. sete índices simples ==");
resetOrders(FIELDS.map((field) => ({ [field]: 1 })));
const insertA = insertNewOrders();
const sizeA = secondaryMb();
const keysA = secondaryKeys();
const hotA = hot();
show("consulta quente", hotA);
const sellerOrders = db.wi_orders.countDocuments({ seller_id: 77 });
check(/SORT/.test(hotA.plan) && hotA.docs === sellerOrders,
      `A: acha os ${sellerOrders} pedidos do vendedor por um índice simples, filtra o status no documento e ordena em memória`);
const otherA = run(db.wi_orders, { product_id: 1234 });
show("fora do desenho do composto: find({ product_id: 1234 })", otherA);

print("== B. um índice composto { seller_id: 1, status: 1, created_on: 1 } ==");
resetOrders([{ seller_id: 1, status: 1, created_on: 1 }]);
const insertB = insertNewOrders();
const sizeB = secondaryMb();
const keysB = secondaryKeys();
const hotB = hot();
show("consulta quente", hotB);
check(!/SORT/.test(hotB.plan) && hotB.keys === 20 && hotB.docs === 20,
      "B: 20 chaves e 20 documentos examinados, já na ordem pedida, sem ordenar");
const otherB = run(db.wi_orders, { product_id: 1234 });
show("fora do desenho do composto: find({ product_id: 1234 })", otherB);

print("== comparação ==");
print(`  A: 7 simples   índices: ${sizeA.toFixed(1)} MB | insert de 100.000: ${insertA} ms | consulta quente: ${hotA.keys} chaves, ${hotA.docs} documentos`);
print(`  B: 1 composto  índices: ${sizeB.toFixed(1)} MB | insert de 100.000: ${insertB} ms | consulta quente: ${hotB.keys} chaves, ${hotB.docs} documentos`);
print("  (insert: uma execução, varia com a carga da máquina; o tamanho em disco varia alguns MB entre execuções)");
check(keysA === 7 * 600000 && keysB === 600000,
      "os 7 simples guardam 4.200.000 chaves; o composto, 600.000");
check(hotA.docs >= 10 * hotB.docs, "a consulta quente examina pelo menos 10 vezes mais documentos com os 7 simples");
check(otherA.docs === otherA.returned && otherB.plan === "COLLSCAN" && otherB.docs === 600000,
      `o limite da regra: fora do prefixo do composto sobra a varredura (600.000 documentos); o índice simples do campo examinava ${otherA.docs}`);
