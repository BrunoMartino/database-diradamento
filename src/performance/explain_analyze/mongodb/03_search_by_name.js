// EXPLAIN ANALYZE · MongoDB · 03: busca por nome, sem e com índice (Experimento 2)
//
// Sem índice em name: COLLSCAN, 10 milhões de documentos lidos para
// devolver um. totalDocsExamined muito acima de nReturned é a assinatura
// de índice faltando (o "Rows Removed by Filter" do PostgreSQL). Com
// índice: 1 chave, 1 documento.
//
// O índice de teste é criado e apagado no fim; a construção leva algumas
// dezenas de segundos.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain_analyze/mongodb/03_search_by_name.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const summary = (stats) => `nReturned ${stats.nReturned}, totalKeysExamined ${stats.totalKeysExamined}, ` +
  `totalDocsExamined ${stats.totalDocsExamined}, executionTimeMillis ${stats.executionTimeMillis}`;
const search = () => db.grades.find({ name: "d1524adbbd8eed2bf4" }).explain("executionStats");

try { db.grades.dropIndex("name_1"); } catch (error) { /* não existia: é o esperado */ }

print("[1] sem índice em name");
let explained = search();
print("    " + summary(explained.executionStats));
check(explained.queryPlanner.winningPlan.stage === "COLLSCAN"
  && explained.executionStats.nReturned === 1 && explained.executionStats.totalDocsExamined === 10000000,
  "COLLSCAN: 10000000 documentos lidos para devolver 1");

print("[2] criando o índice só para o teste");
const started = Date.now();
db.grades.createIndex({ name: 1 });
print(`    createIndex({ name: 1 }) em ${((Date.now() - started) / 1000).toFixed(1)} s`);

try {
  print("[3] com índice em name");
  explained = search();
  print("    " + summary(explained.executionStats));
  check(explained.queryPlanner.winningPlan.inputStage.stage === "IXSCAN"
    && explained.executionStats.totalKeysExamined === 1 && explained.executionStats.totalDocsExamined === 1,
    "IXSCAN: 1 chave e 1 documento lidos para devolver 1");
} finally {
  db.grades.dropIndex("name_1");
}
check(db.grades.getIndexes().length === 2, "o índice de teste foi apagado");
