// EXPLAIN · MongoDB · 01: explain("queryPlanner")
//
// explain("queryPlanner") devolve o plano que o MongoDB escolheu, sem
// executar a query. O plano é uma árvore de estágios: cada estágio recebe
// documentos do inputStage de dentro. Lê-se de dentro para fora, como o
// plano do PostgreSQL se lê de baixo para cima.
//   COLLSCAN         lê a coleção inteira (o Seq Scan)
//   IXSCAN           percorre um índice
//   FETCH            busca o documento apontado pelo índice (o salto ao heap)
//   EXPRESS_IXSCAN   busca por igualdade em _id, pelo caminho expresso do MongoDB 8
// Não há custo nem estimativa de linhas: o MongoDB não escolhe plano por
// estatística (exemplo 02).
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain/mongodb/01_query_planner.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

// Os estágios do plano vencedor, do mais interno para o mais externo.
const stages = (stage) => (stage.inputStage ? [...stages(stage.inputStage), stage.stage] : [stage.stage]);
const winning = (cursor) => cursor.explain("queryPlanner").queryPlanner.winningPlan;

print("[1] db.grades.find({}): sem filtro");
let plan = winning(db.grades.find({}));
printjson(plan);
check(stages(plan).join(" → ") === "COLLSCAN", "sem filtro: COLLSCAN, a coleção inteira");

print("[2] db.grades.find({ name: ... }): filtro em campo sem índice");
plan = winning(db.grades.find({ name: "d1524adbbd8eed2bf4" }));
printjson(plan);
check(plan.stage === "COLLSCAN" && plan.filter !== undefined, "COLLSCAN com filter: lê tudo para devolver pouco");

print("[3] db.grades.find({ g: 50 }): filtro em campo com índice");
plan = winning(db.grades.find({ g: 50 }));
print("    estágios: " + stages(plan).join(" → "));
print("    índice: " + plan.inputStage.indexName + ", limites: " + JSON.stringify(plan.inputStage.indexBounds));
check(stages(plan).join(" → ") === "IXSCAN → FETCH", "IXSCAN no índice de g, depois FETCH do documento");

print("[4] db.grades.find({ _id: 10 }): busca pela chave");
plan = winning(db.grades.find({ _id: 10 }));
printjson(plan);
check(plan.stage === "EXPRESS_IXSCAN" && plan.indexName === "_id_", "EXPRESS_IXSCAN no índice _id_");

print("[5] o que o explain NÃO traz");
const planner = db.grades.find({ g: 50 }).explain("queryPlanner").queryPlanner;
const text = JSON.stringify(planner);
check(!/cost|rows|nReturned|estimate/i.test(text), "nenhum campo de custo ou de estimativa de linhas no queryPlanner");
