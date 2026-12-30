// Quando usar índice · MongoDB · 01: o planner testa os índices, não estima
//
// A coleção wi_t tem um índice em f1 e outro em f2. O planner do MongoDB não
// trabalha com estatísticas de distribuição: ele monta um plano candidato por
// índice aplicável, executa todos por um trecho curto e fica com o que rende
// mais. Três diferenças para o PostgreSQL e o MySQL, medidas aqui:
//   1. com dois índices e AND, ele usa um índice e filtra o resto no documento;
//      não combina os dois;
//   2. quando só existe um índice aplicável, ele é usado mesmo que o filtro
//      devolva 75% da coleção; a varredura (COLLSCAN) não entra na disputa;
//   3. com OR, cada lado usa o seu índice e os resultados são unidos.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/indexing/when_to_use_indexing/mongodb/01_planner_chooses.js

load("src/indexing/when_to_use_indexing/mongodb/_helpers.js");

print("== 1. f1 = 1 (5%) AND f2 = 4 (5%): sozinhos devolvem 50.000 cada, juntos 2.500 ==");
const both = run(db.wi_t, { f1: 1, f2: 4 });
show("find({ f1: 1, f2: 4 })", both);
check(/^FETCH <- IXSCAN\(f[12]_1\)$/.test(both.plan) && both.rejected.length === 1,
      "caso 1: um índice só, o outro plano foi rejeitado; os dois índices não são combinados");
check(both.keys === 50000 && both.docs === 50000 && both.returned === 2500,
      "50.000 chaves e 50.000 documentos examinados para devolver 2.500");

print("== 2. f1 = 99 (3 documentos) AND f2 = 4 (5%): um lado já é minúsculo ==");
const rareSide = run(db.wi_t, { f1: 99, f2: 4 });
show("find({ f1: 99, f2: 4 })", rareSide);
check(rareSide.plan === "FETCH <- IXSCAN(f1_1)" && rareSide.keys === 3,
      "caso 2: vence o índice de f1 (3 chaves examinadas); f2 = 4 vira filtro no documento");

print("== 3. f1 = 0: 75% da coleção ==");
const dominant = run(db.wi_t, { f1: 0 });
show("find({ f1: 0 })", dominant);
check(dominant.plan === "FETCH <- IXSCAN(f1_1)" && dominant.rejected.length === 0,
      "caso 3: o índice é usado mesmo assim, e não há plano alternativo: COLLSCAN não foi considerado");
const scan = run(db.wi_t, { f1: 0 }, { hint: { $natural: 1 } });
show("find({ f1: 0 }).hint({ $natural: 1 })   (varredura forçada)", scan);
check(scan.plan === "COLLSCAN" && scan.docs === 1000000, "a varredura só acontece com hint");
const indexMs = serverMs(db.wi_t, { f1: 0 });
const scanMs = serverMs(db.wi_t, { f1: 0 }, { hint: { $natural: 1 } });
print(`    tempo no servidor: pelo índice ${indexMs} ms | varredura ${scanMs} ms`);
print("    (mediana de 3 execuções, com a coleção em cache; varia de máquina para máquina)");

print("== 4. f1 = 99 OR f2 = 4: cada lado usa o seu índice ==");
const either = run(db.wi_t, { $or: [{ f1: 99 }, { f2: 4 }] });
show("find({ $or: [{ f1: 99 }, { f2: 4 }] })", either);
check(/OR <- IXSCAN\(f1_1\) \+ IXSCAN\(f2_1\)/.test(either.plan),
      "OR: os dois índices entram, unidos pelo estágio OR");
