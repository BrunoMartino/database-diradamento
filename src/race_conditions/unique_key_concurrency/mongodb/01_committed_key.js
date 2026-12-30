// Chave única e concorrência · MongoDB · 01: chave já commitada
//
// O _id de toda coleção tem um índice único que não pode ser removido. Uma
// conexão insere o _id 1 com sucesso; a segunda tenta o mesmo _id e recebe
// DuplicateKey (código 11000, mensagem "E11000 duplicate key error") na
// hora, e é forçada a tentar de novo com outro _id. Com 20 inserts no
// mesmo instante disputando o mesmo _id, um vence e 19 recebem o erro. No
// fim, claimNextTicket faz o papel da aplicação que trata o erro com
// retry: 20 clientes, 20 _ids diferentes, nenhum duplicado.
//
// Rodar: tools/run src/race_conditions/unique_key_concurrency/mongodb/01_committed_key.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

db.tickets.drop();

print("[A] insere o _id 1: sucesso imediato");
check(db.tickets.insertOne({ _id: 1, owner: "ana" }).insertedId === 1, "A inseriu o _id 1");

print("[B] tenta o mesmo _id");
try {
  db.tickets.insertOne({ _id: 1, owner: "bia" });
  check(false, "B deveria ter recebido chave duplicada");
} catch (error) {
  print("    " + error.message.split(" collection")[0]);
  check(error.code === 11000, "B recebe DuplicateKey (11000) na hora");
}

print("[B] o erro é tratável: repete com o próximo _id");
check(db.tickets.insertOne({ _id: 2, owner: "bia" }).insertedId === 2, "B inseriu o _id 2");

// O retry do lado de quem perde: calcula o próximo _id livre, "pensa"
// 10 ms, tenta inserir e, se a chave já foi tomada, calcula de novo.
const claimNextTicket = async (owner) => {
  for (let attempts = 1; ; attempts += 1) {
    const last = await db.tickets.find().sort({ _id: -1 }).limit(1).toArray();
    const id = (last.length ? last[0]._id : 0) + 1;
    await sleep(10); // a aplicação trabalhando entre calcular e inserir
    try {
      await db.tickets.insertOne({ _id: id, owner });
      return { id, attempts };
    } catch (error) {
      if (error.code !== 11000) throw error; // só a chave duplicada se trata com retry
    }
  }
};

// Insere e devolve "ok" ou o código do erro.
const tryInsert = async (doc) => {
  try { await db.tickets.insertOne(doc); return "ok"; } catch (error) { return error.code; }
};

const main = async () => {
  print("[paralelo x20] insertOne({ _id: 3 })");
  const codes = await Promise.all([...Array(20)].map((_, i) => tryInsert({ _id: 3, owner: "cliente " + (i + 1) })));
  const won = codes.filter((code) => code === "ok").length;
  const duplicated = codes.filter((code) => code === 11000).length;
  print(`    ${won} sem erro, ${duplicated} x erro 11000`);
  check(won === 1 && duplicated === 19, "um vencedor, 19 erros de chave duplicada");
  check(await db.tickets.countDocuments({ _id: 3 }) === 1, "o _id 3 existe uma vez só");

  print("[paralelo x20] claimNextTicket");
  const claims = await Promise.all([...Array(20)].map((_, i) => claimNextTicket("cliente " + (i + 1))));
  const attempts = claims.reduce((sum, claim) => sum + claim.attempts, 0);
  print(`    _ids entregues: ${claims.map((claim) => claim.id).sort((a, b) => a - b).join(", ")}`);
  print(`    ${attempts} tentativas para 20 clientes`);
  check(new Set(claims.map((claim) => claim.id)).size === 20, "20 clientes, 20 _ids diferentes");
  check(attempts > 20, "quem perdeu a disputa repetiu: mais tentativas do que clientes");
};
main(); // o mongosh espera a promise da última linha do arquivo
