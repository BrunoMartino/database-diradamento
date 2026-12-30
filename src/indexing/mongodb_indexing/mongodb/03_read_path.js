// Indexação no MongoDB · 03: o caminho da leitura, visto no explain
//
// Os três caminhos que explain("executionStats") mostra: COLLSCAN (lê a
// coleção inteira), IXSCAN + FETCH (lê o índice e busca cada documento) e
// consulta coberta (PROJECTION_COVERED: responde só com o índice). E o que
// faz uma consulta deixar de ser coberta.
//
// Em cada plano, três números dizem quanto a consulta trabalhou:
// nReturned (devolvidos), totalKeysExamined (chaves de índice lidas) e
// totalDocsExamined (documentos buscados na coleção).
//
// Pressupõe 00_setup.js (coleção mi_orders, 500 mil pedidos).
// Rodar: tools/run src/indexing/mongodb_indexing/mongodb/03_read_path.js

load("src/indexing/mongodb_indexing/mongodb/_helpers.js");

const orders = db.mi_orders;
orders.dropIndexes();

print("== 1. sem índice no campo: COLLSCAN ==");
let plan = orders.find({ customer_id: 4242 }).explain("executionStats");
let work = show("find({ customer_id: 4242 })", plan);
check(stagesOf(plan) === "COLLSCAN" && work.docs === 500000, "COLLSCAN: 500.000 documentos examinados para devolver 25");

print("== 2. com índice: IXSCAN + FETCH ==");
orders.createIndex({ customer_id: 1 });
plan = orders.find({ customer_id: 4242 }).explain("executionStats");
work = show("find({ customer_id: 4242 })", plan);
check(stagesOf(plan) === "FETCH <- IXSCAN", "o IXSCAN acha as chaves, o FETCH busca cada documento");
check(work.keys === 25 && work.docs === 25, "25 chaves e 25 documentos examinados para devolver 25");
print("    limites percorridos no índice: " + JSON.stringify(ixscanOf(plan).indexBounds));

print("== 3. condição fora do índice: o FETCH filtra ==");
plan = orders.find({ customer_id: 4242, status: "paid" }).explain("executionStats");
work = show("find({ customer_id: 4242, status: 'paid' })", plan);
print("    filtro aplicado no FETCH: " + JSON.stringify(plan.queryPlanner.winningPlan.filter));
check(work.keys === 25 && work.docs === 25 && work.returned === 19, "25 documentos buscados, 19 devolvidos: 6 foram lidos para ser descartados");

print("== 4. consulta coberta: a resposta sai do índice ==");
plan = orders.find({ customer_id: 4242 }, { _id: 0, customer_id: 1 }).explain("executionStats");
work = show("find({ customer_id: 4242 }, { _id: 0, customer_id: 1 })", plan);
check(stagesOf(plan) === "PROJECTION_COVERED <- IXSCAN" && work.docs === 0, "PROJECTION_COVERED, sem FETCH: 0 documentos examinados");

print("== 5. o que quebra a cobertura ==");
plan = orders.find({ customer_id: 4242 }, { customer_id: 1 }).explain("executionStats");
work = show("find({ customer_id: 4242 }, { customer_id: 1 })  -- sem excluir o _id", plan);
check(stagesOf(plan) === "PROJECTION_SIMPLE <- FETCH <- IXSCAN" && work.docs === 25, "o _id não está no índice (o índice guarda o RecordId): volta o FETCH");

plan = orders.find({ customer_id: 4242 }, { _id: 0, customer_id: 1, total: 1 }).explain("executionStats");
work = show("find({ customer_id: 4242 }, { _id: 0, customer_id: 1, total: 1 })  -- campo fora do índice", plan);
check(stagesOf(plan) === "PROJECTION_SIMPLE <- FETCH <- IXSCAN" && work.docs === 25, "total não está no índice: volta o FETCH");

