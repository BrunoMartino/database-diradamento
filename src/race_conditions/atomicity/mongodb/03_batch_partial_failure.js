// Atomicidade · MongoDB · 03: lote com falha parcial
//
// Dados que não são estoque, carga, dinheiro nem documento fiscal podem
// entrar em lote, onde a falha de um item não mata o lote. A regra: cada
// item tem até 3 tentativas; se as 3 falham, o erro vai para um log e o
// lote segue para o próximo item; no fim a resposta traz o total, os
// sucessos, as falhas e o log de cada falha.
//
// No MongoDB um erro aborta a transação inteira e não há savepoint
// (exemplo 02), então o lote não pode ser uma transação só. Cada item vira
// a sua unidade atômica. A forma natural é modelar o item como UM
// documento (o contato com as etiquetas embutidas): a escrita de um
// documento é atômica sozinha, sem transação. Quando o item precisa mesmo
// de dois documentos, cada tentativa é uma transação própria.
//
// O lote de exemplo tem 6 itens:
//   1, 3, 6  entram na primeira tentativa
//   2        e-mail repetido: falha nas 3 tentativas (11000)
//   4        etiqueta inválida: o validador recusa o documento (121); nada do item fica
//   5        falha transitória simulada nas 2 primeiras tentativas, entra na terceira
//
// Rodar: tools/run src/race_conditions/atomicity/mongodb/03_batch_partial_failure.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.contacts.drop();
db.createCollection("contacts", {
  validator: { $jsonSchema: {
    bsonType: "object",
    required: ["email", "name", "tags"],
    properties: { tags: { bsonType: "array", items: { enum: ["lead", "customer", "partner"] } } },
  } },
});
db.contacts.createIndex({ email: 1 }, { unique: true });
db.contact_import_errors.drop();

// failFirst simula um erro transitório (timeout, queda de conexão)
const batch = [
  { email: "ana@example.com", name: "Ana", tags: ["lead"] },
  { email: "ana@example.com", name: "Ana 2", tags: ["lead"] },
  { email: "bia@example.com", name: "Bia", tags: ["customer"] },
  { email: "caio@example.com", name: "Caio", tags: ["vip"] },
  { email: "dani@example.com", name: "Dani", tags: ["partner"], failFirst: 2 },
  { email: "edu@example.com", name: "Edu", tags: ["lead"] },
];

const MAX_ATTEMPTS = 3;
const runContactImport = (batchId, items) => {
  const summary = { total: items.length, succeeded: 0, failed: 0, errors: [] };
  items.forEach((item, index) => {
    const { failFirst = 0, ...contact } = item;
    let lastError = null;
    let attempts = 0;
    while (attempts < MAX_ATTEMPTS) {
      attempts += 1;
      try {
        if (attempts <= failFirst) throw Object.assign(new Error("falha transitória simulada"), { code: "simulada" });
        db.contacts.insertOne(contact); // um documento: atômico sozinho
        lastError = null;
        break;
      } catch (error) {
        lastError = error;
      }
    }
    if (lastError === null) {
      summary.succeeded += 1;
    } else {
      summary.failed += 1;
      const entry = { batchId, position: index + 1, attempts, code: lastError.code, message: lastError.message.split(" collection:")[0] };
      db.contact_import_errors.insertOne(entry); // o log fica guardado...
      summary.errors.push({ position: entry.position, attempts, code: entry.code, message: entry.message }); // ...e volta na resposta
    }
  });
  return summary;
};

print("[app] runContactImport(1, lote de 6 itens)");
const summary = runContactImport(1, batch);
printjson(summary);
check(summary.total === 6 && summary.succeeded === 4 && summary.failed === 2, "a resposta do lote: 6 itens, 4 sucessos, 2 falhas");
check(summary.errors.map((entry) => entry.position).join() === "2,4", "o log traz cada falha: itens 2 e 4");
check(summary.errors.every((entry) => entry.attempts === 3), "os dois itens que falharam gastaram as 3 tentativas");
check(summary.errors[0].code === 11000 && summary.errors[1].code === 121, "item 2: chave duplicada (11000); item 4: validação (121)");
check(db.contact_import_errors.countDocuments({ batchId: 1 }) === 2, "o log também ficou gravado em contact_import_errors");
check(db.contacts.countDocuments() === 4, "entraram os itens 1, 3, 5 e 6");
check(db.contacts.countDocuments({ email: "caio@example.com" }) === 0, "o item 4 é tudo-ou-nada: nada dele ficou");
check(db.contacts.findOne({ email: "dani@example.com" }).tags[0] === "partner", "o item 5 entrou na terceira tentativa, completo");

// Quando o item precisa de dois documentos, cada tentativa é uma transação.
db.contacts.deleteMany({});
db.contact_tags.drop();
db.createCollection("contact_tags", {
  validator: { $jsonSchema: { bsonType: "object", required: ["email", "tag"], properties: { tag: { enum: ["lead", "customer", "partner"] } } } },
});
const session = db.getMongo().startSession();
const database = session.getDatabase(db.getName());
const importAsTwoDocuments = (item) => {
  let lastError = null;
  for (let attempts = 1; attempts <= MAX_ATTEMPTS; attempts += 1) {
    session.startTransaction();
    try {
      database.contacts.insertOne({ email: item.email, name: item.name, tags: [] });
      database.contact_tags.insertOne({ email: item.email, tag: item.tags[0] });
      session.commitTransaction();
      return { ok: true, attempts };
    } catch (error) {
      lastError = error;
      try { session.abortTransaction(); } catch (ignored) { /* o servidor já tinha abortado */ }
    }
  }
  return { ok: false, attempts: MAX_ATTEMPTS, code: lastError.code };
};

print("[app] o item 4 como dois documentos, numa transação por tentativa");
const outcome = importAsTwoDocuments(batch[3]);
check(!outcome.ok && outcome.attempts === 3 && outcome.code === 121, "falhou nas 3 tentativas: a etiqueta é inválida (121)");
check(db.contacts.countDocuments({ email: "caio@example.com" }) === 0, "o contato, que tinha entrado antes da etiqueta, foi desfeito em cada tentativa");
check(importAsTwoDocuments(batch[0]).ok && db.contact_tags.countDocuments({ email: "ana@example.com" }) === 1,
  "um item válido entra com os dois documentos");
