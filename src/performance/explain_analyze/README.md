# Explain Analyze — Performance

## Intenção

*Executar a query e comparar o que o planner estimou com o que de fato aconteceu, para achar o ponto em que a intenção e a realidade se separaram.*

---

## Regra de conduta

### O que fazer

- Meça com `EXPLAIN ANALYZE` e procure a causa da query lenta na diferença entre o que o planner estimou e o que aconteceu: `EXPLAIN` é a intenção; `EXPLAIN ANALYZE` é a intenção conferida com o resultado.
- Lembre que a query roda de verdade. No PostgreSQL, `EXPLAIN ANALYZE` em `UPDATE`, `DELETE` ou `INSERT` altera os dados: para medir sem alterar, envolva em `BEGIN; ... ROLLBACK;`.
- Para comparar duas versões de uma query, use páginas tocadas: é a medida mais estável.
- Use o tempo do `EXPLAIN ANALYZE` para comparar nós dentro do plano, não como tempo absoluto da query: medir custa.
- Meça com volume parecido com o real. Tabela de brinquedo engana: plano de tabela pequena não vale para tabela grande.

### Como fazer

- **Ler o plano medido.** Ache o nó mais caro (`actual time` × `loops`: para o total, multiplique por `loops`), compare `rows` estimado com o real e procure `Rows Removed by Filter` alto, pelo [roteiro de leitura](#como-ler-um-explain-analyze).
- **Medir uma escrita.** No PostgreSQL, dentro de `BEGIN; ... ROLLBACK;` ([`postgresql/07_write_rollback.sql`](./postgresql/07_write_rollback.sql)). No MySQL 8.4 e no MongoDB 8 o comando não gravou ([`mysql/05_write_is_not_executed.sql`](./mysql/05_write_is_not_executed.sql), [`mongodb/05_write_is_not_executed.js`](./mongodb/05_write_is_not_executed.js)); em outra versão, mantenha a transação.
- **Contar páginas.** `EXPLAIN (ANALYZE, BUFFERS)` no PostgreSQL 16; no 18 a linha `Buffers` vem sem pedir ([`postgresql/05_buffers.sql`](./postgresql/05_buffers.sql), [`postgresql/08_pg18_buffers_and_rows.sql`](./postgresql/08_pg18_buffers_and_rows.sql)).
- **Tirar o peso do cronômetro.** `EXPLAIN (ANALYZE, TIMING OFF)` desliga o tempo por nó e mantém linhas reais e tempo total ([`postgresql/06_timing_overhead.sql`](./postgresql/06_timing_overhead.sql)).
- **Medir no MySQL e no MongoDB.** No MySQL, `EXPLAIN ANALYZE` não diz como ordenou: quem diz é o contador `Sort_merge_passes` ([`mysql/04_order_by_measured.sql`](./mysql/04_order_by_measured.sql)). No MongoDB, `explain("executionStats")` não tem estimado: compare lido com devolvido, `totalDocsExamined` contra `nReturned` ([`mongodb/03_search_by_name.js`](./mongodb/03_search_by_name.js)).

### Quando fazer

- Use `EXPLAIN ANALYZE` quando o `EXPLAIN` não explica a lentidão: o estimado aparece nos dois comandos; o real, só aqui.
- Quando o `rows` estimado está longe do real (10 vezes ou mais), rode `ANALYZE` ou tire a função de cima da coluna. Se a função não puder sair, `CREATE STATISTICS` sobre a expressão, seguido de `ANALYZE`, levou a estimativa de 50.000 para 1.002.341 ([`postgresql/02_estimate_right_wrong.sql`](./postgresql/02_estimate_right_wrong.sql)).
- Quando um nó lê muito para devolver pouco (`Rows Removed by Filter` alto), procure o índice que falta.
- Quando o sort vai para disco (`external merge  Disk`), as saídas são um índice que já entrega ordenado, um `LIMIT`, ou mais `work_mem`.

### Quando pedir autorização ao desenvolvedor

- Antes de rodar `EXPLAIN ANALYZE` de uma escrita ou de uma query pesada num banco em uso: a query roda inteira, e no PostgreSQL as linhas ficam travadas até o `ROLLBACK` ([`postgresql/07_write_rollback.sql`](./postgresql/07_write_rollback.sql)).
- Antes de aumentar `work_mem` ou mudar outra configuração do banco por causa de um plano.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## A ideia central

`EXPLAIN ANALYZE` **executa a query de verdade** e devolve o mesmo plano do `EXPLAIN`, agora com o que aconteceu ao lado do que o planner estimou: tempo real, linhas reais, quantas vezes cada nó rodou. `EXPLAIN` é a intenção; `EXPLAIN ANALYZE` é a intenção conferida com o resultado. Query lenta se explica na diferença entre as duas colunas.

No exemplo, a mesma tabela `grades` do [`explain`](../explain) (`id`, `g` = nota, nome do aluno), índice apenas em `id` e `g`, aqui com 10 milhões de linhas num PostgreSQL 16 local. Todos os números abaixo foram medidos nela.

```sql
EXPLAIN ANALYZE SELECT * FROM grades;
-- Seq Scan on grades  (cost=0.00..183334.80 rows=10000080 width=31) (actual time=0.008..485.595 rows=10000000 loops=1)
-- Planning Time: 0.032 ms
-- Execution Time: 683.106 ms
```

> Complemento, medido em [`postgresql/01_estimated_vs_actual.sql`](./postgresql/01_estimated_vs_actual.sql): os exemplos desta pasta refazem estas medições numa `grades` carregada por eles, em outra máquina; nela a query acima saiu com `actual time=0.011..524.564` e `Execution Time: 728.544 ms`. O que eles medem em cada experimento está em [O que os exemplos provam](#o-que-os-exemplos-provam).

NOTA = a query roda de verdade. No PostgreSQL, `EXPLAIN ANALYZE` em `UPDATE`, `DELETE` ou `INSERT` altera os dados; para medir sem alterar, envolver em `BEGIN; ... ROLLBACK;` (ver [Opções e cuidados](#opções-e-cuidados)). No MySQL 8.4 e no MongoDB 8 o comando não gravou ([`mysql/05_write_is_not_executed.sql`](./mysql/05_write_is_not_executed.sql), [`mongodb/05_write_is_not_executed.js`](./mongodb/05_write_is_not_executed.js)).

| Campo                             | O que significa                                                                                                                             |
| --------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `cost=... rows=10000080 width=31` | O mesmo do `EXPLAIN`: a estimativa do planner. Continua ali para ser comparada com o real.                                                  |
| `actual time=0.008..485.595`      | Dois números em **milissegundos**: tempo até a primeira linha sair e tempo até a última. É o startup e o total do `EXPLAIN`, agora medidos. |
| `rows=10000000` (o segundo)       | Linhas que o nó devolveu de fato. O planner estimou 10.000.080 e errou por 80.                                                              |
| `loops=1`                         | Quantas vezes o nó foi executado. `actual time` e `rows` são **média por execução**.                                                        |
| `Planning Time`                   | Tempo para montar o plano (não inclui parse nem rewrite).                                                                                   |
| `Execution Time`                  | Tempo de execução no servidor, incluindo triggers. Não inclui mandar o resultado para a aplicação: o `EXPLAIN` nunca envia as linhas.       |

Vigiamos aqui 3 números principais.

### `rows` estimado vs. `rows` real

- O planner escolhe o plano pela estimativa. Se ela está longe do real (10 vezes ou mais), o plano foi escolhido para uma query que não existe.
- Causas mais comuns: estatística velha (no doc de [`vacuum`](../vacuum): 45.593 estimadas, 500.000 reais, até rodar `ANALYZE`) e função ou expressão em cima da coluna (Experimento 1).
- É o "rows estimado vs. real" do fluxograma do [`explain`](../explain). O estimado aparece nos dois comandos; o real, só aqui.

### `actual time` × `loops`

- Tempo e linhas são por execução do nó. Para o total, multiplicar por `loops`.
- Num join de teste, o nó interno saiu assim: `Index Scan ... (actual time=0.001..0.001 rows=1 loops=1000)`. Parece instantâneo e de 1 linha; foram 1000 execuções, 1000 linhas e cerca de 1 ms no total.
- Em plano paralelo, `loops=3` são 3 processos (o líder e 2 workers): `rows=3333333 loops=3` são os 10 milhões.
- O primeiro número continua sendo o mais revelador: é o startup do explain, agora em milissegundos (Experimento 3).

### `Rows Removed by Filter`: trabalho jogado fora

- Linhas que o nó leu e descartou. Só aparece quando alguma linha foi rejeitada.
- Número alto perto de poucas linhas devolvidas é a assinatura de índice faltando (Experimento 2).
- Parentes: `Rows Removed by Index Recheck` (bitmap que não coube na memória) e `Heap Fetches` em index-only scan (ver [`vacuum`](../vacuum)).

> Complemento: no PostgreSQL 16, `BUFFERS` precisa ser pedido, `EXPLAIN (ANALYZE, BUFFERS)`. No 18 ele vem automático com `ANALYZE`, e as linhas reais aparecem com duas casas decimais (`rows=10.00`).

> Complemento, medido em [`postgresql/05_buffers.sql`](./postgresql/05_buffers.sql) e [`postgresql/08_pg18_buffers_and_rows.sql`](./postgresql/08_pg18_buffers_and_rows.sql): no 16, sem pedir, a saída não tem a linha `Buffers`. No 18.7 ela aparece sem ser pedida e some com `BUFFERS OFF`, e 1 linha em 3 processos aparece como `rows=0.33`.

## Experimento 1 — a mesma pergunta, estimativa certa e errada

```sql
EXPLAIN ANALYZE SELECT * FROM grades WHERE g >= 30 AND g < 40;
EXPLAIN ANALYZE SELECT * FROM grades WHERE floor(g / 10) = 3;
```

As duas devolvem as mesmas 996.697 linhas.

| Query                 | `rows` estimado | `rows` real | Plano escolhido                                   |
| --------------------- | --------------- | ----------- | ------------------------------------------------- |
| `g >= 30 AND g < 40`  | 1.005.475       | 996.697     | Bitmap scan no índice de `g`                      |
| `floor(g / 10) = 3`   | 50.000          | 996.697     | Parallel Seq Scan, filtro descartando 9 milhões   |

- **Coluna "nua":** o planner usa as estatísticas de `g` e erra pouco: menos de 1% aqui, de 0,1% a 3% nas execuções de [`postgresql/02_estimate_right_wrong.sql`](./postgresql/02_estimate_right_wrong.sql), porque a amostra muda a cada `ANALYZE`.
- **Coluna dentro de função:** não existe estatística para `floor(g / 10)`. O planner chuta um percentual fixo (0,5% da tabela = 50.000), erra 20 vezes, e o índice de `g` fica fora de alcance.
- **Onde o erro cobra:** nesta query isolada, não cobrou. A versão com função rodou em 336 ms contra 609 ms, porque o bitmap, com `work_mem` padrão de 4MB, ficou lossy e rechecou 3,5 milhões de linhas. O prejuízo aparece quando esse nó alimenta um join ou um sort: o resto do plano é dimensionado para 50 mil linhas e chega 1 milhão.

## Experimento 2 — busca por nome, sem e com índice

```sql
EXPLAIN ANALYZE SELECT * FROM grades WHERE name = '2ba34bf4a01c974da3';
```

Sem índice em `name` (linhas de JIT omitidas):

```
Gather  (cost=1000.00..136417.85 rows=1 width=31) (actual time=253.984..260.378 rows=1 loops=1)
  Workers Planned: 2
  Workers Launched: 2
  ->  Parallel Seq Scan on grades  (cost=0.00..135417.75 rows=1 width=31) (actual time=209.064..239.952 rows=0 loops=3)
        Filter: (name = '2ba34bf4a01c974da3'::text)
        Rows Removed by Filter: 3333333
Execution Time: 260.672 ms
```

Criando o índice só para o teste (12,7 s para construir em 10M de linhas):

```
Index Scan using grades_name_idx on grades  (cost=0.56..8.58 rows=1 width=31) (actual time=0.042..0.042 rows=1 loops=1)
  Index Cond: (name = '2ba34bf4a01c974da3'::text)
Execution Time: 0.059 ms
```

- **Sem índice:** 3 processos descartando 3.333.333 linhas cada. Dez milhões de linhas lidas para devolver uma, em 260 ms.
- **Armadilha do `rows=0`:** é a média por loop (1 linha em 3 execuções arredonda para 0). A linha existe; aparece no `Gather` com `rows=1`.
- **Com índice:** o filtro vira `Index Cond`, nada é descartado, 0,059 ms.

```mermaid
flowchart BT
    subgraph Sem["name = ... (sem índice)"]
        A["Parallel Seq Scan<br/>3 processos leem os 10M"] --> B["Filter descarta<br/>3.333.333 por processo"]
        B --> C["Gather<br/>junta os workers"]
        C --> D["1 linha em 260 ms"]
    end
    subgraph Com["name = ... (com índice)"]
        E["Index Scan no índice de name<br/>desce direto na chave"] --> F["1 linha em 0,059 ms"]
    end
```

## Experimento 3 — ORDER BY, agora medido

É o Experimento 1 do [`explain`](../explain), com o tempo real no lugar do custo.

```sql
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY name;
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY name LIMIT 10;
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY g LIMIT 10;
```

| Query                     | Como ordenou                                                | Execution Time |
| ------------------------- | ----------------------------------------------------------- | -------------- |
| `ORDER BY name`           | `Sort Method: external merge  Disk: 149200kB`, por processo | 8.850,9 ms     |
| `ORDER BY name LIMIT 10`  | `Sort Method: top-N heapsort  Memory: 26kB`                 | 509,7 ms       |
| `ORDER BY g LIMIT 10`     | Sem sort: `Index Scan` no índice de `g`                     | 0,4 ms         |

- **`Sort Method` só existe no ANALYZE.** `external merge  Disk` diz que o sort não coube no `work_mem` (4MB) e foi para arquivo temporário: cerca de 430 MB em disco somando os 3 processos.
- **Startup medido:** o nó de sort mostra `actual time=5387.606..6248.919`. São 5,4 s de trabalho antes da primeira linha sair, o "startup que explode" do explain em números.
- **`LIMIT 10` muda o sort:** vira top-N, guarda só os 10 melhores em 26kB de memória. Ainda lê os 10 milhões (509 ms), mas não ordena tudo.
- **Com índice não há sort:** a ordem já vem pronta, 0,4 ms.

## Opções e cuidados

| O quê                           | Para que serve                                                                       | Medido aqui                                                                                       |
| ------------------------------- | ------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------- |
| `EXPLAIN (ANALYZE, BUFFERS)`    | Mostra páginas tocadas: `shared hit` (já em memória) e `shared read` (buscadas fora) | Mesma query duas vezes: `shared read=1110` em 14,4 ms, depois `shared hit=1110` em 12,6 ms        |
| `EXPLAIN (ANALYZE, TIMING OFF)` | Desliga o cronômetro por nó, que tem custo; mantém linhas reais e tempo total        | `count(*)` sem paralelismo: 382 ms normal, 753 ms com `EXPLAIN ANALYZE`, 424 ms com `TIMING OFF`  |
| `BEGIN; ... ROLLBACK;`          | Medir escrita sem gravar                                                             | `UPDATE` de 1000 linhas: 6,5 ms; a nota do id 1 foi de 8 para 9 dentro da transação e voltou a 8  |

- **Buffers não dependem de sorte de cache.** O tempo varia entre execuções; as 1.110 páginas são as mesmas. Para comparar duas versões de uma query, páginas tocadas é a medida mais estável. (Aqui o `read` veio do cache do sistema operacional, por isso a diferença de tempo foi pequena; com disco de verdade ela é muito maior.)
- **Medir custa.** O tempo do `EXPLAIN ANALYZE` serve para comparar nós dentro do plano, não como tempo absoluto da query: neste teste ele quase dobrou.
- **O `ROLLBACK` desfaz o dado, não o trabalho.** As versões descartadas viram linhas mortas para o vacuum, e as linhas ficam travadas até o `ROLLBACK`.
- **Tabela de brinquedo engana.** Plano de tabela pequena não vale para tabela grande; medir com volume parecido com o real.

> Complemento, medido em [`postgresql/07_write_rollback.sql`](./postgresql/07_write_rollback.sql): depois do `ROLLBACK`, `n_dead_tup` marcava 1000 e a tabela tinha 8 páginas a mais (de 83.334 para 83.342). Enquanto a transação esteve aberta, outra sessão que pediu a linha do id 1 com `FOR UPDATE` ficou esperando.

## Como ler um EXPLAIN ANALYZE

```mermaid
flowchart TD
    A["Rode EXPLAIN ANALYZE<br/>com BUFFERS"] --> B["Ache o nó mais caro:<br/>actual time × loops"]
    B --> C{"rows estimado<br/>perto do real?"}
    C -->|Longe, 10x ou mais| D["Estatística velha: rode ANALYZE<br/>ou tire a função de cima da coluna"]
    C -->|Perto| E{"O nó lê muito<br/>para devolver pouco?"}
    E -->|Rows Removed by Filter alto| F["Índice faltando<br/>ou com colunas na ordem errada"]
    E -->|Heap Fetches alto| G["Visibility map atrasado:<br/>falta vacuum"]
    E -->|Não| H{"Sort ou hash<br/>indo para disco?"}
    H -->|external merge, Disk| I["Índice que já entrega ordenado,<br/>LIMIT, ou mais work_mem"]
    H -->|Não| J["Plano coerente: o custo é o volume.<br/>Peça menos linhas ou menos colunas"]
```

## Conclusão

O `EXPLAIN` mostra o que o banco pretende fazer; o `EXPLAIN ANALYZE` mostra onde a intenção e a realidade se separaram, e é nessa diferença que costuma estar a causa da query lenta.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos refazem cada medição numa tabela `grades` de 10 milhões de linhas que eles mesmos carregam (nota e nome saem do md5 do `id`, as mesmas linhas nos três bancos), em outra máquina. A coluna do PostgreSQL traz o que os exemplos desta pasta medem para cada trecho do texto; contagens e tempos são os desta carga, com tempos em mediana de 3 execuções.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Comando | `EXPLAIN ANALYZE <query>` | `EXPLAIN ANALYZE <query>` (sai no formato `TREE`) | `cursor.explain("executionStats")` |
| O que mede por nó | `actual time=primeira..última`, `rows`, `loops` | `actual time=primeira..última`, `rows`, `loops` | `nReturned`, `executionTimeMillisEstimate`, `keysExamined`, `docsExamined` |
| Totais | `Planning Time`, `Execution Time` | Não há: o total é o `actual time` do nó de cima | `executionTimeMillis`, `nReturned`, `totalKeysExamined`, `totalDocsExamined` |
| Estimado ao lado do real | Sim | Sim | Não: não existe estimativa de linhas |
| Tabela inteira | `Seq Scan`, 768 ms | `Table scan`, 1.721 ms | `COLLSCAN`, 2.545 ms |
| Experimento 1: `g >= 30 AND g < 40` (999.710 linhas nesta carga) | 1.025.408 estimadas, erro de 2,6% (em outras execuções, de 0,1% a 3%); bitmap no índice de `g`; 663 ms | 1.853.300 estimadas (`filtered` 19,07); **não usa o índice**, lê a tabela | `IXSCAN`: 999.710 chaves e 999.710 documentos lidos |
| Experimento 1: a coluna dentro de função | 50.000 estimadas (0,5% fixo); `Seq Scan`; 347 ms | 9.717.420 estimadas (`filtered` 100,00: nenhuma estimativa); `Table scan` | `COLLSCAN`: 10.000.000 documentos lidos para 999.710 devolvidos |
| Experimento 2: busca por `name`, sem índice | 3 processos, `Rows Removed by Filter: 3333333` em cada; 320 ms | `Table scan rows=10e+6` e `Filter rows=1`; 2.208 ms | `totalDocsExamined: 10000000`, `nReturned: 1`; 3.988 ms |
| Experimento 2: com índice | `Index Scan`, 0,05 ms | `Index lookup`, 1,05 ms | `IXSCAN`: 1 chave, 1 documento; menos de 1 ms |
| Construir o índice de teste | 12,3 s e 387 MB, dentro de transação desfeita no fim | 20,1 s; DDL não é transacional: cria e apaga | 19,0 s; cria e apaga |
| Experimento 3: `ORDER BY name` | `external merge  Disk: 149328kB` por processo; sort com `actual time=4614.935..5530.420`; 8.493,6 ms | `Sort_merge_passes: 573`; 8,1 s | `SORT` com `usedDisk: true`, 12 descargas, 696 MB; 30,7 s |
| Experimento 3: `ORDER BY name LIMIT 10` | `top-N heapsort  Memory: 26kB`; 549,3 ms | `limit input to 10 row(s) per chunk`, `Sort_merge_passes: 0`; 2.979 ms | `SORT` com `limitAmount: 10`, `usedDisk: false`; 4.941 ms |
| Experimento 3: `ORDER BY g LIMIT 10` | `Index Scan`, 0,1 ms | `Index scan`, 2,5 ms | `IXSCAN`: 10 chaves, 10 documentos; menos de 1 ms |
| Onde ver se a ordenação foi para disco | `Sort Method` no próprio plano | Contador de sessão `Sort_merge_passes` (o plano não diz) | `usedDisk`, `spills` e `spilledBytes` no estágio `SORT` |
| Trabalho que não depende de carga | `BUFFERS`: `shared read=1110` em 13,5 ms, depois `shared hit=1110` em 11,7 ms | Contadores de sessão `Handler_read_*`: linhas lidas | `totalKeysExamined` e `totalDocsExamined` |
| O peso do cronômetro | `count(*)` sem paralelismo: 448 ms normal, 846 ms com `EXPLAIN ANALYZE`, 478 ms com `TIMING OFF` | Não medido | Não medido |
| `EXPLAIN ANALYZE` de uma escrita | **Executa e grava.** `UPDATE` de 1000 linhas em 7,9 ms: a nota do id 1 foi de 44 para 45 e voltou a 44 com o `ROLLBACK` | **Não grava.** `UPDATE`/`DELETE` de uma tabela só: `<not executable by iterator executor>`. `UPDATE` com join e `INSERT ... SELECT`: mede a leitura, não aplica a escrita | **Não grava.** O estágio `UPDATE` informa `nWouldModify` |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | A mesma `grades` do explain | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| O estimado ao lado do real | Os campos do plano medido; `loops` em join e em plano paralelo | [`01_estimated_vs_actual.sql`](./postgresql/01_estimated_vs_actual.sql) | [`01_estimated_vs_actual.sql`](./mysql/01_estimated_vs_actual.sql) | [`01_execution_stats.js`](./mongodb/01_execution_stats.js) |
| Experimento 1 | Função sobre a coluna: estimativa errada e índice fora de alcance | [`02_estimate_right_wrong.sql`](./postgresql/02_estimate_right_wrong.sql) | [`02_estimate_right_wrong.sql`](./mysql/02_estimate_right_wrong.sql) | [`02_function_on_field.js`](./mongodb/02_function_on_field.js) |
| Experimento 2 | Busca por nome sem índice (lê tudo, devolve uma) e com índice | [`03_search_by_name.sql`](./postgresql/03_search_by_name.sql) | [`03_search_by_name.sql`](./mysql/03_search_by_name.sql) | [`03_search_by_name.js`](./mongodb/03_search_by_name.js) |
| Experimento 3 | `ORDER BY` medido: disco, top-N e índice | [`04_order_by_measured.sql`](./postgresql/04_order_by_measured.sql) | [`04_order_by_measured.sql`](./mysql/04_order_by_measured.sql) | [`04_sort_measured.js`](./mongodb/04_sort_measured.js) |
| `BUFFERS` | Páginas tocadas: `read` na primeira vez, `hit` na segunda | [`05_buffers.sql`](./postgresql/05_buffers.sql) | (em `01`, com `Handler_read_*`) | (em `01`) |
| `TIMING OFF` | O cronômetro por nó pesa na medição | [`06_timing_overhead.sql`](./postgresql/06_timing_overhead.sql) | | |
| Medir escrita | PostgreSQL grava e precisa de `ROLLBACK`; MySQL e MongoDB não gravam | [`07_write_rollback.sql`](./postgresql/07_write_rollback.sql) | [`05_write_is_not_executed.sql`](./mysql/05_write_is_not_executed.sql) | [`05_write_is_not_executed.js`](./mongodb/05_write_is_not_executed.js) |
| PostgreSQL 18 | `BUFFERS` automático e `rows` com duas casas | [`08_pg18_buffers_and_rows.sql`](./postgresql/08_pg18_buffers_and_rows.sql) | | |

```bash
tools/run src/performance/explain_analyze/postgresql/00_setup.sql
tools/run src/performance/explain_analyze/postgresql/07_write_rollback.sql
tools/verify src/performance/explain_analyze      # todos, com conferência
```

O `00_setup` desta pasta chama a carga do tema [`explain`](../explain), que não recarrega nada se a tabela já estiver inteira. O exemplo de busca por nome procura `name = 'd1524adbbd8eed2bf4'`, um nome desta carga. O `08` roda no serviço `postgres18`, numa tabela própria de 1 milhão de linhas. Alguns exemplos ordenam ou indexam as 10 milhões de linhas e levam dezenas de segundos.

## Verificado em

PostgreSQL 16.15, PostgreSQL 18.7 (exemplo `08`), MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com 10 milhões de linhas em cada banco. Os 21 exemplos da pasta passam em `tools/verify src/performance/explain_analyze`. Linhas, planos, páginas e contadores são os desta carga; tempos são mediana de 3 execuções e variam de máquina para máquina. As saídas e os números do corpo do texto são os da medição original, num PostgreSQL 16 local.
