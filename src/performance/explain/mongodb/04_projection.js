// EXPLAIN · MongoDB · 04: projeção, o "selecione só o que precisa"
//
// O find sem projeção é o SELECT *: devolve o documento inteiro. O explain
// não mostra largura em bytes, mas mostra o efeito da projeção no plano:
// se tudo o que a query pede está no índice, o estágio FETCH some e entra
// PROJECTION_COVERED (o Index Only Scan). O tamanho do que viaja se mede
// com bsonsize.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain/mongodb/04_projection.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const stages = (stage) => (stage.inputStage ? [...stages(stage.inputStage), stage.stage] : [stage.stage]);
const winning = (cursor) => cursor.explain("queryPlanner").queryPlanner.winningPlan;

print("[1] find({ g: 50 }): documento inteiro");
let plan = winning(db.grades.find({ g: 50 }));
print("    estágios: " + stages(plan).join(" → "));
check(stages(plan).includes("FETCH"), "sem projeção: FETCH busca cada documento");

print("[2] find({ g: 50 }, { g: 1, _id: 0 }): só o campo do índice");
plan = winning(db.grades.find({ g: 50 }, { g: 1, _id: 0 }));
print("    estágios: " + stages(plan).join(" → "));
check(stages(plan).join(" → ") === "IXSCAN → PROJECTION_COVERED", "projeção coberta pelo índice: nenhum FETCH");

print("[3] find({ g: 50 }, { g: 1 }): o _id vem por padrão e não está no índice de g");
plan = winning(db.grades.find({ g: 50 }, { g: 1 }));
print("    estágios: " + stages(plan).join(" → "));
check(stages(plan).includes("FETCH"), "esquecer o _id: 0 traz o FETCH de volta");

print("[4] bytes devolvidos para os mesmos 100 mil documentos");
const size = (projection) => {
  let bytes = 0;
  db.grades.find({ _id: { $lte: 100000 } }, projection).forEach((doc) => { bytes += bsonsize(doc); });
  return bytes;
};
const whole = size({});
const onlyId = size({ _id: 1 });
print(`    documento inteiro: ${whole} bytes; só o _id: ${onlyId} bytes (${(whole / onlyId).toFixed(1)} vezes menos)`);
check(whole > 3 * onlyId, "o documento inteiro pesa mais de 3 vezes a projeção só do _id");
