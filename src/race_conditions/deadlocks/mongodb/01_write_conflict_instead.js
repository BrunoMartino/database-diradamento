// Deadlocks · MongoDB · 01: não há ciclo de espera, há WriteConflict
//
// Os mesmos dois pedidos em ordem inversa. No MongoDB uma transação não
// fica esperando o documento que outra transação escreveu: recebe
// WriteConflict (112) na hora. Sem espera não há ciclo, e sem ciclo não há
// deadlock para detectar. O servidor aborta a transação que recebeu o
// erro e solta o que ela segurava; a outra segue. O conflito vem marcado
// como transitório: a resposta certa é repetir a transação inteira.
//
// Rodar: tools/run src/race_conditions/deadlocks/mongodb/01_write_conflict_instead.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.products.drop();
db.products.insertMany([
  { _id: 1, name: "keyboard", stock: 10 },
  { _id: 2, name: "mouse", stock: 10 },
]);

const sessionA = db.getMongo().startSession();
const sessionB = db.getMongo().startSession();
const productsA = sessionA.getDatabase(db.getName()).products;
const productsB = sessionB.getDatabase(db.getName()).products;
const takeOne = (products, id) => products.updateOne({ _id: id }, { $inc: { stock: -1 } });

print("[A] pedido A: produto 1, depois produto 2");
sessionA.startTransaction();
takeOne(productsA, 1);
print("[B] pedido B: produto 2, depois produto 1");
sessionB.startTransaction();
takeOne(productsB, 2);

print("[A] quer o produto 2, que B escreveu");
try {
  takeOne(productsA, 2);
  check(false, "A deveria ter recebido WriteConflict");
} catch (error) {
  check(error.code === 112, "A não espera: recebe WriteConflict (112) na hora");
  check(error.hasErrorLabel("TransientTransactionError"), "erro transitório: repetir a transação inteira");
}

print("[B] quer o produto 1, que A tinha escrito (A ainda não chamou abortTransaction)");
check(takeOne(productsB, 1).modifiedCount === 1, "B passa: o servidor já abortou A e soltou o produto 1");
sessionB.commitTransaction();

print("[A] tenta confirmar o que sobrou");
try {
  sessionA.commitTransaction();
  check(false, "o commit de A deveria falhar");
} catch (error) {
  check(error.code === 251, "NoSuchTransaction (251): a transação de A já não existe no servidor");
}

const stocks = db.products.find().sort({ _id: 1 }).toArray().map((p) => p.stock).join("/");
check(stocks === "9/9", "só o pedido B foi gravado, inteiro: " + stocks);

print("[A] repete a transação do início");
sessionA.startTransaction();
takeOne(productsA, 1);
takeOne(productsA, 2);
sessionA.commitTransaction();
check(db.products.find().sort({ _id: 1 }).toArray().map((p) => p.stock).join("/") === "8/8", "agora os dois pedidos entraram");
