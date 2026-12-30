// Atomicidade · MongoDB · 01: transferência tudo-ou-nada
//
// No MongoDB a escrita em UM documento já é atômica. Uma transferência
// mexe em dois documentos, e para os dois valerem juntos é preciso uma
// transação multi-documento (que exige replica set). Aqui o crédito entra
// e o débito falha (o saldo ficaria negativo, o validador $jsonSchema
// recusa com o código 121): a transação é abortada e o crédito some
// junto. Sem transação, as mesmas duas escritas deixam o crédito gravado
// sem o débito. No fim, 20 transferências simultâneas de 10 saem de uma
// conta com 50: 5 entram, 15 são desfeitas e o total não muda.
//
// Rodar: tools/run src/race_conditions/atomicity/mongodb/01_transfer_all_or_nothing.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const reset = () => {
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
};
const balance = (id) => db.ledger_accounts.findOne({ _id: id }).balance;
const total = () => db.ledger_accounts.aggregate([{ $group: { _id: null, sum: { $sum: "$balance" } } }]).next().sum;
const credit = (accounts, id, amount) => accounts.updateOne({ _id: id }, { $inc: { balance: NumberInt(amount) } });

reset();
print("[sem transação] ana tem 50 e tenta transferir 80 para bia");
check(credit(db.ledger_accounts, 2, 80).modifiedCount === 1, "o crédito em bia entra");
try {
  credit(db.ledger_accounts, 1, -80);
  check(false, "o débito deveria ter falhado");
} catch (error) {
  check(error.code === 121, "o débito em ana falha: DocumentValidationFailure (121)");
}
check(balance(2) === 180 && total() === 230, "o crédito ficou sem o débito: 80 de dinheiro que não existia");

reset();
const session = db.getMongo().startSession();
const accounts = session.getDatabase(db.getName()).ledger_accounts;

print("[com transação] a mesma transferência");
session.startTransaction();
check(credit(accounts, 2, 80).modifiedCount === 1, "o crédito em bia entra");
check(accounts.findOne({ _id: 2 }).balance === 180, "dentro da transação, bia já tem 180");
try {
  credit(accounts, 1, -80);
  check(false, "o débito deveria ter falhado");
} catch (error) {
  check(error.code === 121, "o débito em ana falha: DocumentValidationFailure (121)");
}
session.abortTransaction();
check(balance(2) === 100 && total() === 150, "o crédito de bia foi desfeito junto: o total continua 150");

print("[com transação] falha que não é erro do banco: a conta de destino não existe");
session.startTransaction();
credit(accounts, 1, -30);
check(credit(accounts, 99, 30).matchedCount === 0, "o crédito não encontra a conta 99: 0 documentos, nenhum erro");
session.abortTransaction();
check(total() === 150, "a aplicação conferiu o resultado e abortou: nada sumiu");

print("[com transação] sucesso: as duas escritas valem juntas");
session.startTransaction();
credit(accounts, 1, -30);
credit(accounts, 2, 30);
session.commitTransaction();
check(balance(1) === 20 && balance(2) === 130, "ana ficou com 20, bia com 130");

// 20 transferências de 10 ao mesmo tempo, de ana (50) para bia (100).
// withTransaction repete sozinho os erros transitórios (WriteConflict
// entre as transferências) e devolve os outros para quem chamou.
const transfer = async (from, to, amount) => {
  const transferSession = db.getMongo().startSession();
  const ledger = transferSession.getDatabase(db.getName()).ledger_accounts;
  try {
    await transferSession.withTransaction(async () => {
      await ledger.updateOne({ _id: to }, { $inc: { balance: NumberInt(amount) } });
      await sleep(10); // a aplicação trabalhando entre as duas escritas
      await ledger.updateOne({ _id: from }, { $inc: { balance: NumberInt(-amount) } });
    });
    return "transferido";
  } catch (error) {
    return error.code;
  } finally {
    await transferSession.endSession();
  }
};

const main = async () => {
  reset();
  print("[paralelo x20] transfer(1, 2, 10)");
  const results = await Promise.all([...Array(20)].map(() => transfer(1, 2, 10)));
  const done = results.filter((result) => result === "transferido").length;
  const refused = results.filter((result) => result === 121).length;
  print(`    ${done} x transferido, ${refused} x erro 121`);
  check(done === 5 && refused === 15, "só cabem 5 transferências de 10 em 50");
  check(balance(1) === 0, "ana zerou, sem ficar negativa");
  check(total() === 150, "bia recebeu só os 5 créditos que vieram com débito: o total continua 150");
};
main(); // o mongosh espera a promise da última linha do arquivo
