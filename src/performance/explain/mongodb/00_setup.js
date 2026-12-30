// EXPLAIN · MongoDB · 00: a coleção grades, com 10 milhões de documentos
//
// grades { _id, g: nota de 0 a 100, name: nome do aluno }, com o índice
// obrigatório em _id, um índice em g e SEM índice em name. São os mesmos 10
// milhões de registros de postgresql/00_setup.sql: nota e nome saem do md5
// do _id. É a coleção dos exemplos de explain, explain_analyze e vacuum.
//
// A carga leva em torno de três minutos. Se a coleção já está inteira
// (mesmos índices, mesmos documentos), nada é recarregado.
//
// Rodar: tools/run src/performance/explain/mongodb/00_setup.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const TOTAL = 10000000;
const GRADES_SUM = 499859859; // a soma das notas que a carga gera

const isIntact = () => {
  if (!db.getCollectionNames().includes("grades")) return false;
  const indexes = db.grades.getIndexes().map((index) => index.name).sort().join(", ");
  if (indexes !== "_id_, g_1") return false;
  const [totals] = db.grades.aggregate([{ $group: { _id: null, count: { $sum: 1 }, sum: { $sum: "$g" } } }]).toArray();
  return totals !== undefined && totals.count === TOTAL && totals.sum === GRADES_SUM;
};

const alreadyLoaded = isIntact();
if (alreadyLoaded) {
  print("grades já está carregada: nada a recarregar");
} else {
  print("carregando grades: 10 milhões de documentos");
  const crypto = require("crypto");
  db.grades.drop();
  const BATCH = 20000;
  for (let first = 1; first <= TOTAL; first += BATCH) {
    const docs = [];
    for (let i = first; i < first + BATCH; i++) {
      const hash = crypto.createHash("md5").update(String(i)).digest("hex");
      docs.push({
        _id: i,
        g: Math.round((parseInt(hash.slice(24), 16) / 2 ** 32) * 100), // nota de 0 a 100
        name: hash.slice(0, 18),                                       // 18 caracteres hexadecimais
      });
    }
    db.grades.insertMany(docs, { ordered: false });
  }
  db.grades.createIndex({ g: 1 });
}

const stats = db.grades.stats();
print(`documentos: ${stats.count}, dados: ${Math.round(stats.storageSize / 1024 / 1024)} MB em disco, ` +
      `índices: ${Math.round(stats.totalIndexSize / 1024 / 1024)} MB`);
printjson(db.grades.find({ _id: { $in: [1, 2, 5000000] } }).sort({ _id: 1 }).toArray());
check(alreadyLoaded || isIntact(), "10 milhões de documentos, índices em _id e em g");
