// Apoio dos exemplos desta pasta (não roda sozinho; cada exemplo carrega com load()).
//
//   check(ok, msg)        conferência: mostra "✔ msg" ou aborta o arquivo com erro
//   chain(plan)           resume um plano: "LIMIT <- FETCH <- IXSCAN(nome_do_indice)"
//   run(coll, query, o)   roda find(query) com explain("executionStats") e devolve o resumo
//                         { plan, returned, keys, docs, bounds }; o.hint, o.sort, o.limit, o.projection
//   show(label, r)        imprime o resumo
//   dropIndexes(coll)     remove todos os índices da coleção, menos o de _id

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const chain = (plan) => {
  if (!plan) return "";
  const self = plan.stage + (plan.indexName ? "(" + plan.indexName + ")" : "");
  const below = plan.inputStages ? plan.inputStages.map(chain).join(" + ") : chain(plan.inputStage);
  return below ? self + " <- " + below : self;
};

const findStage = (plan, stage) => {
  if (!plan) return null;
  if (plan.stage === stage) return plan;
  for (const child of plan.inputStages || [plan.inputStage]) {
    const found = findStage(child, stage);
    if (found) return found;
  }
  return null;
};

const run = (coll, query, options = {}) => {
  let cursor = coll.find(query, options.projection);
  if (options.sort) cursor = cursor.sort(options.sort);
  if (options.limit) cursor = cursor.limit(options.limit);
  if (options.hint) cursor = cursor.hint(options.hint);
  const explained = cursor.explain("executionStats");
  const scan = findStage(explained.queryPlanner.winningPlan, "IXSCAN");
  return {
    plan: chain(explained.queryPlanner.winningPlan),
    returned: explained.executionStats.nReturned,
    keys: explained.executionStats.totalKeysExamined,
    docs: explained.executionStats.totalDocsExamined,
    bounds: scan ? scan.indexBounds : null,
  };
};

const show = (label, r) =>
  print(`  ${label}\n    plano: ${r.plan}\n    devolvidos: ${r.returned} | chaves de índice examinadas: ${r.keys} | documentos examinados: ${r.docs}`);

const dropIndexes = (coll) => coll.getIndexes().filter((index) => index.name !== "_id_").forEach((index) => coll.dropIndex(index.name));
