// Apoio dos exemplos desta pasta (não roda sozinho; cada exemplo carrega com load()).
//
//   check(ok, msg)        conferência: mostra "✔ msg" ou aborta o arquivo com erro
//   chain(plan)           resume um plano: "FETCH <- IXSCAN(f1_1)"
//   run(coll, query, o)   roda find(query) com explain("executionStats") e devolve o resumo
//                         { plan, rejected, returned, keys, docs }; o.hint, o.sort, o.limit, o.projection
//   show(label, r)        imprime o resumo numa linha
//   serverMs(coll, q, o)  roda a consulta 3 vezes e devolve a mediana do tempo medido pelo servidor
//                         (executionStats.executionTimeMillis), em ms
//   medianMs(fn)          executa fn 3 vezes e devolve a mediana do tempo de relógio, em ms
//   ordersDoc(g)          documento de wi_orders com _id = g (exemplos 04 e 05)
//   buildOrders()         recria wi_orders_base (500.000 documentos) e wi_orders_new (300.000)
//   resetOrders(indexes)  recria wi_orders a partir da base, com os índices pedidos
//   insertNewOrders(n)    insere em wi_orders o lote n (0, 1 ou 2) de 100.000 documentos novos
//                         e devolve o tempo, em ms

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const chain = (plan) => {
  if (!plan) return "";
  const self = plan.stage + (plan.indexName ? "(" + plan.indexName + ")" : "");
  const below = plan.inputStages ? plan.inputStages.map(chain).join(" + ") : chain(plan.inputStage);
  return below ? self + " <- " + below : self;
};

const explainOf = (coll, query, options = {}) => {
  let cursor = coll.find(query, options.projection);
  if (options.sort) cursor = cursor.sort(options.sort);
  if (options.limit) cursor = cursor.limit(options.limit);
  if (options.hint) cursor = cursor.hint(options.hint);
  return cursor.explain("executionStats");
};

const run = (coll, query, options = {}) => {
  const explained = explainOf(coll, query, options);
  return {
    plan: chain(explained.queryPlanner.winningPlan),
    rejected: explained.queryPlanner.rejectedPlans.map(chain),
    returned: explained.executionStats.nReturned,
    keys: explained.executionStats.totalKeysExamined,
    docs: explained.executionStats.totalDocsExamined,
  };
};

const show = (label, r) =>
  print(`  ${label}\n    plano: ${r.plan}` + (r.rejected.length ? `   (rejeitado: ${r.rejected.join("; ")})` : "") +
        `\n    devolvidos: ${r.returned} | chaves de índice examinadas: ${r.keys} | documentos examinados: ${r.docs}`);

const serverMs = (coll, query, options = {}) =>
  [1, 2, 3].map(() => explainOf(coll, query, options).executionStats.executionTimeMillis).sort((a, b) => a - b)[1];

const medianMs = (fn) => {
  const times = [];
  for (let i = 0; i < 3; i++) { const started = Date.now(); fn(); times.push(Date.now() - started); }
  return times.sort((a, b) => a - b)[1];
};

// Documentos de wi_orders: sete campos filtráveis, com valores espalhados por
// fórmula (multiplicar o _id por um primo e tirar o resto), para que os
// inserts caiam em pontos diferentes de cada índice, como numa carga real.
// Os divisores não têm fator comum entre si, para um campo não determinar o outro.
const STATUSES = ["new", "paid", "paid", "paid", "packed", "shipped", "shipped",
                  "delivered", "delivered", "delivered", "canceled"];
const ordersDoc = (g) => ({
  _id: g,
  customer_id: (g * 7919) % 20000,
  seller_id: (g * 104729) % 1999,
  product_id: (g * 1299709) % 4999,
  region: (g * 31) % 27,
  channel: (g * 17) % 7,
  status: STATUSES[g % 11],
  created_on: new Date(Date.UTC(2026, 0, 1 + (g * 37) % 361)),
  total: ((g * 7907) % 99991) / 100,
});

// wi_orders_base (ids 1 a 500.000) e wi_orders_new (ids 500.001 a 800.000) ficam prontas
// para os cenários: cada cenário copia a base para wi_orders dentro do servidor ($out),
// cria os índices e insere lotes de wi_orders_new também dentro do servidor ($merge). Assim o
// tempo medido é o do banco, não o do mongosh montando documentos.
const buildOrders = () => {
  const fill = (coll, first, last) => {
    coll.drop();
    for (let start = first; start <= last; start += 20000) {
      const docs = [];
      for (let g = start; g < Math.min(start + 20000, last + 1); g++) docs.push(ordersDoc(g));
      coll.insertMany(docs, { ordered: false });
    }
  };
  fill(db.wi_orders_base, 1, 500000);
  fill(db.wi_orders_new, 500001, 800000);
};

const resetOrders = (indexes) => {
  db.wi_orders.drop(); // sem o drop, o $out recriaria os índices do cenário anterior
  db.wi_orders_base.aggregate([{ $out: "wi_orders" }]);
  if (indexes.length) db.wi_orders.createIndexes(indexes); // todos os índices numa passada só
};

const insertNewOrders = (batch = 0) => {
  const started = Date.now();
  db.wi_orders_new.aggregate([
    { $match: { _id: { $gt: 500000 + batch * 100000, $lte: 600000 + batch * 100000 } } },
    { $merge: { into: "wi_orders", whenMatched: "fail", whenNotMatched: "insert" } },
  ]);
  return Date.now() - started;
};