print("== 6. cobrir de novo: o campo que falta entra na chave ==");
orders.createIndex({ customer_id: 1, total: 1 });
plan = orders.find({ customer_id: 4242 }, { _id: 0, customer_id: 1, total: 1 }).explain("executionStats");
work = show("índice { customer_id: 1, total: 1 }", plan);
check(stagesOf(plan) === "PROJECTION_COVERED <- IXSCAN" && work.docs === 0, "com total na chave, a consulta volta a ser coberta");

orders.createIndex({ customer_id: 1, _id: 1 });
plan = orders.find({ customer_id: 4242 }, { customer_id: 1 }).explain("executionStats");
work = show("índice { customer_id: 1, _id: 1 }, projeção com o _id", plan);
check(stagesOf(plan) === "PROJECTION_COVERED <- IXSCAN" && work.docs === 0, "com _id na chave, nem é preciso excluí-lo da projeção");
orders.dropIndex("customer_id_1_total_1");
orders.dropIndex("customer_id_1__id_1");

print("== 7. contar pelo índice não busca documento ==");
plan = orders.explain("executionStats").count({ customer_id: 4242 });
work = show("count({ customer_id: 4242 })", plan);
check(stagesOf(plan) === "COUNT <- COUNT_SCAN" && work.docs === 0, "COUNT_SCAN: só chaves, 0 documentos");

print("== 8. ordenar: sem a ordem no índice, aparece um SORT ==");
plan = orders.find({ customer_id: 4242 }).sort({ created_at: -1 }).limit(5).explain("executionStats");
work = show("índice { customer_id: 1 }: sort({ created_at: -1 }).limit(5)", plan);
check(stagesOf(plan) === "SORT <- FETCH <- IXSCAN" && work.docs === 25, "busca os 25 pedidos do cliente e ordena em memória para devolver 5");

orders.createIndex({ customer_id: 1, created_at: -1 });
plan = orders.find({ customer_id: 4242 }).sort({ created_at: -1 }).limit(5).explain("executionStats");
work = show("índice { customer_id: 1, created_at: -1 }: a mesma consulta", plan);
check(stagesOf(plan) === "LIMIT <- FETCH <- IXSCAN" && work.keys === 5 && work.docs === 5, "igualdade e depois ordenação na chave: sem SORT, para na quinta chave");
orders.dropIndex("customer_id_1_created_at_-1");

print("== 9. o índice é usado mesmo quando devolve 75% da coleção ==");
orders.createIndex({ status: 1 });
const timeOf = (query) => median([0, 1, 2].map(() => query().explain("executionStats").executionStats.executionTimeMillis));
plan = orders.find({ status: "paid" }).explain("executionStats");
work = show("find({ status: 'paid' })", plan);
check(stagesOf(plan) === "FETCH <- IXSCAN" && work.docs === 375000, "375.000 chaves e 375.000 documentos, um salto por documento");
check(plan.queryPlanner.rejectedPlans.length === 0, "nenhum plano rejeitado: o COLLSCAN nem foi candidato");
const natural = orders.find({ status: "paid" }).hint({ $natural: 1 }).explain("executionStats");
show("find({ status: 'paid' }).hint({ $natural: 1 })  -- força o COLLSCAN", natural);
check(stagesOf(natural) === "COLLSCAN", "com hint, COLLSCAN: 500.000 documentos lidos em sequência");
const viaIndex = timeOf(() => orders.find({ status: "paid" }));
const viaScan = timeOf(() => orders.find({ status: "paid" }).hint({ $natural: 1 }));
print(`    tempo no servidor, mediana de 3 (varia com a máquina e a carga): pelo índice ${viaIndex} ms, por COLLSCAN ${viaScan} ms`);

plan = orders.find({ status: "pending" }).explain("executionStats");
work = show("find({ status: 'pending' })  -- 1% da coleção", plan);
check(work.keys === 5000 && work.docs === 5000, "5.000 chaves e 5.000 documentos: aqui o índice poupa 495.000 leituras");
const fewViaIndex = timeOf(() => orders.find({ status: "pending" }));
const fewViaScan = timeOf(() => orders.find({ status: "pending" }).hint({ $natural: 1 }));
print(`    tempo no servidor, mediana de 3: pelo índice ${fewViaIndex} ms, por COLLSCAN ${fewViaScan} ms`);
