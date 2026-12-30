// Paginação · MongoDB · 01: skip lê e descarta tudo o que pula
//
// Cada página pede limit(10) e um ponto de início. Com skip(N) o MongoDB
// não "vai direto" para o documento N: percorre o índice desde o começo,
// passa por N chaves, joga fora e devolve os 10 seguintes. O custo cresce
// com a profundidade da página. (O estágio SKIP fica antes do FETCH: as
// chaves puladas são lidas, os documentos delas não.)
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/pagination/mongodb/01_skip_cost.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const stages = (stage) => (stage.inputStage ? [...stages(stage.inputStage), stage.stage] : [stage.stage]);
const median = (values) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];

const clock = () => Number(process.hrtime.bigint()) / 1e6; // milissegundos, com fração

// Chaves e documentos lidos saem do executionStats; o tempo é a mediana de
// 3 buscas de verdade da página, medido no cliente (inclui a ida e volta).
const measure = (page) => {
  const stats = page().explain("executionStats").executionStats;
  const times = [1, 2, 3].map(() => { const started = clock(); page().toArray(); return clock() - started; });
  return {
    stages: stages(stats.executionStages).join(" → "),
    keys: stats.totalKeysExamined,
    docs: stats.totalDocsExamined,
    ms: median(times).toFixed(1),
  };
};

print("[1] página 1 e página 90.001");
const first = measure(() => db.posts.find({}).sort({ _id: 1 }).skip(0).limit(10));
const deep = measure(() => db.posts.find({}).sort({ _id: 1 }).skip(900000).limit(10));
print(`    skip(0):      ${first.stages}; ${first.keys} chaves, ${first.docs} documentos`);
print(`    skip(900000): ${deep.stages}; ${deep.keys} chaves, ${deep.docs} documentos`);

print("[2] várias profundidades, 3 execuções de cada");
print("    skip     | chaves lidas | documentos lidos | mediana (ms)");
const results = [0, 10, 1000, 100000, 500000, 900000].map((skipped) => {
  const result = measure(() => db.posts.find({}).sort({ _id: 1 }).skip(skipped).limit(10));
  print(`    ${String(skipped).padEnd(8)} | ${String(result.keys).padStart(12)} | ${String(result.docs).padStart(16)} | ${String(result.ms).padStart(12)}`);
  return { skipped, ...result };
});
check(results.every((result) => result.keys === result.skipped + 10), "em toda profundidade, chaves lidas = skip + 10");
check(results.every((result) => result.docs === 10), "os documentos das chaves puladas não são buscados: 10 por página");
