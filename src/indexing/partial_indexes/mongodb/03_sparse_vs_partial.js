// Índices parciais · MongoDB · 03: sparse × partialFilterExpression
//
// sparse é o caso particular mais antigo: indexa só os documentos em que o
// campo da chave existe. O parcial faz o mesmo com
// { campo: { $exists: true } } e vai além: filtra por outro campo e por
// comparação. Prova que os dois guardam as mesmas chaves, que não se
// combinam, quais operadores o filtro do parcial aceita, e que sparse tem a
// mesma armadilha do hint: resultado incompleto, sem erro.
//
// Rodar: tools/run src/indexing/partial_indexes/mongodb/03_sparse_vs_partial.js

load("src/indexing/partial_indexes/mongodb/_helpers.js");

// 200.000 pedidos; só 1 em cada 50 tem cupom, e 40 têm o campo com valor null.
db.pi_coupons.drop();
const batch = [];
for (let g = 1; g <= 200000; g++) {
  const doc = { _id: g, status: g > 198000 ? "active" : "completed" };
  if (g % 50 === 0) doc.coupon = "C" + (g % 1000);
  if (g % 5000 === 1) doc.coupon = null;
  batch.push(doc);
}
db.pi_coupons.insertMany(batch, { ordered: false });
const coupons = db.pi_coupons;

print("\n== 1. As mesmas chaves, de dois jeitos ==");
coupons.createIndex({ coupon: 1 }, { name: "pi_coupon_full" });
coupons.createIndex({ coupon: 1 }, { name: "pi_coupon_sparse", sparse: true });
coupons.createIndex({ coupon: 1 }, { name: "pi_coupon_partial", partialFilterExpression: { coupon: { $exists: true } } });
const keys = keysPerIndex(coupons);
const sizes = coupons.stats().indexSizes;
for (const name of ["pi_coupon_full", "pi_coupon_sparse", "pi_coupon_partial"]) {
  print(`    ${name.padEnd(18)} chaves=${keys[name]}  bytes=${sizes[name]}`);
}
check(keys.pi_coupon_full === 200000, "índice comum: uma chave por documento, inclusive para quem não tem o campo");
check(keys.pi_coupon_sparse === 4040 && keys.pi_coupon_partial === 4040,
  "sparse e parcial com $exists: true guardam as mesmas 4.040 chaves (4.000 cupons + 40 null explícitos)");

print("\n== 2. As duas opções não se combinam ==");
let code = null;
try {
  coupons.createIndex({ coupon: 1 }, { name: "pi_both", sparse: true, partialFilterExpression: { status: "active" } });
} catch (error) {
  code = error.code;
  print(`    erro ${error.code} ${error.codeName}: ${error.message.split(":: caused by :: ").pop()}`);
}
check(code === 67, "sparse + partialFilterExpression no mesmo índice: erro 67 (CannotCreateIndex)");

print("\n== 3. O que o parcial filtra e o sparse não ==");
coupons.createIndex({ coupon: 1 }, { name: "pi_coupon_active", partialFilterExpression: { status: "active" } });
check(keysPerIndex(coupons).pi_coupon_active === 2000,
  "filtro em outro campo (status = 'active'): 2.000 chaves, tenha o documento cupom ou não");
coupons.dropIndex("pi_coupon_active");

// O filtro aceita um subconjunto dos operadores de consulta.
const accepts = (filter) => {
  try {
    coupons.createIndex({ status: 1 }, { name: "pi_try", partialFilterExpression: filter });
    coupons.dropIndex("pi_try");
    return true;
  } catch (error) {
    return error.code === 67 ? false : (() => { throw error; })();
  }
};
const accepted = { "igualdade": { status: "active" }, "igualdade com null": { coupon: null }, "$exists: true": { coupon: { $exists: true } },
  "$gt": { _id: { $gt: 1000 } }, "$in": { status: { $in: ["active", "pending"] } }, "$type": { coupon: { $type: "string" } },
  "$or": { $or: [{ status: "active" }, { _id: { $gt: 1000 } }] } };
const refused = { "$ne": { status: { $ne: "completed" } }, "$nin": { status: { $nin: ["completed"] } },
  "$not": { status: { $not: { $eq: "completed" } } }, "$exists: false": { coupon: { $exists: false } }, "regex": { status: /^act/ } };
check(Object.values(accepted).every(accepts), "aceitos no filtro: " + Object.keys(accepted).join(", "));
check(!Object.values(refused).some(accepts), "recusados com o erro 67: " + Object.keys(refused).join(", "));

print("\n== 4. Armadilha do sparse: com hint, resultado incompleto ==");
coupons.dropIndex("pi_coupon_full");
coupons.dropIndex("pi_coupon_partial");

const withCoupon = run(coupons.find({ coupon: "C50" }));
show("{ coupon: 'C50' }", withCoupon);
check(withCoupon.plan === "FETCH ← IXSCAN(pi_coupon_sparse)", "busca por um cupom: usa o sparse");

const withoutCoupon = run(coupons.find({ coupon: null }));
show("{ coupon: null }  (campo ausente ou null)", withoutCoupon);
check(withoutCoupon.plan === "COLLSCAN" && withoutCoupon.returned === 196000,
  "o planner não usa o sparse: 195.960 documentos sem o campo não têm chave nele");

const hinted = coupons.find({ coupon: null }).hint("pi_coupon_sparse").itcount();
print(`    a mesma busca com hint no sparse: ${hinted} documentos`);
check(hinted === 40, "com hint: 40 documentos em vez de 196.000, sem erro");

const sortedHinted = coupons.find({}).sort({ coupon: 1 }).hint("pi_coupon_sparse").itcount();
print(`    find({}).sort({ coupon: 1 }) com hint no sparse: ${sortedHinted} documentos de 200000`);
check(sortedHinted === 4040, "ordenar pelo sparse com hint: só 4.040 documentos voltam");

db.pi_coupons.drop();
