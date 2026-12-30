// B-tree vs. B+ tree · MongoDB · 01: árvore larga e baixa
//
// O que o MongoDB expõe sobre a B-tree do WiredTiger em
// db.colecao.stats({ indexDetails: true }): formato, tamanho máximo de página,
// profundidade máxima e tamanho do arquivo. Pressupõe 00_setup.js.
//
// Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mongodb/01_wide_and_shallow.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

// A profundidade só é registrada quando alguma busca desce a árvore:
// 1.000 buscas pontuais espalhadas pelo índice, resolvidas só com o índice.
const probe = (coll, total) => {
  for (let k = 1; k <= total; k += total / 1000) coll.find({ k }, { _id: 0, k: 1 }).hint({ k: 1 }).itcount();
};

const describe = (name, total) => {
  const coll = db[name];
  probe(coll, total);
  const index = coll.stats({ indexDetails: true }).indexDetails.k_1;
  const info = {
    depth: index.btree["maximum tree depth"],
    bytes: index["block-manager"]["file size in bytes"],
    leafPageMax: index.btree["maximum leaf page size"],
    internalPageMax: index.btree["maximum internal page size"],
    format: /(^|,)format=([a-z]+)/.exec(index.creationString)[2],
  };
  print(`[${name}] índice k_1`);
  print(`    formato: ${info.format}; página folha de até ${info.leafPageMax} bytes, interna de até ${info.internalPageMax} bytes`);
  print(`    profundidade máxima: ${info.depth}; arquivo: ${(info.bytes / 1024 / 1024).toFixed(1)} MB; ` +
        `${Math.round(info.bytes / total)} bytes de arquivo por chave`);
  return info;
};

const small = describe("bpt_1m", 1000000);
check(small.format === "btree", "o WiredTiger declara o índice como btree");
check(small.depth === 2, "1 milhão de chaves: profundidade 2");

const big = describe("bpt_10m", 10000000);
check(big.depth === 3, "10 milhões de chaves: profundidade 3 (um nível a mais)");
check(big.bytes > 9 * small.bytes, "dez vezes mais chaves, perto de dez vezes mais arquivo");

// O que as estatísticas dizem sobre onde mora o valor: só a página folha tem limite de tamanho de valor,
// e as chaves das páginas internas são truncadas (guardam só o bastante para separar duas filhas).
const index = db.bpt_1m.stats({ indexDetails: true }).indexDetails.k_1;
const leafValueMax = index.btree["maximum leaf page value size"];
const truncatesInternalKeys = /(^|,)internal_key_truncate=true(,|$)/.test(index.creationString);
const internalValueStats = Object.keys(index.btree).filter((name) => /internal page value/.test(name));
print(`[bpt_1m] maximum leaf page value size: ${leafValueMax}; internal_key_truncate=${truncatesInternalKeys}; ` +
      `estatísticas de valor em página interna: ${internalValueStats.length}`);
check(leafValueMax > 0 && internalValueStats.length === 0, "só a folha tem limite de tamanho de valor");
check(truncatesInternalKeys, "as chaves das páginas internas são truncadas: são separadores");

// Há contadores de páginas internas e de páginas folha, mas o stats() os devolve zerados:
// o MongoDB não mostra quantas páginas há em cada nível, nem se as folhas apontam umas para as outras.
print(`[bpt_1m] row-store internal pages: ${index.btree["row-store internal pages"]}; ` +
      `row-store leaf pages: ${index.btree["row-store leaf pages"]}`);
check(index.btree["row-store internal pages"] === 0 && index.btree["row-store leaf pages"] === 0,
  "contagem de páginas internas e folha não é exposta pelo stats()");
