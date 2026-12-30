// Isolamento · MongoDB · 04: write skew
//
// Write skew: duas transações leem o mesmo conjunto de documentos, cada
// uma decide com base nele e grava num documento DIFERENTE. Aqui a regra é
// "pelo menos um médico de plantão": ana e bia estão de plantão, as duas
// pedem para sair ao mesmo tempo, cada uma confere que há 2 de plantão e
// sai. A transação do MongoDB só detecta conflito entre escritas no mesmo
// documento: as duas commitam e ninguém fica de plantão. Não existe nível
// SERIALIZABLE para pedir. A saída é fazer as duas transações escreverem
// num mesmo documento (aqui, o do plantão), para que o conflito exista.
//
// Rodar: tools/run src/race_conditions/isolation/mongodb/04_write_skew.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

const reset = () => {
  db.oncall_doctors.drop();
  db.oncall_doctors.insertMany([{ _id: "ana", onCall: true }, { _id: "bia", onCall: true }]);
  db.oncall_shifts.drop();
  db.oncall_shifts.insertOne({ _id: "hoje", changes: 0 });
};
reset();

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const databaseA = sessionA.getDatabase(db.getName());
const databaseB = sessionB.getDatabase(db.getName());

print("[A] e [B] abrem transação e conferem quantos estão de plantão");
sessionA.startTransaction();
sessionB.startTransaction();
check(databaseA.oncall_doctors.countDocuments({ onCall: true }) === 2, "ana vê 2 de plantão: pode sair");
check(databaseB.oncall_doctors.countDocuments({ onCall: true }) === 2, "bia vê 2 de plantão: pode sair");

print("[A] ana sai; [B] bia sai");
databaseA.oncall_doctors.updateOne({ _id: "ana" }, { $set: { onCall: false } });
databaseB.oncall_doctors.updateOne({ _id: "bia" }, { $set: { onCall: false } });
sessionA.commitTransaction();
sessionB.commitTransaction();
print("    as duas transações commitaram sem erro: documentos diferentes");
check(db.oncall_doctors.countDocuments({ onCall: true }) === 0, "ninguém de plantão: a regra foi quebrada");

// A saída: toda transação que mexe no plantão escreve primeiro no documento do plantão.
reset();
print("[A] e [B] de novo, agora escrevendo primeiro no documento do plantão");
sessionA.startTransaction();
databaseA.oncall_shifts.updateOne({ _id: "hoje" }, { $inc: { changes: 1 } });
check(databaseA.oncall_doctors.countDocuments({ onCall: true }) === 2, "ana vê 2 de plantão");

sessionB.startTransaction();
try {
  databaseB.oncall_shifts.updateOne({ _id: "hoje" }, { $inc: { changes: 1 } });
  check(false, "B deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "bia recebe WriteConflict (112) antes de conferir qualquer coisa");
  sessionB.abortTransaction();
}

databaseA.oncall_doctors.updateOne({ _id: "ana" }, { $set: { onCall: false } });
sessionA.commitTransaction();

print("[B] repete a transação");
sessionB.startTransaction();
databaseB.oncall_shifts.updateOne({ _id: "hoje" }, { $inc: { changes: 1 } });
check(databaseB.oncall_doctors.countDocuments({ onCall: true }) === 1, "agora bia vê que só ela está de plantão: não sai");
sessionB.abortTransaction();
check(db.oncall_doctors.countDocuments({ onCall: true }) === 1, "a regra continua valendo");
