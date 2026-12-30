// Consistência · MongoDB · 03: trocar consistência por velocidade numa métrica menos importante
//
// Total de vendas por produto num painel não é estoque nem dinheiro em
// movimento: pode estar alguns minutos atrasado. A versão exata (fresh)
// agrega a coleção de vendas inteira a cada consulta. A versão atrasada
// (stale) lê uma coleção de resumo, gravada por um aggregate com $merge
// (o "materialized view sob demanda" do MongoDB) e refeita de tempos em
// tempos. Uma venda nova aparece na hora na consulta exata e só depois de
// refazer o resumo na versão atrasada. O custo de cada leitura aparece nos
// documentos que o servidor examinou: dezenas de milhares contra um.
//
// Rodar: tools/run src/race_conditions/consistency/mongodb/03_stale_metric.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };

db.shop_sales.drop();
db.shop_sales_by_product.drop();
db.shop_sales.insertMany([...Array(50000)].map((_, n) => ({ productId: 1 + (n + 1) % 5, amountCents: 1000 })));

const refreshSummary = () => db.shop_sales.aggregate([
  { $group: { _id: "$productId", sales: { $sum: 1 }, totalCents: { $sum: "$amountCents" } } },
  { $merge: { into: "shop_sales_by_product", whenMatched: "replace" } },
]);
const fresh = () => db.shop_sales.countDocuments({ productId: 1 });
const stale = () => db.shop_sales_by_product.findOne({ _id: 1 }).sales;
refreshSummary();

print("[app] as duas versões da métrica");
check(fresh() === 10000, "fresh: agrega as 50.000 vendas agora e devolve 10000");
check(stale() === 10000, "stale: lê o resultado pronto e devolve 10000");

print("[app] documentos examinados pelo servidor em cada leitura");
const examinedFresh = db.shop_sales.explain("executionStats").count({ productId: 1 }).executionStats.totalDocsExamined;
const examinedStale = db.shop_sales_by_product.find({ _id: 1 }).explain("executionStats").executionStats.totalDocsExamined;
print(`    fresh: ${examinedFresh} documentos; stale: ${examinedStale} documento`);
check(examinedFresh === 50000 && examinedStale === 1, "50.000 documentos contra 1");

print("[app] entra uma venda nova do produto 1");
db.shop_sales.insertOne({ productId: 1, amountCents: 1000 });
check(fresh() === 10001, "fresh: a venda aparece na hora");
check(stale() === 10000, "stale: o resumo continua com o número antigo");

print("[app] refaz o resumo: é o momento em que a métrica fica em dia");
refreshSummary();
check(stale() === 10001, "depois de refazer o resumo, as duas concordam");
