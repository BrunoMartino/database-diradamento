// Índices parciais · MongoDB · apoio (não roda sozinho)
//
// Carregado no topo dos exemplos da pasta com
//   load("src/indexing/partial_indexes/mongodb/_helpers.js")
// Traz a conferência e funções curtas para ler o explain e os contadores
// de cada índice.

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

// Estágios do plano vencedor, da raiz para a folha: "FETCH ← IXSCAN(pi_status_active)".
const stagesOf = (plan) => {
  const stages = [];
  for (let stage = plan; stage; stage = stage.inputStage) {
    stages.push(stage.stage + (stage.indexName ? `(${stage.indexName})` : ""));
  }
  return stages.join(" ← ");
};

// Executa a consulta com explain e resume: plano, documentos devolvidos,
// chaves de índice examinadas, documentos examinados e tempo no servidor
// (o tempo varia com a máquina; as conferências não dependem dele).
const run = (cursor) => {
  const explain = cursor.explain("executionStats");
  const stats = explain.executionStats;
  return {
    plan: stagesOf(explain.queryPlanner.winningPlan),
    returned: stats.nReturned,
    keys: stats.totalKeysExamined,
    docs: stats.totalDocsExamined,
    millis: stats.executionTimeMillis,
  };
};

const show = (label, r) =>
  print(`${label}\n    ${r.plan}   devolvidos=${r.returned} chaves=${r.keys} documentos=${r.docs} (${r.millis} ms)`);

// Chaves que existem em cada índice da coleção (validate percorre os índices).
const keysPerIndex = (collection) => collection.validate().keysPerIndex;

// Quantas chaves o servidor inseriu e removeu em um índice desde que ele foi
// criado (contadores do WiredTiger, por índice).
const indexWrites = (collection, indexName) => {
  const cursor = collection.stats({ indexDetails: true }).indexDetails[indexName].cursor;
  return { inserted: cursor["insert calls"], removed: cursor["remove calls"] };
};
