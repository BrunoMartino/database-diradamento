// Indexação no MongoDB · 04: índice multikey (campo array)
//
// Índice num campo array guarda uma chave por elemento, não uma por
// documento. O explain marca o índice como isMultiKey, e isso muda três
// coisas: o tamanho do índice, o que ele consegue cobrir e como uma faixa
// vira limites de busca.
//
// Cria a própria coleção (mi_articles, 100 mil documentos).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/04_multikey.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

const TOTAL = 100000;
const TAGS = [...Array(50)].map((_, i) => "tag" + String(i).padStart(2, "0"));
// Três tags distintas por artigo e três notas de 0 a 99.
const articleOf = (i) => ({
  _id: i + 1,
  author_id: i % 1000,
  tags: [TAGS[i % 50], TAGS[(i + 17) % 50], TAGS[(i + 31) % 50]],
  scores: [i % 100, (i * 7 + 13) % 100, (i * 31 + 57) % 100],
});

const articles = db.mi_articles;
articles.drop();
for (let first = 0; first < TOTAL; first += 10000) {
  articles.insertMany([...Array(10000)].map((_, k) => articleOf(first + k)));
}
articles.createIndex({ author_id: 1 });
articles.createIndex({ tags: 1 });
articles.createIndex({ scores: 1 });

print("== 1. uma chave por elemento do array ==");
const keys = articles.validate().keysPerIndex;
print("    chaves por índice: " + JSON.stringify(keys));
check(keys._id_ === TOTAL && keys.author_id_1 === TOTAL, "campo escalar: 100.000 documentos, 100.000 chaves");
check(keys.tags_1 === 3 * TOTAL, "tags (3 elementos distintos por documento): 300.000 chaves");
check(keys.scores_1 < 3 * TOTAL, `scores: ${keys.scores_1} chaves, menos de 300.000, porque elemento repetido no mesmo array vira uma chave só`);

print("== 2. o explain marca o índice como multikey ==");
let plan = articles.find({ tags: "tag07" }).explain("executionStats");
let work = show("find({ tags: 'tag07' })", plan);
let ixscan = ixscanOf(plan);
print(`    isMultiKey: ${ixscan.isMultiKey}, multiKeyPaths: ${JSON.stringify(ixscan.multiKeyPaths)}`);
check(ixscan.isMultiKey === true && ixscan.multiKeyPaths.tags[0] === "tags", "isMultiKey: true, e multiKeyPaths diz qual campo é o array");
check(work.keys === 6000 && work.docs === 6000, "igualdade num elemento: 6.000 chaves, 6.000 documentos");
check(ixscanOf(articles.find({ author_id: 7 }).explain()).isMultiKey === false, "o índice de author_id, na mesma coleção, não é multikey");

print("== 3. o índice vira multikey no primeiro array e não volta ==");
db.mi_multikey_flag.drop();
db.mi_multikey_flag.createIndex({ tags: 1 });
db.mi_multikey_flag.insertOne({ _id: 1, tags: "a" });
const flag = () => ixscanOf(db.mi_multikey_flag.find({ tags: "a" }).explain()).isMultiKey;
check(flag() === false, "só valores escalares: isMultiKey false");
db.mi_multikey_flag.insertOne({ _id: 2, tags: ["a", "b"] });
check(flag() === true, "depois do primeiro documento com array: isMultiKey true");
db.mi_multikey_flag.deleteOne({ _id: 2 });
check(flag() === true, "removido o documento com array: continua true");

print("== 4. multikey não devolve o campo array sem ir ao documento ==");
plan = articles.find({ tags: "tag07" }, { _id: 0, tags: 1 }).explain("executionStats");
work = show("find({ tags: 'tag07' }, { _id: 0, tags: 1 })", plan);
check(stagesOf(plan) === "PROJECTION_SIMPLE <- FETCH <- IXSCAN" && work.docs === 6000,
  "projeção só com campo do índice e ainda assim FETCH: a chave guarda um elemento, não o array inteiro");

articles.createIndex({ author_id: 1, tags: 1 });
plan = articles.find({ author_id: 7, tags: "tag07" }, { _id: 0, author_id: 1 }).explain("executionStats");
work = show("índice { author_id: 1, tags: 1 }: find({ author_id: 7, tags: 'tag07' }, { _id: 0, author_id: 1 })", plan);
check(stagesOf(plan) === "PROJECTION_COVERED <- IXSCAN" && work.docs === 0,
  "filtrar pelo array e devolver só o campo escalar: coberta, 0 documentos");
articles.dropIndex("author_id_1_tags_1");

print("== 5. faixa num array: sem $elemMatch, só um dos limites vai para o índice ==");
plan = articles.find({ scores: { $gte: 40, $lte: 42 } }).explain("executionStats");
const loose = show("find({ scores: { $gte: 40, $lte: 42 } })", plan);
print("    limites no índice: " + JSON.stringify(ixscanOf(plan).indexBounds) + ", filtro no FETCH: " + JSON.stringify(plan.queryPlanner.winningPlan.filter));
plan = articles.find({ scores: { $elemMatch: { $gte: 40, $lte: 42 } } }).explain("executionStats");
const tight = show("find({ scores: { $elemMatch: { $gte: 40, $lte: 42 } } })", plan);
print("    limites no índice: " + JSON.stringify(ixscanOf(plan).indexBounds));
check(loose.keys > 10 * tight.keys, `sem $elemMatch: ${loose.keys} chaves examinadas; com $elemMatch: ${tight.keys}`);
check(loose.returned > tight.returned,
  `as duas consultas não pedem a mesma coisa: ${loose.returned} documentos têm algum elemento >= 40 e algum <= 42 (podem ser elementos diferentes); ${tight.returned} têm um mesmo elemento entre 40 e 42`);

print("== 6. índice composto aceita um campo array por documento ==");
db.mi_parallel_arrays.drop();
db.mi_parallel_arrays.createIndex({ tags: 1, scores: 1 });
db.mi_parallel_arrays.insertOne({ _id: 1, tags: ["a", "b"], scores: 5 });
db.mi_parallel_arrays.insertOne({ _id: 2, tags: "a", scores: [1, 2] });
check(db.mi_parallel_arrays.countDocuments({}) === 2, "array em tags num documento e em scores no outro: os dois entram");
const parallel = (() => { try { db.mi_parallel_arrays.insertOne({ _id: 3, tags: ["a", "b"], scores: [1, 2] }); } catch (e) { return e; } })();
print(`    erro ${parallel && parallel.code}: ${parallel && parallel.message}`);
check(parallel && parallel.code === 171, "os dois campos array no mesmo documento: erro 171 (cannot index parallel arrays)");
