// EXPLAIN · MongoDB · 02: plano vencedor e planos rejeitados
//
// Quando mais de um índice serve à query, o MongoDB monta um plano por
// índice candidato. O queryPlanner mostra o vencedor (winningPlan) e os
// descartados (rejectedPlans). A escolha não usa estatística da coleção:
// os candidatos rodam de verdade por um trecho curto, em disputa, e vence
// o que rende mais. Por isso não existe o "rows estimado" do PostgreSQL e
// do MySQL. O modo "allPlansExecution" mostra essa disputa.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain/mongodb/02_winning_and_rejected.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const indexOf = (plan) => (plan.inputStage ? indexOf(plan.inputStage) : plan.indexName);

print("[1] um índice só serve: nada a rejeitar");
let planner = db.grades.find({ g: 50 }).explain("queryPlanner").queryPlanner;
print(`    vencedor: ${indexOf(planner.winningPlan)}, rejeitados: ${planner.rejectedPlans.length}`);
check(planner.rejectedPlans.length === 0, "um candidato, nenhum plano rejeitado");

print("[2] dois índices servem: g = 50 (índice g_1) e _id < 1000 (índice _id_)");
planner = db.grades.find({ g: 50, _id: { $lt: 1000 } }).explain("queryPlanner").queryPlanner;
print(`    vencedor: ${indexOf(planner.winningPlan)}`);
print(`    rejeitados: ${planner.rejectedPlans.map(indexOf).join(", ")}`);
printjson(planner.winningPlan);
check(planner.rejectedPlans.length === 1, "dois candidatos: um vencedor, um rejeitado");
check(indexOf(planner.winningPlan) === "_id_" && indexOf(planner.rejectedPlans[0]) === "g_1",
  "venceu o índice _id_ (999 chaves) contra g_1 (cerca de 100 mil chaves)");
check(planner.winningPlan.filter.g.$eq === 50, "a condição que ficou fora do índice vira filter no FETCH");

print("[3] a disputa: explain('allPlansExecution') mostra o trecho que cada candidato rodou");
const trial = db.grades.find({ g: 50, _id: { $lt: 1000 } }).explain("allPlansExecution").executionStats.allPlansExecution;
trial.forEach((candidate) => {
  const scan = candidate.executionStages.inputStage;
  print(`    ${scan.indexName}: ${candidate.totalKeysExamined} chaves examinadas, ${candidate.nReturned} documentos devolvidos, ` +
        `terminou a query no teste: ${candidate.executionStages.isEOF === 1 ? "sim" : "não"}`);
});
check(trial.length === 2, "os dois candidatos foram executados no teste");
const byIndex = Object.fromEntries(trial.map((candidate) => [candidate.executionStages.inputStage.indexName, candidate]));
check(byIndex["_id_"].executionStages.isEOF === 1 && byIndex["g_1"].executionStages.isEOF === 0,
  "o plano por _id_ terminou a query inteira dentro do teste; o plano por g_1 não: por isso _id_ venceu");
