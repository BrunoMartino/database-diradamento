// EXPLAIN ANALYZE · MongoDB · 00: a coleção grades
//
// Os exemplos desta pasta usam a mesma coleção grades do tema explain:
// 10 milhões de documentos { _id, g: nota, name: nome do aluno }, índice
// em _id e em g, nenhum em name. Este arquivo só chama a carga de lá, que
// não recarrega nada se a coleção já estiver inteira.
//
// Rodar: tools/run src/performance/explain_analyze/mongodb/00_setup.js

load("src/performance/explain/mongodb/00_setup.js");
