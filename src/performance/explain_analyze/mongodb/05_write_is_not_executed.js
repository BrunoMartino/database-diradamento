// EXPLAIN ANALYZE · MongoDB · 05: em escrita, o explain não grava
//
// Diferença para o PostgreSQL: o explain de um update, mesmo em modo
// "executionStats", roda a parte de leitura e NÃO aplica a escrita. O
// estágio UPDATE informa nWouldModify (quantos documentos seriam
// alterados) no lugar de alterar. Não há o que desfazer.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/explain_analyze/mongodb/05_write_is_not_executed.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const before = db.grades.findOne({ _id: 1 }).g;
print(`[1] nota do _id 1 antes: ${before}`);

print("[2] explain de updateMany({ _id: { $lte: 1000 } }, { $inc: { g: 1 } }) em modo executionStats");
const explained = db.runCommand({
  explain: { update: "grades", updates: [{ q: { _id: { $lte: 1000 } }, u: { $inc: { g: 1 } }, multi: true }] },
  verbosity: "executionStats",
});
const update = explained.executionStats.executionStages;
print(`    estágio ${update.stage}: nMatched ${update.nMatched}, nWouldModify ${update.nWouldModify}; ` +
      `totalDocsExamined ${explained.executionStats.totalDocsExamined}, executionTimeMillis ${explained.executionStats.executionTimeMillis}`);
check(update.stage === "UPDATE" && update.nMatched === 1000 && update.nWouldModify === 1000,
  "o plano foi executado até achar os 1000 documentos que seriam alterados");

const after = db.grades.findOne({ _id: 1 }).g;
print(`[3] nota do _id 1 depois: ${after}`);
check(after === before, "nenhum documento foi alterado");
