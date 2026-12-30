// VACUUM · MongoDB · 00: a coleção grades
//
// O MongoDB (WiredTiger) não tem VACUUM: as versões antigas vivem em
// memória e no history store, e o espaço dos blocos que deixam de ser
// usados volta a ficar disponível a cada checkpoint. Os exemplos desta
// pasta mostram o que ocupa o lugar do vacuum. Eles trabalham numa cópia
// de 1 milhão de documentos da grades do tema explain (grades_churn), que
// cada exemplo recria: a grades em si não é alterada. Este arquivo só
// chama a carga de lá, que não recarrega nada se a coleção já estiver
// inteira.
//
// Rodar: tools/run src/performance/vacuum/mongodb/00_setup.js

load("src/performance/explain/mongodb/00_setup.js");
