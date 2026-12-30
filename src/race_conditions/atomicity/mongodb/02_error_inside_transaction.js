// Atomicidade · MongoDB · 02: o que sobra da transação depois de um erro
//
// No MongoDB um erro numa operação aborta a transação no servidor. Dali
// em diante qualquer operação, e também o commit, falha com
// NoSuchTransaction (251): não existe "commitar o que deu certo", e não
// existe savepoint para salvar uma parte. É o comportamento do PostgreSQL
// sem a saída do SAVEPOINT.
//
// Fora de transação, insertMany NÃO é tudo-ou-nada:
//   ordered: true (o padrão)  para no primeiro erro; o que entrou antes fica
//   ordered: false            tenta todos; entram os válidos e o erro lista cada falha
// Dentro de transação, o mesmo insertMany é tudo-ou-nada.
//
// Rodar: tools/run src/race_conditions/atomicity/mongodb/02_error_inside_transaction.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.ledger_accounts.drop();
db.createCollection("ledger_accounts", {
  validator: { $jsonSchema: {
    bsonType: "object",
    required: ["owner", "balance"],
    properties: { balance: { bsonType: "int", minimum: 0 } },
  } },
});
db.ledger_accounts.insertMany([
  { _id: 1, owner: "ana", balance: NumberInt(50) },
  { _id: 2, owner: "bia", balance: NumberInt(100) },
]);

const session = db.getMongo().startSession();
const accounts = session.getDatabase(db.getName()).ledger_accounts;
const codeOf = (action) => { try { action(); return "ok"; } catch (error) { return error.code; } };

print("[transação] o crédito entra, o débito falha");
session.startTransaction();
accounts.updateOne({ _id: 2 }, { $inc: { balance: NumberInt(80) } });
check(codeOf(() => accounts.updateOne({ _id: 1 }, { $inc: { balance: NumberInt(-80) } })) === 121,
  "o débito falha: DocumentValidationFailure (121)");
check(codeOf(() => accounts.findOne({ _id: 2 })) === 251,
  "a transação foi abortada pelo servidor: nem uma leitura passa (NoSuchTransaction, 251)");
check(codeOf(() => session.commitTransaction()) === 251,
  "a aplicação 'esquece' de tratar o erro e manda commit: também 251");
check(db.ledger_accounts.findOne({ _id: 2 }).balance === 100, "nada foi gravado: o crédito não ficou sem o débito");

const emails = (list) => list.map((email) => ({ email }));
const batch = emails(["ana@example.com", "bia@example.com", "ana@example.com", "caio@example.com", "bia@example.com"]);
const resetContacts = () => {
  db.contacts.drop();
  db.contacts.createIndex({ email: 1 }, { unique: true });
};

print("[fora de transação] insertMany de 5 documentos, o 3º e o 5º com e-mail repetido");
resetContacts();
try {
  db.contacts.insertMany(batch);
  check(false, "insertMany deveria ter falhado");
} catch (error) {
  check(error.code === 11000 && error.writeErrors.length === 1, "ordered: true para no primeiro erro (11000, no item de índice 2)");
}
check(db.contacts.countDocuments() === 2, "ficaram os 2 que entraram antes do erro; o 4º, válido, nem foi tentado");

resetContacts();
try {
  db.contacts.insertMany(batch, { ordered: false });
  check(false, "insertMany deveria ter falhado");
} catch (error) {
  const failed = error.writeErrors.map((writeError) => writeError.err.index);
  print(`    inseridos: ${error.result.insertedCount}; falhas nos índices ${failed.join(" e ")}, código ${error.writeErrors[0].err.code}`);
  check(error.result.insertedCount === 3 && failed.join() === "2,4", "ordered: false tenta todos e lista cada falha");
}
check(db.contacts.countDocuments() === 3, "ficaram os 3 válidos");

print("[dentro de transação] o mesmo insertMany");
resetContacts();
const contacts = session.getDatabase(db.getName()).contacts;
session.startTransaction();
check(codeOf(() => contacts.insertMany(batch, { ordered: false })) === 11000, "o insertMany falha com 11000");
check(codeOf(() => session.commitTransaction()) === 251, "e a transação já está abortada (251)");
check(db.contacts.countDocuments() === 0, "tudo-ou-nada: nenhum documento ficou");
