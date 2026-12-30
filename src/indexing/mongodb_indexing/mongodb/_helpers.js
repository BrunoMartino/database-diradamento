// Indexação no MongoDB · apoio dos exemplos desta pasta (não roda sozinho).
//
// Cada exemplo carrega este arquivo no topo:
//   load("src/indexing/mongodb_indexing/mongodb/_helpers.js")

// Conferência: falha com exceção quando algo não bate.
const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

// Cadeia de estágios do plano vencedor, de cima para baixo: "FETCH <- IXSCAN".
const stagesOf = (explain) => {
  const out = [];
  for (let p = explain.queryPlanner.winningPlan; p; p = p.inputStage) out.push(p.stage);
  return out.join(" <- ");
};

// O estágio IXSCAN do plano vencedor (ou undefined, se o plano não usa índice).
const ixscanOf = (explain) => {
  for (let p = explain.queryPlanner.winningPlan; p; p = p.inputStage) if (p.stage === "IXSCAN") return p;
};

// Os três números de explain("executionStats") que dizem quanto a consulta trabalhou.
const workOf = (explain) => {
  const s = explain.executionStats;
  return { returned: s.nReturned, keys: s.totalKeysExamined, docs: s.totalDocsExamined };
};

// Imprime o plano e o trabalho de uma consulta e devolve os três números.
const show = (label, explain) => {
  const w = workOf(explain);
  print(`    ${label}`);
  print(`      plano: ${stagesOf(explain)}`);
  print(`      devolvidos ${w.returned}, chaves examinadas ${w.keys}, documentos examinados ${w.docs}`);
  return w;
};

// Contadores de cursor do WiredTiger, por estrutura: a coleção ("coll") e cada índice.
// "searches" são buscas por uma posição, "nexts" são avanços do cursor, "inserts" e
// "removes" são gravações. A diferença entre duas leituras diz quais estruturas uma
// operação tocou.
const cursorCounters = (coll) => {
  const s = coll.stats({ indexDetails: true });
  const pick = (c) => ({
    searches: c["search calls"] + c["search near calls"],
    nexts: c["next calls"],
    inserts: c["insert calls"],
    insertBytes: c["insert key and value bytes"],
    removes: c["remove calls"],
  });
  const out = { coll: pick(s.wiredTiger.cursor) };
  for (const name in s.indexDetails) {
    // numa coleção clusterizada o _id_ aparece na lista, mas não tem estrutura própria
    if (s.indexDetails[name].cursor) out[name] = pick(s.indexDetails[name].cursor);
  }
  return out;
};

// O que mudou entre duas leituras de cursorCounters: { "status_1": { inserts: 1, removes: 1 }, ... }.
const countersDiff = (before, after) => {
  const out = {};
  for (const name in after) {
    const delta = {};
    for (const k in after[name]) {
      const d = after[name][k] - (before[name] ? before[name][k] : 0);
      if (d) delta[k] = d;
    }
    if (Object.keys(delta).length) out[name] = delta;
  }
  return out;
};

// createIndex sobre dados que já existem carrega as chaves, já ordenadas, por
// um cursor de carga em massa do WiredTiger. Quando o servidor não consegue
// abrir esse cursor, ele registra no log "Failed to create WiredTiger bulk
// cursor, falling back to non-bulk" (id 51783), insere as chaves pelo caminho
// comum e o arquivo do índice pode sair maior. Os exemplos que comparam
// tamanho em disco criam o índice por aqui: se o log acusar a queda, o índice
// é refeito, para a comparação ser sempre entre índices carregados em massa.
const createIndexInBulk = (coll, keys, options = {}) => {
  for (let attempt = 1; attempt <= 5; attempt++) {
    const name = coll.createIndex(keys, options);
    const ident = coll.stats({ indexDetails: true }).indexDetails[name].uri.replace("statistics:", "");
    const fellBack = db.adminCommand({ getLog: "global" }).log
      .some((line) => line.includes('"id":51783') && line.includes(ident));
    if (!fellBack) return name;
    print(`    (${name}: o servidor não conseguiu o cursor de carga em massa; refazendo o índice)`);
    coll.dropIndex(name);
  }
  throw new Error("não confere: o índice não foi carregado em massa em 5 tentativas");
};

const kb = (bytes) => (bytes / 1024).toFixed(0) + " kB";
const median = (values) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];
