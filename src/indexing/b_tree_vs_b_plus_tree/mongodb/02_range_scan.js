// B-tree vs. B+ tree · MongoDB · 02: range desce uma vez e anda
//
// O explain("executionStats") mostra, no estágio IXSCAN, quantas vezes o
// cursor desceu a árvore (seeks) e quantas chaves leu (keysExamined). Uma
// faixa de 5.000 chaves é 1 descida; 5.000 chaves espalhadas são 5.000.
// Pressupõe 00_setup.js.
//
// Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mongodb/02_range_scan.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const ixscan = (filter) => {
  const stats = db.bpt_1m.find(filter, { _id: 0, k: 1 }).hint({ k: 1 }).explain("executionStats").executionStats;
  let stage = stats.executionStages;
  while (stage.inputStage) stage = stage.inputStage;
  print(`    ${stage.stage}: seeks ${stage.seeks}, keysExamined ${stage.keysExamined}, ` +
        `docsExamined ${stats.totalDocsExamined}, nReturned ${stats.nReturned}`);
  return { seeks: stage.seeks, keys: stage.keysExamined, returned: stats.nReturned };
};

print("[range] k entre 500001 e 505000");
const range = ixscan({ k: { $gte: 500001, $lte: 505000 } });
check(range.returned === 5000 && range.seeks === 1, "5.000 chaves vizinhas: 1 descida, o resto é andar pelo índice");

print("[$in] 5.000 chaves espalhadas (uma a cada 200)");
const spread = ixscan({ k: { $in: [...Array(5000)].map((_, i) => (i + 1) * 200) } });
check(spread.returned === 5000 && spread.seeks === 5000, "5.000 chaves espalhadas: 5.000 descidas");

print("[$in] as mesmas 5.000 chaves vizinhas do range, pedidas uma a uma");
const neighbors = ixscan({ k: { $in: [...Array(5000)].map((_, i) => 500001 + i) } });
check(neighbors.returned === 5000 && neighbors.seeks === 1,
  "o MongoDB percebe que a próxima chave pedida é a vizinha e só avança: 1 descida");

print("[ponto] k = 500001");
const point = ixscan({ k: 500001 });
check(point.seeks === 1 && point.keys === 1, "busca pontual: 1 descida, 1 chave");
