// EXPLAIN ANALYZE · MongoDB · 04: sort, agora medido (Experimento 3)
//
// O estágio SORT do executionStats traz o que o "Sort Method" traz no
// PostgreSQL: usedDisk diz se a ordenação estourou o limite de memória
// (100 MB) e foi para disco, com spills (quantas descargas) e
// spilledBytes. Com limit, o SORT guarda só os N melhores e fica em
// memória. Com índice, não existe SORT.
//
// A ordenação completa dos 10 milhões de documentos leva de meio minuto a
// mais de um minuto.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain_analyze/mongodb/04_sort_measured.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const megabytes = (bytes) => Math.round(bytes / 1024 / 1024) + " MB";

print("[1] find().sort({ name: 1 }): ordena os 10 milhões");
let stats = db.grades.find({}).sort({ name: 1 }).explain("executionStats").executionStats;
let sort = stats.executionStages;
print(`    executionTimeMillis ${stats.executionTimeMillis}; SORT: usedDisk ${sort.usedDisk}, spills ${sort.spills}, ` +
      `spilledBytes ${megabytes(sort.spilledBytes)}, pico de memória ${megabytes(sort.peakTrackedMemBytes)}`);
check(sort.stage === "SORT" && sort.usedDisk === true && sort.spills > 0, "o SORT estourou os 100 MB e foi para disco");
check(sort.peakTrackedMemBytes <= sort.memLimit, "o pico de memória ficou dentro do limite de 100 MB");
check(stats.totalDocsExamined === 10000000 && stats.nReturned === 10000000, "10000000 lidos, 10000000 devolvidos");

print("[2] find().sort({ name: 1 }).limit(10): ainda lê tudo, guarda 10");
stats = db.grades.find({}).sort({ name: 1 }).limit(10).explain("executionStats").executionStats;
sort = stats.executionStages;
print(`    executionTimeMillis ${stats.executionTimeMillis}; SORT: usedDisk ${sort.usedDisk}, ` +
      `totalDataSizeSorted ${sort.totalDataSizeSorted} bytes; totalDocsExamined ${stats.totalDocsExamined}`);
check(sort.usedDisk === false && sort.totalDataSizeSorted < 10000, "top 10 em memória: menos de 10 kB ordenados, nada em disco");
check(stats.totalDocsExamined === 10000000 && stats.nReturned === 10, "10000000 lidos para devolver 10");

print("[3] find().sort({ g: 1 }).limit(10): o índice entrega em ordem");
stats = db.grades.find({}).sort({ g: 1 }).limit(10).explain("executionStats").executionStats;
print(`    executionTimeMillis ${stats.executionTimeMillis}; totalKeysExamined ${stats.totalKeysExamined}, totalDocsExamined ${stats.totalDocsExamined}`);
check(stats.totalKeysExamined === 10 && stats.totalDocsExamined === 10 && stats.nReturned === 10,
  "10 chaves e 10 documentos lidos para devolver 10, sem estágio SORT");
