// Paginação · MongoDB · 04: cursor em campo que repete precisa de desempate
//
// Ordenar por created_at (três posts dividem cada minuto) e usar só
// created_at como cursor perde documentos: "depois do minuto X" pula os
// posts do minuto X que não couberam na página. O cursor precisa ser
// único: (created_at, _id), com o _id desempatando.
//
// O MongoDB não tem comparação de tupla. A forma que usa o índice
// { created_at: 1, _id: 1 } é a expandida, com $or:
//   { $or: [ { created_at: { $gt: x } }, { created_at: x, _id: { $gt: y } } ] }
// Comparar arrays com $expr devolve o mesmo resultado, mas percorre o
// índice desde o início, como um skip.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/pagination/mongodb/04_non_unique_order.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const order = { created_at: 1, _id: 1 };
const show = (docs) => docs.map((doc) => `${doc._id} (${doc.created_at.toISOString().slice(11, 16)})`).join(", ");
const after = (last) => ({ $or: [{ created_at: { $gt: last.created_at } }, { created_at: last.created_at, _id: { $gt: last._id } }] });

print("[1] página 1, ordenada por created_at e _id");
const page1 = db.posts.find({}, { created_at: 1 }).sort(order).limit(10).toArray();
print("    " + show(page1));
const last = page1[page1.length - 1];
check(last._id === 10, "a última é o post 10, das 00:03; o post 11 também é das 00:03");

print("[2] cursor só com created_at");
const naive = db.posts.find({ created_at: { $gt: last.created_at } }, { created_at: 1 }).sort(order).limit(3).toArray();
print("    " + show(naive));
check(naive[0]._id === 12, "a página 2 começa no 12: o post 11 se perde");

print("[3] cursor com desempate (created_at, _id)");
const tied = db.posts.find(after(last), { created_at: 1 }).sort(order).limit(3).toArray();
print("    " + show(tied));
check(tied[0]._id === 11, "a página 2 começa no 11");

print("[4] página funda (depois do post 900000): as duas formas de escrever");
const deep = db.posts.findOne({ _id: 900000 }, { created_at: 1 });
const expanded = db.posts.find(after(deep)).sort(order).limit(10).explain("executionStats").executionStats;
print(`    $or expandido:    ${expanded.totalKeysExamined} chaves lidas, ${expanded.nReturned} devolvidos`);
check(expanded.totalKeysExamined <= 12 && expanded.nReturned === 10, "$or expandido: no máximo 12 chaves lidas para 10 documentos");

const asArray = db.posts.find({ $expr: { $gt: [["$created_at", "$_id"], [deep.created_at, deep._id]] } })
  .sort(order).limit(10).explain("executionStats").executionStats;
print(`    $expr com arrays: ${asArray.totalKeysExamined} chaves lidas, ${asArray.nReturned} devolvidos`);
check(asArray.totalKeysExamined >= 900000 && asArray.nReturned === 10, "$expr com arrays: mais de 900 mil chaves lidas para os mesmos 10");
