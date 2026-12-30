// EXPLAIN · MongoDB · 03: contagem estimada no lugar da exata
//
// O MongoDB não tem o "rows estimado" por query. O atalho existe só para a
// coleção inteira: estimatedDocumentCount() lê o contador dos metadados,
// sem tocar em documento. countDocuments() conta de verdade. Com filtro
// num campo indexado, a contagem exata ainda pode sair só do índice
// (COUNT_SCAN), sem buscar documento.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain/mongodb/03_count_estimate.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const timed = (fn) => { const started = Date.now(); const value = fn(); return { value, ms: Date.now() - started }; };

print("[1] coleção inteira: exato x estimado");
const exact = timed(() => db.grades.countDocuments({}));
const estimated = timed(() => db.grades.estimatedDocumentCount());
print(`    countDocuments({}):        ${exact.value} em ${exact.ms} ms`);
print(`    estimatedDocumentCount():  ${estimated.value} em ${estimated.ms} ms`);
check(exact.value === 10000000 && estimated.value === 10000000, "os dois devolvem 10000000 (o contador dos metadados está em dia)");

const scan = db.grades.explain("executionStats").aggregate([{ $match: {} }, { $group: { _id: null, n: { $sum: 1 } } }]);
const scanStats = scan.executionStats || scan.stages[0].$cursor.executionStats;
print(`    countDocuments({}) examinou ${scanStats.totalDocsExamined} documentos`);
check(scanStats.totalDocsExamined === 10000000, "a contagem exata passa pelos 10 milhões de documentos");

print("[2] com filtro em campo indexado: a contagem sai do índice");
const counted = db.grades.explain("executionStats").count({ g: { $gte: 90 } });
const countStage = counted.executionStats.executionStages;
print(`    estágios: ${countStage.inputStage.stage} → ${countStage.stage}`);
print(`    chaves examinadas: ${counted.executionStats.totalKeysExamined}, documentos examinados: ${counted.executionStats.totalDocsExamined}`);
check(countStage.inputStage.stage === "COUNT_SCAN" && counted.executionStats.totalDocsExamined === 0,
  "COUNT_SCAN: conta as chaves do índice de g, nenhum documento lido");
