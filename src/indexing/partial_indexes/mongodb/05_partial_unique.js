// Índices parciais · MongoDB · 05: unicidade só dentro da condição
//
// unique + partialFilterExpression garante a regra só para os documentos
// que entram no índice. Aqui: e-mail único entre as contas vivas
// (deleted_at: null); contas apagadas de forma lógica saem do índice e
// podem repetir o e-mail.
//
// Rodar: tools/run src/indexing/partial_indexes/mongodb/05_partial_unique.js

load("src/indexing/partial_indexes/mongodb/_helpers.js");

db.pi_accounts.drop();
const accounts = db.pi_accounts;
accounts.createIndex({ email: 1 }, { name: "pi_accounts_email_live", unique: true, partialFilterExpression: { deleted_at: null } });

// Devolve o código do erro da escrita, ou null se ela passou.
const errorCode = (write) => { try { write(); return null; } catch (error) { return error.code; } };

accounts.insertOne({ _id: 1, email: "ana@example.com", deleted_at: null });
print("[1] segunda conta viva com o mesmo e-mail");
check(errorCode(() => accounts.insertOne({ _id: 2, email: "ana@example.com", deleted_at: null })) === 11000,
  "erro 11000 (DuplicateKey): o índice barra");

print("[2] a conta 1 é apagada de forma lógica e o e-mail fica livre");
accounts.updateOne({ _id: 1 }, { $set: { deleted_at: new Date() } });
check(errorCode(() => accounts.insertOne({ _id: 2, email: "ana@example.com", deleted_at: null })) === null,
  "a conta nova entra");

print("[3] a conta nova também é apagada");
accounts.updateOne({ _id: 2 }, { $set: { deleted_at: new Date() } });
check(accounts.countDocuments({ email: "ana@example.com", deleted_at: { $ne: null } }) === 2,
  "duas contas apagadas com o mesmo e-mail: fora do índice não há unicidade");

print("[4] uma terceira conta viva entra; restaurar uma apagada faria duas vivas");
accounts.insertOne({ _id: 3, email: "ana@example.com", deleted_at: null });
check(errorCode(() => accounts.updateOne({ _id: 1 }, { $set: { deleted_at: null } })) === 11000,
  "erro 11000 também no update que traria o documento de volta para a condição");

db.pi_accounts.drop();
