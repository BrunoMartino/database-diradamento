// Quando usar índice · MongoDB · 03: sem estatística para envelhecer; o plano é testado e guardado em cache
//
// O tombo da estatística velha (PostgreSQL, exemplo 03) não tem equivalente
// direto no MongoDB, porque o planner não guarda distribuição de valores.
// Em troca, ele tem outro estado que pode ficar desatualizado: o cache de
// planos. Este arquivo mostra, medido com explain e $planCacheStats:
//   1. logo depois de uma carga grande, sem nenhum comando de manutenção, a
//      busca seletiva já usa o índice;
//   2. como a escolha é feita: os planos candidatos rodam por um trecho curto
//      (allPlansExecution) e vence o que rende mais;
//   3. o vencedor fica em cache por formato de consulta; quando outra consulta
//      do mesmo formato gasta muito mais trabalho que o previsto, o MongoDB
//      descarta o plano guardado e escolhe de novo.
//
// Os itens 2 e 3 usam wi_t (pressupõem 00_setup.js).
// Rodar: tools/run src/indexing/when_to_use_indexing/mongodb/03_no_statistics.js

load("src/indexing/when_to_use_indexing/mongodb/_helpers.js");

print("== 1. três documentos, depois carga de 500.000, e a consulta logo em seguida ==");
db.wi_stale.drop();
db.wi_stale.createIndex({ status: 1 });
db.wi_stale.insertMany([1, 2, 3].map((g) => ({ _id: g, status: "pending", payload: "x" })));
for (let start = 4; start <= 500000; start += 20000) {
  const docs = [];
  for (let g = start; g < Math.min(start + 20000, 500001); g++) {
    docs.push({ _id: g, status: g % 100000 === 0 ? "pending" : "done", payload: "x".repeat(60) });
  }
  db.wi_stale.insertMany(docs, { ordered: false });
}
const pending = run(db.wi_stale, { status: "pending" });
show('find({ status: "pending" })', pending);
check(pending.plan === "FETCH <- IXSCAN(status_1)" && pending.keys === 8 && pending.docs === 8,
      "sem ANALYZE nenhum: índice usado, 8 chaves examinadas para 8 documentos");

print("== 2. como o planner escolhe: os candidatos são executados por um trecho ==");
const trial = (query) =>
  db.wi_t.find(query).explain("allPlansExecution").executionStats.allPlansExecution
    .map((p) => ({ plan: chain(p.executionStages), works: p.executionStages.works, returned: p.nReturned, score: p.score }));
const selective = trial({ f1: 99, f2: 4 });
selective.forEach((p) => print(`  { f1: 99, f2: 4 }  ${p.plan.padEnd(22)} trabalho: ${p.works}  devolvidos no teste: ${p.returned}  nota: ${p.score.toFixed(4)}`));
check(selective[0].plan === "FETCH <- IXSCAN(f1_1)" && selective[0].score > selective[1].score,
      "f1 = 99: o plano pelo índice de f1 termina em 4 unidades de trabalho e leva a nota maior");
const balanced = trial({ f1: 1, f2: 4 });
balanced.forEach((p) => print(`  { f1: 1, f2: 4 }   ${p.plan.padEnd(22)} trabalho: ${p.works}  devolvidos no teste: ${p.returned}  nota: ${p.score.toFixed(4)}`));
check(Math.abs(balanced[0].score - balanced[1].score) < 0.01,
      "f1 = 1 e f2 = 4 (5% cada): os dois candidatos rendem quase o mesmo no teste; a escolha é por margem mínima");

print("== 3. o vencedor fica em cache, por formato de consulta ==");
const cached = () => db.wi_t.aggregate([{ $planCacheStats: {} }]).toArray()
  .map((entry) => ({ plan: chain(entry.cachedPlan), active: entry.isActive, works: Number(entry.works), from: JSON.stringify(entry.createdFromQuery.query) }));
const showCache = (label) => { const [entry] = cached(); print(`  ${label}: ` + (entry ? `${entry.plan}, ativo: ${entry.active}, trabalho previsto: ${entry.works}, criado por ${entry.from}` : "(vazio)")); return entry; };
db.wi_t.getPlanCache().clear();
db.wi_t.find({ f1: 99, f2: 4 }).itcount();
showCache("depois de 1 execução de { f1: 99, f2: 4 }");
db.wi_t.find({ f1: 99, f2: 4 }).itcount();
const active = showCache("depois de 2 execuções");
check(active.plan === "FETCH <- IXSCAN(f1_1)" && active.active === true,
      "o plano pelo índice de f1 está em cache e ativo para o formato { f1: =, f2: = }");

print("== 4. mesma forma, outros valores: f1 = 0 é 75% da coleção ==");
// O plano em cache (índice de f1) examinaria 749.997 chaves. O MongoDB começa por ele,
// percebe que o trabalho passou muito do previsto e escolhe de novo.
const returned = db.wi_t.find({ f1: 0, f2: 4 }).itcount();
const replanned = showCache("depois de { f1: 0, f2: 4 }");
check(returned === 37500 && replanned.plan === "FETCH <- IXSCAN(f2_1)",
      "o plano guardado foi trocado: agora é o índice de f2 (replanejamento)");
db.wi_t.find({ f1: 99, f2: 4 }).itcount();
const back = showCache("depois de { f1: 99, f2: 4 } outra vez");
check(back.plan === "FETCH <- IXSCAN(f1_1)",
      "e volta para o índice de f1 quando a consulta seletiva reaparece");

print("== 5. consulta com um único índice aplicável não entra no cache ==");
db.wi_t.getPlanCache().clear();
db.wi_t.find({ f1: 99 }).itcount();
db.wi_t.find({ f1: 99 }).itcount();
check(cached().length === 0, "find({ f1: 99 }): só existe um plano possível, nada para guardar");
