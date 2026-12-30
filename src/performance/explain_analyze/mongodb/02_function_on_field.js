// EXPLAIN ANALYZE · MongoDB · 02: a mesma pergunta, com o campo nu e dentro de expressão (Experimento 1)
//
// O MongoDB não estima linhas, então não existe "estimativa certa e
// errada" para comparar. O que sobra do experimento é a outra metade: com
// o campo nu, a query usa o índice de g e lê só o que devolve; com o campo
// dentro de uma expressão ($expr com $floor), o índice fica fora de
// alcance e a coleção inteira é lida.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain_analyze/mongodb/02_function_on_field.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const summary = (stats) => `nReturned ${stats.nReturned}, totalKeysExamined ${stats.totalKeysExamined}, ` +
  `totalDocsExamined ${stats.totalDocsExamined}, executionTimeMillis ${stats.executionTimeMillis}`;

print("[1] find({ g: { $gte: 30, $lt: 40 } })");
let explained = db.grades.find({ g: { $gte: 30, $lt: 40 } }).explain("executionStats");
print("    " + summary(explained.executionStats));
check(explained.executionStats.nReturned === 999710 && explained.executionStats.totalKeysExamined === 999710
  && explained.executionStats.totalDocsExamined === 999710,
  "campo nu: IXSCAN em g, 999710 chaves e 999710 documentos lidos para 999710 devolvidos");

print("[2] find({ $expr: { $eq: [{ $floor: { $divide: ['$g', 10] } }, 3] } })");
explained = db.grades.find({ $expr: { $eq: [{ $floor: { $divide: ["$g", 10] } }, 3] } }).explain("executionStats");
print("    " + summary(explained.executionStats));
check(explained.queryPlanner.winningPlan.stage === "COLLSCAN", "campo dentro de expressão: COLLSCAN");
check(explained.executionStats.nReturned === 999710 && explained.executionStats.totalDocsExamined === 10000000,
  "os mesmos 999710 devolvidos, agora lendo os 10000000 documentos");
