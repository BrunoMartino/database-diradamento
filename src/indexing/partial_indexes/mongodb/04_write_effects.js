// Índices parciais · MongoDB · 04: efeito nas escritas
//
// Uma coleção com dois índices em { status: 1 }: o cheio e o parcial
// (status = "active"). As mesmas escritas passam pelos dois, e o servidor
// conta, por índice, quantas chaves inseriu e removeu. Prova os três
// efeitos do tema:
//   1. insert fora da condição não toca o índice parcial;
//   2. todo pedido nasce ativo: esse insert grava uma chave nos dois;
//   3. update que tira o documento da condição remove a chave do parcial na
//      hora (não existe etapa de limpeza posterior, como o VACUUM).
//
// Rodar: tools/run src/indexing/partial_indexes/mongodb/04_write_effects.js

load("src/indexing/partial_indexes/mongodb/_helpers.js");

db.pi_w.drop();
const writes = db.pi_w;
writes.createIndex({ status: 1 }, { name: "pi_w_full" });
writes.createIndex({ status: 1 }, { name: "pi_w_partial", partialFilterExpression: { status: "active" } });

const orders = (first, last, status) => {
  const batch = [];
  for (let g = first; g <= last; g++) batch.push({ _id: g, customer_id: g % 20000 + 1, status, total: 10 });
  return batch;
};
const report = () => {
  const keys = keysPerIndex(writes);
  const full = indexWrites(writes, "pi_w_full");
  const partial = indexWrites(writes, "pi_w_partial");
  print(`    pi_w_full      chaves=${keys.pi_w_full}  inseridas=${full.inserted} removidas=${full.removed}`);
  print(`    pi_w_partial   chaves=${keys.pi_w_partial}  inseridas=${partial.inserted} removidas=${partial.removed}`);
  return { keys, full, partial };
};

print("\n== 1. Insert FORA da condição: 100.000 pedidos que já entram concluídos ==");
writes.insertMany(orders(1, 100000, "completed"), { ordered: false });
let now = report();
check(now.partial.inserted === 0 && now.keys.pi_w_partial === 0, "o índice parcial não recebeu nenhuma chave");
check(now.full.inserted === 100000, "o índice cheio recebeu 100.000");

print("\n== 2. Insert DENTRO da condição: 100.000 pedidos que nascem ativos ==");
writes.insertMany(orders(100001, 200000, "active"), { ordered: false });
now = report();
check(now.partial.inserted === 100000 && now.full.inserted === 200000,
  "quem nasce ativo grava uma chave no parcial e uma no cheio: aqui o parcial não alivia o insert");

print("\n== 3. Update que tira o documento da condição: 50.000 ativos viram concluídos ==");
writes.updateMany({ _id: { $gt: 100000, $lte: 150000 } }, { $set: { status: "completed" } });
now = report();
check(now.partial.removed === 50000 && now.partial.inserted === 100000,
  "no parcial: 50.000 chaves removidas e nenhuma inserida");
check(now.keys.pi_w_partial === 50000, "o parcial já tem só as 50.000 chaves dos pedidos que continuam ativos");
check(now.full.removed === 50000 && now.full.inserted === 250000 && now.keys.pi_w_full === 200000,
  "no cheio: a chave antiga sai e a nova entra (50.000 remoções + 50.000 inserções)");

db.pi_w.drop();
