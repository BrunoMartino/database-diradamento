# Quando usar índice — Indexing

## Intenção

*Decidir se um índice vale a pena antes de criá-lo: ele só ajuda quando o filtro devolve poucas linhas, quem escolhe usá-lo é o planner do banco, e o planner decide com o que sabe sobre os dados.*

---

## Regra de conduta

### O que fazer

- **Seletividade manda.** Crie index para a consulta cujo resultado é uma ou poucas linhas (alta seletividade): é aí que index brilha.
- Trate o index como oferta, não como ordem: quem decide usá-lo é o planner. Confira no plano o que o banco fez com ele ([`postgresql/01_planner_chooses.sql`](./postgresql/01_planner_chooses.sql)).
- Prefira pagar o custo de escrita do index, para mais consistência de leitura e dados no seu banco: por linha inserida ele é ínfimo quando comparado com o custo de uma leitura sem index. No insert inteiro ele aparece: 100.000 linhas foram de 270 ms sem index secundário a 1.379 ms com 7, no PostgreSQL 16 ([`postgresql/05_write_cost.sql`](./postgresql/05_write_cost.sql)).
- Use um index composto no lugar de vários indexes simples para a consulta quente que filtra e ordena por mais de uma coluna: nela o composto ganha em tamanho, escrita e leitura ([`postgresql/06_composite_vs_singles.sql`](./postgresql/06_composite_vs_singles.sql)).
- Não crie indexes densos, longos ou com muitas rows de resposta, nem index onde um valor domina a tabela.

### Como fazer

- **Monte o index nesta ordem:** igualdade (equals), depois ordenação (sort), depois faixa (ranges). A exceção medida é a faixa muito seletiva, que rende mais antes da ordenação ([`03_column_order.sql`](../composite_indexes/postgresql/03_column_order.sql), em `composite_indexes`).
- **Olhe a distribuição real dos valores antes de criar o index** (`ANALYZE` ou `VACUUM` no PostgreSQL). As duas consultas de [`postgresql/02_customers_by_state.sql`](./postgresql/02_customers_by_state.sql):

  ```sql
  SELECT state, count(*) AS rows FROM wi_customers GROUP BY state ORDER BY rows DESC;
  -- O que o ANALYZE guardou para o planner (amostra, não contagem exata):
  SELECT n_distinct, most_common_vals, most_common_freqs
  FROM pg_stats WHERE tablename = 'wi_customers' AND attname = 'state';
  ```

- **Depois de carga grande ou ao perder performance, atualize as estatísticas:** `ANALYZE` no PostgreSQL (vacuum antes, quando cabível), gather statistics no Oracle, `ANALYZE TABLE` no MySQL ([`mysql/03_stale_statistics.sql`](./mysql/03_stale_statistics.sql)). O MongoDB não guarda estatística para atualizar ([`mongodb/03_no_statistics.js`](./mongodb/03_no_statistics.js)).
- **No MongoDB, use index composto para o filtro em dois campos:** ele não combina dois indexes num `AND`, usa um e filtra o resto ([`mongodb/01_planner_chooses.js`](./mongodb/01_planner_chooses.js)).

### Quando fazer

- Crie quando o filtro devolve uma ou poucas linhas. Para 1 cliente em 1.000.000, a busca leu 4 páginas pelo index, contra 6.370 varrendo a tabela ([`postgresql/02_customers_by_state.sql`](./postgresql/02_customers_by_state.sql)).
- Quanto mais linhas a consulta retorna, troque para index composto, ou indexes combinados, ou faça full table scan diretamente.
- Não crie index onde um valor domina a tabela e é ele que as consultas buscam: o PostgreSQL ignora o index, e o MySQL e o MongoDB o usam e ficam mais lentos que a varredura ([`mysql/02_customers_by_state.sql`](./mysql/02_customers_by_state.sql), [`mongodb/02_customers_by_state.js`](./mongodb/02_customers_by_state.js)).
- Não conte com o index composto para consulta fora do prefixo dele: no PostgreSQL ela virou seq scan ([`postgresql/06_composite_vs_singles.sql`](./postgresql/06_composite_vs_singles.sql)).
- Rode o `ANALYZE` à mão quando a consulta vem logo depois de uma carga grande: no PostgreSQL o automático veio de 11 a 51 segundos depois, e até lá o plano era o seq scan ([`postgresql/04_autoanalyze.sql`](./postgresql/04_autoanalyze.sql)).

### Quando pedir autorização ao desenvolvedor

