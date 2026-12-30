// EXPLAIN · MongoDB · 06: sort com e sem índice (Experimento 1)
//
// g tem índice, name não. Ordenar por g percorre o índice, que já está em
// ordem: não existe estágio SORT. Ordenar por name lê a coleção inteira
// (COLLSCAN) e ordena: o estágio SORT bloqueia, nada sai antes de ele
// terminar, e tem um limite de memória de 100 MB (o que acontece quando o
// limite estoura está medido em explain_analyze).
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain/mongodb/06_sort_index.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const stages = (stage) => (stage.inputStage ? [...stages(stage.inputStage), stage.stage] : [stage.stage]);
const winning = (cursor) => cursor.explain("queryPlanner").queryPlanner.winningPlan;

print("[1] find().sort({ g: 1 })");
let plan = winning(db.grades.find({}).sort({ g: 1 }));
print("    estágios: " + stages(plan).join(" → "));
check(stages(plan).join(" → ") === "IXSCAN → FETCH", "sort por g: IXSCAN em ordem, depois FETCH; nenhum SORT");

print("[2] find().sort({ name: 1 })");
plan = winning(db.grades.find({}).sort({ name: 1 }));
printjson(plan);
check(stages(plan).join(" → ") === "COLLSCAN → SORT", "sort por name: COLLSCAN, depois SORT");
check(plan.memLimit === 104857600, "o SORT em memória tem limite de 104857600 bytes (100 MB)");

print("[3] com limit(10)");
plan = winning(db.grades.find({}).sort({ g: 1 }).limit(10));
print("    sort por g:    " + stages(plan).join(" → "));
check(stages(plan).join(" → ") === "IXSCAN → FETCH → LIMIT", "com índice: o LIMIT corta depois de 10 chaves");
plan = winning(db.grades.find({}).sort({ name: 1 }).limit(10));
print("    sort por name: " + stages(plan).join(" → ") + ", limitAmount: " + plan.limitAmount);
check(stages(plan).join(" → ") === "COLLSCAN → SORT" && plan.limitAmount === 10,
  "sem índice: o limite entra no SORT (guarda só os 10 melhores), mas o COLLSCAN continua");

print("[4] sort por g pedindo só g");
plan = winning(db.grades.find({}, { g: 1, _id: 0 }).sort({ g: 1 }));
print("    estágios: " + stages(plan).join(" → "));
check(stages(plan).join(" → ") === "IXSCAN → PROJECTION_COVERED", "o índice entrega ordenado e coberto: nenhum FETCH");
