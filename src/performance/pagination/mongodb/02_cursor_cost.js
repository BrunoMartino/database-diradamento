// Paginação · MongoDB · 02: cursor lê só a página
//
// No lugar de contar documentos pulados, a query diz onde a página
// anterior parou: { _id: { $gt: <último _id visto> } }. O índice desce
// direto nesse ponto e lê 10 chaves, em qualquer profundidade. O _id é o
// "cursor". O que se perde: não existe "ir para a página N", só próxima e
// anterior.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/pagination/mongodb/02_cursor_cost.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const median = (values) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];
const ids = (cursor) => cursor.toArray().map((doc) => doc._id);

const clock = () => Number(process.hrtime.bigint()) / 1e6; // milissegundos, com fração

// Chaves e documentos lidos saem do executionStats; o tempo é a mediana de
// 3 buscas de verdade da página, medido no cliente (inclui a ida e volta).
const measure = (page) => {
  const stats = page().explain("executionStats").executionStats;
  const times = [1, 2, 3].map(() => { const started = clock(); page().toArray(); return clock() - started; });
  return { keys: stats.totalKeysExamined, docs: stats.totalDocsExamined, ms: median(times).toFixed(1) };
};

print("[1] primeira página: sem cursor ainda");
const page1 = ids(db.posts.find({}, { _id: 1 }).sort({ _id: 1 }).limit(10));
print("    " + page1.join(", "));

print("[2] próxima: começa logo depois do último _id visto");
const page2 = ids(db.posts.find({ _id: { $gt: page1[page1.length - 1] } }, { _id: 1 }).sort({ _id: 1 }).limit(10));
print("    " + page2.join(", "));
check(page2[0] === 11 && page2.length === 10, "a página 2 vai do 11 ao 20");

print("[3] anterior: os 10 antes do primeiro _id visto, lidos de trás para frente e reordenados");
const previous = ids(db.posts.find({ _id: { $lt: page2[0] } }, { _id: 1 }).sort({ _id: -1 }).limit(10)).reverse();
print("    " + previous.join(", "));
check(previous.join() === page1.join(), "voltou exatamente à página 1");

print("[4] as mesmas profundidades do exemplo 01, agora por cursor, 3 execuções de cada");
print("    cursor         | chaves lidas | documentos lidos | mediana (ms)");
const results = [0, 10, 1000, 100000, 500000, 900000].map((lastSeen) => {
  const result = measure(() => db.posts.find({ _id: { $gt: lastSeen } }).sort({ _id: 1 }).limit(10));
  print(`    ${("_id > " + lastSeen).padEnd(14)} | ${String(result.keys).padStart(12)} | ${String(result.docs).padStart(16)} | ${String(result.ms).padStart(12)}`);
  return result;
});
check(results.every((result) => result.keys === 10 && result.docs === 10), "em toda profundidade, 10 chaves e 10 documentos lidos");

const back = measure(() => db.posts.find({ _id: { $lt: 900011 } }).sort({ _id: -1 }).limit(10));
check(back.keys === 10 && back.docs === 10, "a página anterior custa o mesmo: 10 chaves, 10 documentos");
