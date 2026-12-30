# Performance

Guia do assunto: o que fazer em cada situação de performance, qual tema ler e o que perguntar ao desenvolvedor antes de agir. Cada tema traz o texto de estudo e, como complemento, o que os exemplos da pasta medem em PostgreSQL, MySQL e MongoDB.

## Por onde começar

| Situação | O que fazer | Tema |
| --- | --- | --- |
| Query lenta, sem causa conhecida | Rode `EXPLAIN` antes de culpar "o banco lento" e leia o plano de baixo para cima | [`explain`](./explain) |
| O plano parece bom e a query continua lenta | Rode `EXPLAIN ANALYZE` e procure a causa na diferença entre o estimado e o real | [`explain_analyze`](./explain_analyze) |
| `rows` estimado longe do real (10 vezes ou mais) | Rode `ANALYZE` ou tire a função de cima da coluna | [`explain_analyze`](./explain_analyze) |
| Medir um `UPDATE`, `DELETE` ou `INSERT` | No PostgreSQL, `EXPLAIN ANALYZE` dentro de `BEGIN; ... ROLLBACK;` | [`explain_analyze`](./explain_analyze) |
| Um total que não precisa ser exato | Use a estimativa em vez de `SELECT COUNT(*)` | [`explain`](./explain) |
| Listagem paginada | Offset para listas/tabelas menores, se paginação for importante; cursor para tabelas maiores, com muitas linhas e queries longas | [`pagination`](./pagination) |
| Tabela ou índice inchado, ou "Index Only Scan" com `Heap Fetches` alto, no PostgreSQL | Olhe se a faxina está passando e se alguém está segurando a porta | [`vacuum`](./vacuum) |

## Temas e intenções

- **[Explain](./explain)** - Ler o plano que o banco pretende usar para executar uma query, sem executá-la: qual acesso, em que ordem, com que custo estimado, quantas linhas e de que largura;
- **[Explain Analyze](./explain_analyze)** - Executar a query e comparar o que o planner estimou com o que de fato aconteceu, para achar o ponto em que a intenção e a realidade se separaram;
- **[Pagination](./pagination)** - Entregar uma lista grande em páginas, escolhendo entre contar posições (offset) e continuar de onde a página anterior parou (cursor);
- **[Vacuum](./vacuum)** - Entender o que o banco faz com as versões antigas das linhas depois de `UPDATE` e `DELETE`, saber se essa faxina está em dia e o que devolve espaço em disco.

## Regras do assunto

### O padrão

- **[Explain](./explain):** rode `EXPLAIN` antes de culpar "o banco lento". Selecione só o que precisa: `SELECT *` para usar uma coluna só é desperdício. Use a estimativa em vez de `SELECT COUNT(*)` quando não precisar do número exato. Use `bigint` na PK de tabela que cresce.
- **[Explain Analyze](./explain_analyze):** a query roda de verdade. No PostgreSQL, `EXPLAIN ANALYZE` em `UPDATE`, `DELETE` ou `INSERT` altera os dados: envolva em `BEGIN; ... ROLLBACK;`. Para comparar duas versões de uma query, use páginas tocadas. O tempo do `EXPLAIN ANALYZE` serve para comparar nós dentro do plano, não como tempo absoluto. Meça com volume parecido com o real.
- **[Pagination](./pagination):** para listas/tabelas menores, offset, se paginação for importante. Para tabelas maiores, com muitas linhas e queries longas, cursor, sabendo que ele não cria paginação real, somente prev e next.
- **[Vacuum](./vacuum):** antes de culpar "o banco inchado" ou "o índice que não funciona", olhe se a faxina está passando e se alguém está segurando a porta. Em produção o autovacuum fica ligado. Em tabela grande o fator se baixa por tabela.

### O que exige perguntar ao desenvolvedor

- Trocar uma contagem exata por estimativa, trocar a chave primária de `int` para `bigint` numa tabela que já existe e criar índice covering (com `INCLUDE`) por causa de um plano ([`explain`](./explain)).
- Rodar `EXPLAIN ANALYZE` de uma escrita ou de uma query pesada num banco em uso, e aumentar `work_mem` ou mudar outra configuração do banco por causa de um plano ([`explain_analyze`](./explain_analyze)).
- Decidir se a lista precisa de paginação real ou só de anterior e próximo, quando a feature não diz, e trocar offset por cursor numa listagem que já existe ([`pagination`](./pagination)).
- Rodar `VACUUM FULL` numa tabela em uso, mudar parâmetro de autovacuum numa tabela fora de um banco de teste e encerrar a sessão que está segurando o vacuum ([`vacuum`](./vacuum)).
- No que os temas não definem, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

## A tabela dos exemplos

`explain`, `explain_analyze` e `vacuum` usam a mesma tabela `grades (id, g, name)`: 10 milhões de linhas, com índice em `id` e em `g` (a nota) e nenhum em `name`. Os valores saem do md5 do `id`, então a carga gera as mesmas linhas em qualquer máquina e nos três bancos. `pagination` usa `posts`, com 1 milhão de linhas.

A carga fica no `00_setup` de cada pasta e só acontece quando a tabela não está inteira. A primeira leva de um a dois minutos por banco (47 s no PostgreSQL, 71 s no MySQL e 101 s no MongoDB, com a máquina ociosa).

```bash
docker compose up -d --wait postgres postgres18 mysql mongodb   # o postgres18 atende os exemplos marcados com "-- servico: postgres18"
tools/verify src/performance                                    # os quatro temas, com conferência
```
