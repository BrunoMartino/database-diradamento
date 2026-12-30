// Paginação · MongoDB · 00: a coleção posts, com 1 milhão de documentos
//
// posts { _id, author_id, title, body, created_at }, com o índice
// obrigatório em _id e um índice em { created_at: 1, _id: 1 }. Três posts
// dividem cada created_at, de propósito: é o que o exemplo 04 precisa para
// mostrar o desempate. São os mesmos registros de postgresql/00_setup.sql.
//
// A carga leva em torno de meio minuto. Se a coleção já está inteira,
// nada é recarregado.
//
// Rodar: tools/run src/performance/pagination/mongodb/00_setup.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const TOTAL = 1000000;

const isIntact = () => {
  if (!db.getCollectionNames().includes("posts")) return false;
  const indexes = db.posts.getIndexes().map((index) => index.name).sort().join(", ");
  if (indexes !== "_id_, created_at_1__id_1") return false;
  const [totals] = db.posts.aggregate([
    { $group: { _id: null, count: { $sum: 1 }, ids: { $sum: "$_id" }, authors: { $sum: "$author_id" } } },
  ]).toArray();
  // 500000500000 é a soma dos ids de 1 a 1 milhão
  return totals !== undefined && totals.count === TOTAL && Number(totals.ids) === 500000500000 && totals.authors === 498574650;
};

const alreadyLoaded = isIntact();
if (alreadyLoaded) {
  print("posts já está carregada: nada a recarregar");
} else {
  print("carregando posts: 1 milhão de documentos");
  const crypto = require("crypto");
  db.posts.drop();
  const BATCH = 10000;
  const START = Date.UTC(2026, 0, 1);
  for (let first = 1; first <= TOTAL; first += BATCH) {
    const docs = [];
    for (let i = first; i < first + BATCH; i++) {
      const hash = crypto.createHash("md5").update(String(i)).digest("hex");
      docs.push({
        _id: i,
        author_id: 1 + (parseInt(hash.slice(0, 4), 16) % 1000),       // 1000 autores
        title: "Post " + i,
        body: hash.repeat(4),                                          // 128 caracteres
        created_at: new Date(START + Math.floor(i / 3) * 60000),       // 3 posts por minuto
      });
    }
    db.posts.insertMany(docs, { ordered: false });
  }
  db.posts.createIndex({ created_at: 1, _id: 1 });
}

const stats = db.posts.stats();
print(`documentos: ${stats.count}, dados: ${Math.round(stats.storageSize / 1024 / 1024)} MB em disco, ` +
      `índices: ${Math.round(stats.totalIndexSize / 1024 / 1024)} MB`);
printjson(db.posts.find({ _id: { $lte: 3 } }, { body: 0 }).sort({ _id: 1 }).toArray());
check(alreadyLoaded || isIntact(), "1 milhão de documentos, índices em _id e em (created_at, _id)");
