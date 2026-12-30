// VACUUM · MongoDB · 02: transação aberta tem prazo
//
// O equivalente do Experimento 3 do PostgreSQL. Uma transação aberta lê um
// retrato do momento em que começou, e o servidor precisa guardar as
// versões antigas enquanto ela existir. A diferença: o MongoDB não deixa a
// transação segurar isso para sempre. Ao passar de
// transactionLifetimeLimitSeconds (60 segundos por padrão), o servidor a
// aborta sozinho.
//
// Para não esperar 60 segundos, o exemplo baixa o limite para 3 segundos e
// devolve o valor original no fim.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/vacuum/mongodb/02_transaction_lifetime_limit.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.grades_churn.drop();
db.grades.aggregate([{ $match: { _id: { $lte: 1000 } } }, { $out: "grades_churn" }]);

const original = db.adminCommand({ getParameter: 1, transactionLifetimeLimitSeconds: 1 }).transactionLifetimeLimitSeconds;
print(`[1] transactionLifetimeLimitSeconds: ${original}`);
check(original === 60, "o limite padrão de vida de uma transação é 60 segundos");

db.adminCommand({ setParameter: 1, transactionLifetimeLimitSeconds: 3 });
try {
  const sessionA = db.getMongo().startSession();
  const churnA = sessionA.getDatabase(db.getName()).grades_churn;

  print("[A] abre a transação, lê a nota do _id 1 e fica parada");
  sessionA.startTransaction();
  const before = churnA.findOne({ _id: 1 }).g;
  print("    nota: " + before);

  print("[B] fora da transação, a nota é alterada");
  db.grades_churn.updateOne({ _id: 1 }, { $inc: { g: 1 } });
  check(db.grades_churn.findOne({ _id: 1 }).g === before + 1, `para todo mundo a nota já é ${before + 1}`);
  check(churnA.findOne({ _id: 1 }).g === before, `para A continua ${before}: a versão antiga está guardada para ela`);

  print("[A] continua parada; o servidor aborta a transação quando o limite (3 s neste exemplo) estoura");
  let aborted = null;
  for (let seconds = 1; seconds <= 30 && aborted === null; seconds++) {
    sleep(1000);
    try { churnA.findOne({ _id: 1 }); } catch (error) { aborted = { seconds, error }; }
  }
  check(aborted !== null, "a transação foi abortada pelo servidor");
  print(`    depois de ${aborted.seconds} s: ${aborted.error.codeName} (${aborted.error.code})`);
  check(aborted.error.code === 251, "o erro é NoSuchTransaction (251): a transação não existe mais");
} finally {
  db.adminCommand({ setParameter: 1, transactionLifetimeLimitSeconds: original });
}
check(db.adminCommand({ getParameter: 1, transactionLifetimeLimitSeconds: 1 }).transactionLifetimeLimitSeconds === original,
  "o limite voltou ao valor original");
db.grades_churn.drop();