- **Partial + covering:** são menores, pulam muitas linhas, mas dependem de conhecimento do negócio. Faça só com consentimento do desenvolvedor (ver [`partial_indexes`](../partial_indexes)).
- Antes de criar index em tabela de escrita intensa com leitura rara, e antes de remover um index existente (a mesma regra de [`composite_indexes`](../composite_indexes)).
- Antes de desligar ou reconfigurar o autovacuum (PostgreSQL) ou o recálculo automático de estatísticas (MySQL) de uma tabela. Os exemplos `03` fazem isso só para a medição não mudar no meio.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre quando usar índice

```mermaid
flowchart TD
    A[Query com filtro em<br/>colunas indexadas] --> B{Quantas linhas o filtro<br/>retorna, pelas estatísticas?}
    B -->|Poucas| C[Index Scan<br/>um índice + filtro]
    B -->|Moderadas, dois filtros<br/>cortam bem juntos| D[BitmapAnd/Or<br/>combina índices<br/>MongoDB: um índice + filtro]
    B -->|Muitas: fração grande<br/>da tabela| E[PostgreSQL: Seq Scan, índice ignorado<br/>MySQL com igualdade e MongoDB:<br/>usam o índice e ficam mais lentos]
```

A lição: **índice não é ordem, é oferta.** Quem decide é o planner, comparando custo estimado, e a estimativa vem das estatísticas. É assim no PostgreSQL 16, em que os três ramos saem da mesma tabela, só mudando os valores buscados ([`postgresql/01_planner_chooses.sql`](./postgresql/01_planner_chooses.sql)). O MySQL 8.4 também compara custo, mas para igualdade com constante foi pelo índice mesmo com o valor ocupando 75% da tabela, e a consulta levou 909 ms contra 381 ms do full scan ([`mysql/01_planner_chooses.sql`](./mysql/01_planner_chooses.sql)). O MongoDB 8 não estima: executa os planos candidatos por um trecho e fica com o que rende mais; não combina dois índices num `AND` e, havendo índice aplicável, usa, mesmo para 75% da coleção (585 ms contra 392 ms do `COLLSCAN`) ([`mongodb/01_planner_chooses.js`](./mongodb/01_planner_chooses.js)).

## Estatísticas desatualizadas mordem

De onde o planner tira "quantas linhas esse filtro retorna"? Das **estatísticas** da tabela: tamanho aproximado e distribuição de valores (quantos `1`s, quantos `3`s...). Não são exatas, são o mapa que ele usa para custear cada plano.

O tombo clássico: tabela nova, estatísticas zeradas; insere 3 linhas, estatísticas refletem 3 linhas; carga de **3 milhões** de linhas de uma vez, sem atualizar estatística; roda a query e o planner do PostgreSQL 16, que estima 111.114 linhas (o tamanho real do arquivo vezes a densidade antiga, de 3 linhas por página) e continua com a distribuição antiga, em que toda linha é `pending`, conclui que scan é mais fácil e faz full scan na tabela gigante: 37.038 páginas lidas para devolver 33 linhas, contra 34 depois do `ANALYZE` ([`postgresql/03_stale_statistics.sql`](./postgresql/03_stale_statistics.sql)). No MySQL 8.4 a busca por constante não tomba, porque o otimizador conta as entradas no próprio índice na hora do plano; a estatística velha aparece no join, com 1 linha estimada por chave onde há 30 ([`mysql/03_stale_statistics.sql`](./mysql/03_stale_statistics.sql)). O MongoDB 8 não guarda estatística: logo depois da carga, a busca seletiva já usa o índice ([`mongodb/03_no_statistics.js`](./mongodb/03_no_statistics.js)).

Remédio: depois de carga grande ou ao perder performance, atualizar as estatísticas: `ANALYZE` no PostgreSQL (vacuum antes, quando cabível), gather statistics no Oracle.

> Complemento, medido em [`postgresql/04_autoanalyze.sql`](./postgresql/04_autoanalyze.sql) e [`mysql/03_stale_statistics.sql`](./mysql/03_stale_statistics.sql): com o autovacuum ligado, que é o padrão, o `ANALYZE` automático do PostgreSQL veio 11, 18, 23 e 51 segundos depois da carga em quatro execuções, e até lá o plano era o seq scan. No MySQL o comando é `ANALYZE TABLE`, e depois dele a estimativa do join foi de 1 para 28 linhas por chave.

### Exemplo

Clientes com index em `state`, quase todos na Califórnia, não ganham nada com index na Califórnia, mas com 3 clientes no Texas, ou 1 na Flórida, um index em Flórida vai ser ordens de grandeza mais rápido, por causa do skip dado para encontrar esse cliente. Na busca pela Califórnia o PostgreSQL ignora o index, e o MySQL e o MongoDB o usam e ficam mais lentos que a varredura: 1.110 ms contra 146 ms e 740 ms contra 403 ms ([`mysql/02_customers_by_state.sql`](./mysql/02_customers_by_state.sql), [`mongodb/02_customers_by_state.js`](./mongodb/02_customers_by_state.js)).

