// Índices compostos · MongoDB · 03: a regra ESR (Equality, Sort, Range)
//
// A documentação do MongoDB dá à ordem das colunas o nome de regra ESR:
// primeiro os campos de igualdade, depois o campo do sort, por último o campo
// de faixa. Quatro medições, sempre em chaves de índice examinadas:
//   1. entre dois campos de igualdade, a ordem não muda a consulta que usa os
//      dois; muda quais outras consultas reaproveitam o prefixo;
//   2. sort antes da faixa: o banco lê em ordem e para no limit;
//   3. a exceção: faixa muito seletiva rende mais antes do sort;
//   4. com duas faixas, a ordem delas define quantas chaves são examinadas.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/composite_indexes/mongodb/03_esr.js

load("src/indexing/composite_indexes/mongodb/_helpers.js");
dropIndexes(db.ci_orders);

print("== 1. igualdade + igualdade: { customer_id, status } contra { status, customer_id } ==");
db.ci_orders.createIndex({ customer_id: 1, status: 1 });
const bothCs = run(db.ci_orders, { customer_id: 42, status: "paid" });
const customerCs = run(db.ci_orders, { customer_id: 42 });
dropIndexes(db.ci_orders);
db.ci_orders.createIndex({ status: 1, customer_id: 1 });
const bothSc = run(db.ci_orders, { customer_id: 42, status: "paid" });
const customerSc = run(db.ci_orders, { customer_id: 42 });
dropIndexes(db.ci_orders);
print(`  customer_id = 42 e status = paid:  { customer_id, status } ${bothCs.keys} chaves | { status, customer_id } ${bothSc.keys} chaves`);
print(`  só customer_id = 42:               { customer_id, status } ${customerCs.keys} chaves | { status, customer_id } ${customerSc.plan}, ${customerSc.docs} documentos`);
check(bothCs.keys === 30 && bothSc.keys === 30, "para a consulta com as duas igualdades, a ordem entre elas não muda o custo");
check(customerCs.keys === 50 && customerSc.plan === "COLLSCAN",
      "o que muda é o reaproveitamento: sem customer_id na frente, a consulta só por cliente vira COLLSCAN");

const wide = { status: "paid", total: { $gte: 500 } };       // metade dos pedidos
const narrow = { status: "paid", total: { $gte: 999.8 } };   // 0,01% dos pedidos
const twoRanges = { status: "paid", total: { $gte: 500 }, created_at: { $gte: ISODate("2026-12-31") } };
const latest = { sort: { created_at: -1 }, limit: 20 };

print("== 2. sort antes da faixa: status = paid, total >= 500 (metade), sort created_at desc, limit 20 ==");
print("-- índice { status, total, created_at }: igualdade, FAIXA, sort");
db.ci_orders.createIndex({ status: 1, total: 1, created_at: 1 });
const wideErs = run(db.ci_orders, wide, latest);
const narrowErs = run(db.ci_orders, narrow, latest);
const twoRangesTotalFirst = run(db.ci_orders, twoRanges);
show("total >= 500", wideErs);
dropIndexes(db.ci_orders);
print("-- índice { status, created_at, total }: igualdade, SORT, faixa");
db.ci_orders.createIndex({ status: 1, created_at: 1, total: 1 });
const wideEsr = run(db.ci_orders, wide, latest);
const narrowEsr = run(db.ci_orders, narrow, latest);
const twoRangesCreatedFirst = run(db.ci_orders, twoRanges);
show("total >= 500", wideEsr);
dropIndexes(db.ci_orders);
check(!/SORT/.test(wideEsr.plan) && wideEsr.keys < 100,
      "sort antes da faixa (ESR): lê o índice na ordem pedida, sem SORT, e para ao completar 20 documentos");
check(/SORT/.test(wideErs.plan) && wideErs.keys > 1000 * wideEsr.keys,
      "faixa antes do sort: examina todas as chaves da faixa e ordena em memória");

print("== 3. a exceção: faixa muito seletiva (total >= 999.8, 0,01% dos pedidos) ==");
print(`  chaves examinadas: faixa antes do sort ${narrowErs.keys} | sort antes da faixa ${narrowEsr.keys}`);
check(narrowErs.keys < narrowEsr.keys / 100,
      "com faixa muito seletiva, a faixa antes do sort examina menos: são poucos documentos para achar e ordenar");

print("== 4. duas faixas: status = paid, total >= 500 (metade) e created_at >= 2026-12-31 (um dia) ==");
print(`  chaves examinadas: { status, total, created_at } ${twoRangesTotalFirst.keys} | { status, created_at, total } ${twoRangesCreatedFirst.keys}`);
check(twoRangesTotalFirst.keys > 20 * twoRangesCreatedFirst.keys,
      "a faixa que vem primeiro define o trecho; por isso a mais seletiva vem primeiro");
