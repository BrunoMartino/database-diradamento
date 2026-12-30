// EXPLAIN ANALYZE · MongoDB · 01: explain("executionStats")
//
// explain("executionStats") executa a query e devolve o plano com o que
// aconteceu. Não existe estimado para comparar (o MongoDB não estima
// linhas): a comparação que importa é entre o que foi lido e o que foi
// devolvido.
//   nReturned             documentos devolvidos
//   totalKeysExamined     chaves de índice lidas
//   totalDocsExamined     documentos lidos
//   executionTimeMillis   tempo total, em ms
// Cada estágio traz os próprios nReturned e executionTimeMillisEstimate.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain_analyze/mongodb/01_execution_stats.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const summary = (stats) => `nReturned ${stats.nReturned}, totalKeysExamined ${stats.totalKeysExamined}, ` +
  `totalDocsExamined ${stats.totalDocsExamined}, executionTimeMillis ${stats.executionTimeMillis}`;

print("[1] faixa de 100 mil documentos pelo índice de _id");
let stats = db.grades.find({ _id: { $gte: 5000000, $lte: 5100000 } }).explain("executionStats").executionStats;
print("    " + summary(stats));
const fetch = stats.executionStages;
print(`    estágios: ${fetch.inputStage.stage} (nReturned ${fetch.inputStage.nReturned}) → ${fetch.stage} (nReturned ${fetch.nReturned})`);
check(stats.nReturned === 100001 && stats.totalKeysExamined === 100001 && stats.totalDocsExamined === 100001,
  "leu exatamente o que devolveu: 100001 chaves, 100001 documentos, 100001 devolvidos");

print("[2] a coleção inteira");
stats = db.grades.find({}).explain("executionStats").executionStats;
print("    " + summary(stats));
check(stats.executionStages.stage === "COLLSCAN" && stats.totalDocsExamined === 10000000 && stats.totalKeysExamined === 0,
  "COLLSCAN: 10000000 documentos lidos, nenhuma chave de índice");

print("[3] explain('queryPlanner') não executa");
const planOnly = db.grades.find({}).explain("queryPlanner");
check(planOnly.executionStats === undefined, "sem executionStats: o modo queryPlanner só planeja");