> Complemento, medido em [`postgresql/02_customers_by_state.sql`](./postgresql/02_customers_by_state.sql), com 1.000.000 de clientes (999.996 em `CA`, 3 em `TX`, 1 em `FL`): a busca por `FL` lê 4 páginas pelo índice e 6.370 varrendo a tabela.

## Regras principais na construção de indexes

1. Indexes são montados sempre na seguinte ordem: igualdade (equals), depois ordenação (sort), depois faixa (ranges). A exceção medida é a faixa muito seletiva, que rende mais antes da ordenação ([`03_column_order.sql`](../composite_indexes/postgresql/03_column_order.sql), em `composite_indexes`).
2. Um index composto é melhor que 7 indexes simples na consulta para a qual foi desenhado: no PostgreSQL 16, 33,3 MB contra 39,6 MB, 302.400 registros de WAL contra 933.732 no insert de 100.000 linhas, e 23 páginas lidas sem sort contra 303 com sort. Ele não atende consulta fora do prefixo: a busca por outra coluna leu 5.556 páginas (seq scan), contra 123 com o index simples dela ([`postgresql/06_composite_vs_singles.sql`](./postgresql/06_composite_vs_singles.sql)).
3. Partial + covering: são menores, pulam muitas linhas, mas dependem de conhecimento do negócio; fazer só com consentimento do desenvolvedor.
4. Todo index custa em escrita, mas por linha inserida é ínfimo quando comparado com custo de leitura (2,2 µs por index, contra 39 ms e 7.408 páginas de uma leitura sem ele, no PostgreSQL 16); prefira pagar o custo de escrita para mais consistência de leitura e dados no seu banco. No insert inteiro o custo aparece: 100.000 linhas levaram 270 ms sem index secundário, 494 ms com 1 e 1.379 ms com 7 ([`postgresql/05_write_cost.sql`](./postgresql/05_write_cost.sql)).
5. Index brilha quando seu resultado é uma ou poucas linhas (alta seletividade).
6. Quanto mais linhas retorna, é melhor trocar para index composto, ou indexes combinados, ou fazer full table scan diretamente; não crie indexes densos, longos ou com muitas rows de resposta.
7. Antes de criar indexes sempre olhamos a distribuição real dos valores (`ANALYZE` ou `VACUUM` no PostgreSQL); index onde o valor domina a tabela é um peso morto no PostgreSQL, que o ignora na busca desse valor, deixa essa busca mais lenta que a varredura no MySQL e no MongoDB, que o usam (exemplo `02` de cada banco), e ainda desperdiça custo em escrita.

