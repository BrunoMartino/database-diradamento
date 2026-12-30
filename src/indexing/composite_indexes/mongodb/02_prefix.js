// Índices compostos · MongoDB · 02: a tabela "o índice atende?", linha por linha
//
// Com o índice { customer_id: 1, status: 1, created_at: 1 }, cada combinação de
// filtro recebe um plano. O que decide é se os campos filtrados formam um
// prefixo à esquerda da chave. No explain, indexBounds mostra o que cada
// campo delimitou: [MinKey, MaxKey] quer dizer "qualquer valor".
//
// Diferença medida para o PostgreSQL 16 e o MySQL: no caso 4 (cliente +
// created_at, sem status) o MongoDB não percorre o trecho inteiro do cliente.
// Ele aplica os limites de created_at dentro de cada valor de status e salta
// de um para o outro.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/composite_indexes/mongodb/02_prefix.js

load("src/indexing/composite_indexes/mongodb/_helpers.js");
dropIndexes(db.ci_orders);
db.ci_orders.createIndex({ customer_id: 1, status: 1, created_at: 1 });
const INDEX = "customer_id_1_status_1_created_at_1";
const open = (bounds) => bounds[0] === "[MinKey, MaxKey]";

print("== 1. customer_id: prefixo ==");
const one = run(db.ci_orders, { customer_id: 42 });
show("find({ customer_id: 42 })", one);
check(one.plan === `FETCH <- IXSCAN(${INDEX})` && one.keys === 50 && open(one.bounds.status),
      "1: atende; customer_id delimita o trecho (50 chaves para 50 documentos)");

print("== 2. customer_id + status: prefixo ==");
const two = run(db.ci_orders, { customer_id: 42, status: "paid" });
show('find({ customer_id: 42, status: "paid" })', two);
check(two.keys === 30 && !open(two.bounds.status) && open(two.bounds.created_at),
      "2: atende; os dois campos delimitam o trecho (30 chaves)");

print("== 3. customer_id + status + created_at: a chave inteira (faixa e sort) ==");
const three = run(db.ci_orders, { customer_id: 42, status: "paid", created_at: { $gte: ISODate("2026-06-01") } },
                  { sort: { created_at: 1 } });
show('find({ customer_id: 42, status: "paid", created_at: { $gte: ... } }).sort({ created_at: 1 })', three);
check(three.keys === three.returned && !open(three.bounds.created_at) && !/SORT/.test(three.plan),
      "3: atende; a faixa em created_at delimita o trecho e o sort sai sem estágio SORT");

print("== 4. customer_id + created_at, sem status (cliente grande, 100.050 pedidos) ==");
const full = run(db.ci_orders, { customer_id: 0, status: "paid", created_at: { $gte: ISODate("2026-12-31") } });
const gap = run(db.ci_orders, { customer_id: 0, created_at: { $gte: ISODate("2026-12-31") } });
show("com o status (chave inteira)", full);
show("sem o status", gap);
print(`    indexBounds sem o status: status ${gap.bounds.status[0]}, created_at delimitado`);
check(open(gap.bounds.status) && !open(gap.bounds.created_at),
      "4: status fica aberto, mas created_at continua delimitando");
check(gap.keys < gap.returned + 20,
      `4: ${gap.keys} chaves examinadas para ${gap.returned} documentos: o scan salta entre os valores de status, não percorre as 100.050 chaves do cliente`);

print("== 5. só status: não é prefixo ==");
const five = run(db.ci_orders, { status: "pending" });
show('find({ status: "pending" })', five);
check(five.plan === "COLLSCAN" && five.docs === 1100000, "5: não atende; COLLSCAN nos 1.100.000 documentos");

print("== 6. só created_at: não é prefixo ==");
const day = { created_at: { $gte: ISODate("2026-06-01"), $lt: ISODate("2026-06-02") } };
const six = run(db.ci_orders, day);
show("find({ created_at: { $gte: ..., $lt: ... } })", six);
check(six.plan === "COLLSCAN", "6: não atende; COLLSCAN");

print("== 6b. forçando o índice com hint: ele é percorrido inteiro ==");
const forced = run(db.ci_orders, day, { hint: INDEX });
show("o mesmo find com hint no composto", forced);
check(forced.keys === 1100000 && forced.docs === 1100000,
      "com hint: 1.100.000 chaves e 1.100.000 documentos examinados, pior que o COLLSCAN");
