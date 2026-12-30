// B-tree vs. B+ tree · MongoDB · 00: carga dos dados
//
// Cria as coleções que os exemplos 01 a 03 pressupõem. São 12 milhões de
// documentos: levou de 2 a 4 minutos com a máquina carregada.
//
//   bpt_1m    1 milhão de documentos { _id, k }, índice em k
//   bpt_10m   10 milhões de documentos { _id, k }, índice em k
//   bpt_keys  1 milhão de documentos, a mesma chave em três larguras
//
// Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mongodb/00_setup.js

const crypto = require("crypto");
const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

// Gera os documentos no servidor: cada documento-semente vira 1 milhão de documentos.
const generate = (target, seeds) => {
  db.bpt_seed.drop();
  db.bpt_seed.insertMany([...Array(seeds)].map((_, i) => ({ _id: i })));
  db.bpt_seed.aggregate([
    { $project: { n: { $range: [0, 1000000] } } },
    { $unwind: "$n" },
    { $project: { _id: { $add: [{ $multiply: ["$_id", 1000000] }, "$n", 1] } } },
    { $addFields: { k: "$_id" } },
    { $out: target },
  ]);
  db.bpt_seed.drop();
  db[target].createIndex({ k: 1 });
};

print("[setup] bpt_1m: 1 milhão de documentos");
generate("bpt_1m", 1);
check(db.bpt_1m.countDocuments({}) === 1000000, "bpt_1m tem 1.000.000 de documentos e índice em k");

print("[setup] bpt_10m: 10 milhões de documentos");
generate("bpt_10m", 10);
check(db.bpt_10m.estimatedDocumentCount() === 10000000, "bpt_10m tem 10.000.000 de documentos e índice em k");

// A mesma chave em três larguras: número, UUID em texto (36 caracteres) e texto de 192 caracteres.
print("[setup] bpt_keys: 1 milhão de documentos, três larguras de chave");
db.bpt_keys.drop();
for (let from = 1; from <= 1000000; from += 10000) {
  const docs = [];
  for (let n = from; n < from + 10000; n++) {
    const md5 = crypto.createHash("md5").update(String(n)).digest("hex");
    const uuid = [md5.slice(0, 8), md5.slice(8, 12), md5.slice(12, 16), md5.slice(16, 20), md5.slice(20)].join("-");
    docs.push({ _id: n, k_number: n, k_uuid: uuid, k_long: md5.repeat(6) });
  }
  db.bpt_keys.insertMany(docs, { ordered: false });
}
db.bpt_keys.createIndex({ k_number: 1 });
db.bpt_keys.createIndex({ k_uuid: 1 });
db.bpt_keys.createIndex({ k_long: 1 });
check(db.bpt_keys.countDocuments({}) === 1000000, "bpt_keys tem 1.000.000 de documentos e três índices");
