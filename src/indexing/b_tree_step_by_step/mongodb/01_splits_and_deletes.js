// B-tree passo a passo · MongoDB · 01: o que dá para ver de split e de deleção
//
// O MongoDB não mostra as páginas do índice. O que ele expõe são contadores
// do WiredTiger em db.colecao.stats({ indexDetails: true }): páginas
// divididas, profundidade máxima, tamanho do arquivo do índice e quantos
// bytes desse arquivo estão livres para reuso. O exemplo insere 200.000
// chaves, apaga quase todas e insere outras, lendo esses números a cada passo.
//
// Rodar: tools/run src/indexing/b_tree_step_by_step/mongodb/01_splits_and_deletes.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.bts_grow.drop();
db.createCollection("bts_grow");
db.bts_grow.createIndex({ k: 1 });

const insert = (from, to) => {
  for (let start = from; start <= to; start += 1000) {
    const docs = [];
    for (let k = start; k < start + 1000 && k <= to; k++) docs.push({ k, pad: "xxxxxxxxxxxxxxxxxxxx" });
    db.bts_grow.insertMany(docs, { ordered: false });
  }
};

// Lê os contadores do índice em k depois de forçar um checkpoint (fsync), que grava as páginas no arquivo.
const snapshot = (label) => {
  db.adminCommand({ fsync: 1 });
  db.bts_grow.find({ k: { $gte: 0 } }, { _id: 0, k: 1 }).hint({ k: 1 }).itcount();
  const stats = db.bts_grow.stats({ indexDetails: true });
  const index = stats.indexDetails.k_1;
  const snap = {
    docs: stats.count,
    depth: index.btree["maximum tree depth"],
    fileBytes: index["block-manager"]["file size in bytes"],
    reusableBytes: index["block-manager"]["file bytes available for reuse"],
    inMemorySplits: index.cache["in-memory page splits"],
    splitsOnEviction: index.cache["leaf pages split during eviction"],
    multiBlockWrites: index.reconciliation["leaf page multi-block writes"],
    reverseSplits: index.cache["reverse splits performed"],
  };
  snap.splits = snap.inMemorySplits + snap.splitsOnEviction + snap.multiBlockWrites;
  print(`[${label}]`);
  print(`    documentos ${snap.docs}; profundidade ${snap.depth}; arquivo do índice ${(snap.fileBytes / 1024).toFixed(0)} kB, ` +
        `dos quais ${(snap.reusableBytes / 1024).toFixed(0)} kB livres para reuso`);
  print(`    splits em memória ${snap.inMemorySplits}; folhas divididas ao sair do cache ${snap.splitsOnEviction}; ` +
        `folhas gravadas em mais de um bloco ${snap.multiBlockWrites}; reverse splits ${snap.reverseSplits}`);
  return snap;
};

insert(1, 1000);
const small = snapshot("1.000 chaves");

insert(1001, 200000);
const full = snapshot("200.000 chaves");
check(full.splits > small.splits, "inserir enche páginas e o WiredTiger as divide: os contadores de split sobem");
check(full.fileBytes > 10 * small.fileBytes, "o arquivo do índice cresce com as chaves");

db.bts_grow.deleteMany({ k: { $not: { $mod: [10, 0] } } });
const sparse = snapshot("apagadas 9 de cada 10 chaves, espalhadas");
check(sparse.docs === 20000, "sobraram 20.000 documentos");
check(sparse.fileBytes >= full.fileBytes, "o arquivo do índice não encolheu com a deleção");
check(sparse.reusableBytes > full.reusableBytes, "parte do arquivo passou a estar livre para reuso");

db.bts_grow.deleteMany({ k: { $lt: 199000 } });
const tiny = snapshot("apagado quase tudo: sobram 101 chaves");
check(tiny.docs === 101, "sobraram 101 documentos");
check(tiny.fileBytes >= full.fileBytes, "101 chaves, e o arquivo continua do tamanho de quando tinha 200.000 (ou maior)");
check(tiny.depth === full.depth, "a profundidade registrada não diminuiu");

insert(200001, 300000);
const refill = snapshot("mais 100.000 chaves novas");
check(refill.reusableBytes < tiny.reusableBytes, "as chaves novas ocuparam espaço que estava livre para reuso");
check(refill.fileBytes < tiny.fileBytes + full.fileBytes, "e o arquivo cresceu menos do que cresceria um índice novo de 200.000 chaves");
