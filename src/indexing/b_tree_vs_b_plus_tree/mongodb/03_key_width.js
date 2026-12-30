// B-tree vs. B+ tree · MongoDB · 03: chave mais larga, índice maior
//
// O mesmo milhão de documentos indexado por número, por UUID em texto (36
// caracteres) e por texto de 192 caracteres: tamanho do arquivo do índice e
// profundidade. Pressupõe 00_setup.js.
//
// Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mongodb/03_key_width.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

// A profundidade só é registrada quando alguma busca desce a árvore.
const sample = db.bpt_keys.find({ _id: { $mod: [1000, 0] } }).toArray();
for (const doc of sample) {
  db.bpt_keys.find({ k_number: doc.k_number }, { _id: 0, k_number: 1 }).hint({ k_number: 1 }).itcount();
  db.bpt_keys.find({ k_uuid: doc.k_uuid }, { _id: 0, k_uuid: 1 }).hint({ k_uuid: 1 }).itcount();
  db.bpt_keys.find({ k_long: doc.k_long }, { _id: 0, k_long: 1 }).hint({ k_long: 1 }).itcount();
}

const details = db.bpt_keys.stats({ indexDetails: true }).indexDetails;
const describe = (name) => {
  const index = details[name];
  const info = {
    bytes: index["block-manager"]["file size in bytes"],
    depth: index.btree["maximum tree depth"],
  };
  print(`    ${name.padEnd(11)} ${(info.bytes / 1024 / 1024).toFixed(1).padStart(6)} MB  ` +
        `${String(Math.round(info.bytes / 1000000)).padStart(4)} bytes de arquivo por chave  profundidade ${info.depth}`);
  return info;
};

print("[bpt_keys] 1 milhão de documentos, três índices");
const number = describe("k_number_1");
const uuid = describe("k_uuid_1");
const long = describe("k_long_1");

check(uuid.bytes > 2 * number.bytes, "UUID em texto: índice mais de 2 vezes maior que o de número");
check(long.bytes > 10 * number.bytes, "texto de 192 caracteres: índice mais de 10 vezes maior que o de número");
check(number.depth === 2 && uuid.depth === 3 && long.depth === 3,
  "as duas chaves em texto pedem um nível a mais: profundidade 3 contra 2");