## Conclusão: seletividade manda

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos repetem o fluxograma, o tombo das estatísticas, o exemplo dos clientes e as regras 2 e 4 nos três bancos, e conferem plano, páginas lidas, tamanho e trabalho de escrita. As tabelas têm 1.000.000 de linhas (3.000.000 na carga da estatística velha, 500.000 a 600.000 nas medições de insert). Os tempos são mediana de 3 execuções e variam de máquina para máquina.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Poucas: `f1 = 99 AND f2 = 4` (3 e 50.000 linhas) | `Index Scan` em `f1` + `Filter`; o índice de `f2` é ignorado | `ref` + `Using where` | `IXSCAN` do lado menor + filtro no `FETCH` |
| Moderadas: `f1 = 1 AND f2 = 4` (50.000 e 50.000 sozinhos, 2.500 juntos) | `BitmapAnd` dos dois índices; com `OR`, `BitmapOr` | `index_merge` com `intersect`; com `OR`, `union` | Não combina: um índice + filtro no documento, 50.000 chaves examinadas para devolver 2.500; com `OR`, dois `IXSCAN` |
| Muitas: `f1 = 0` (749.997 linhas, 75% da tabela) | `Seq Scan`; índice ignorado | Faixa ou `IN`: `ALL`. Igualdade: usa o índice, 909 ms contra 381 ms do full scan | Usa o índice; o `COLLSCAN` nem é candidato: 585 ms contra 392 ms |
| Estatística velha depois de carga grande | Seq scan de 37.038 páginas para 33 linhas; 34 páginas depois do `ANALYZE` | Em `coluna = constante`, 33 linhas estimadas com a estatística guardada dizendo 3. No join, 1 linha estimada por chave, 30 reais; 28 depois do `ANALYZE TABLE` | Não há estatística. Logo depois da carga: 8 chaves para 8 documentos |
| `state = 'FL'` (1 linha): pelo índice → varrendo a tabela | 4 → 6.370 páginas | 2 → 1.000.002 leituras | 1 → 1.000.000 de documentos |
| `state = 'CA'` (999.996 linhas) | `Seq Scan`; índice ignorado | Usa o índice: 1.110 ms, contra 146 ms do full scan | Usa o índice: 740 ms, contra 403 ms do `COLLSCAN` |
| Insert de 100.000 linhas com 0, 1 e 7 índices secundários | 270, 494 e 1.379 ms; registros de WAL, de 0 para 7: 200.274 → 905.452 | 562, 1.249 e 2.437 ms; redo, de 0 para 7: 10,7 → 24,9 MB | 564, 1.003 e 6.073 ms; 100.000 inserções por índice |
| Um índice a mais, por linha inserida | 2,2 µs | 6,9 µs | 2,3 a 8,2 µs, conforme a execução |
| Buscar os 40 pedidos de um cliente: com o índice → sem ele | 43 → 7.408 páginas; 0,05 → 39 ms | 41 → 800.002 leituras; 0,08 → 161 ms | 40 → 800.000 documentos; menos de 1 → 364 ms |
| 7 índices simples → 1 composto: tamanho | 39,6 → 33,3 MB | 91,6 → 26,6 MB | 61,0 → 18,7 MB em disco |
| 7 simples → 1 composto: insert de 100.000 linhas | 933.732 → 302.400 registros de WAL; 1.309 → 667 ms | Redo 27,8 → 15,3 MB; 3.413 → 1.195 ms | 7 → 1 inserção em índice por documento; 4.486 → 1.167 ms |
| 7 simples → 1 composto: `seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20` | 303 páginas, com `Sort` → 23, sem sort | 301 entradas, com filesort → 20, sem filesort | 300 chaves, com `SORT` → 20, sem `SORT` |
| 7 simples → 1 composto: consulta por `product_id`, fora do composto | 123 → 5.556 páginas (seq scan) | Índice simples da coluna → `ALL` | 120 → 600.000 documentos (`COLLSCAN`) |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | As tabelas dos exemplos `01` e `02` | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| O planner escolhe | Os ramos do fluxograma e o `OR` | [`01_planner_chooses.sql`](./postgresql/01_planner_chooses.sql) | [`01_planner_chooses.sql`](./mysql/01_planner_chooses.sql) | [`01_planner_chooses.js`](./mongodb/01_planner_chooses.js) |
| Clientes por estado | Seletividade manda | [`02_customers_by_state.sql`](./postgresql/02_customers_by_state.sql) | [`02_customers_by_state.sql`](./mysql/02_customers_by_state.sql) | [`02_customers_by_state.js`](./mongodb/02_customers_by_state.js) |
| Estatística velha | O tombo depois da carga grande, antes e depois de atualizar | [`03_stale_statistics.sql`](./postgresql/03_stale_statistics.sql) | [`03_stale_statistics.sql`](./mysql/03_stale_statistics.sql) | [`03_no_statistics.js`](./mongodb/03_no_statistics.js) |
| Atualização automática | O banco atualiza sozinho, mas não na hora | [`04_autoanalyze.sql`](./postgresql/04_autoanalyze.sql) | [`04_auto_recalc.sql`](./mysql/04_auto_recalc.sql) | (ver `03`) |
| Regra 4 | Insert com 0, 1, 3 e 7 índices, e a leitura com e sem o índice | [`05_write_cost.sql`](./postgresql/05_write_cost.sql) | [`05_write_cost.sql`](./mysql/05_write_cost.sql) | [`04_write_cost.js`](./mongodb/04_write_cost.js) |
| Regra 2 | Um composto e sete simples: tamanho, escrita e plano | [`06_composite_vs_singles.sql`](./postgresql/06_composite_vs_singles.sql) | [`06_composite_vs_singles.sql`](./mysql/06_composite_vs_singles.sql) | [`05_compound_vs_singles.js`](./mongodb/05_compound_vs_singles.js) |

```bash
tools/run src/indexing/when_to_use_indexing/postgresql/00_setup.sql             # a carga vem antes
tools/run src/indexing/when_to_use_indexing/postgresql/01_planner_chooses.sql
tools/verify src/indexing/when_to_use_indexing                                  # todos, com conferência
```

`postgresql/04_autoanalyze.sql` espera o autovacuum de verdade e pode levar pouco mais de um minuto. A pasta inteira leva de 5 a 10 minutos.

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB, buffer pool de 128 MB) e MongoDB 8.3.18 (cache do WiredTiger de 1 GB), em 2026-12-30. Os 20 exemplos da pasta passam em `tools/verify src/indexing/when_to_use_indexing`. Planos, páginas, leituras, chaves examinadas, registros de WAL e tamanhos não dependem da carga da máquina. Os tempos variam de máquina para máquina; o redo do MySQL é um contador global do servidor, medido sem outra carga.
