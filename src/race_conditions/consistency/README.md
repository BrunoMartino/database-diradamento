# Consistência — Race conditions

## Intenção

*Garantir que o banco só guarde estados que a regra de negócio aceita e decidir, para cada leitura, se ela precisa enxergar na hora o que acabou de ser commitado.*

---

## Regra de conduta

### O que fazer

- Trate como igualmente importantes os dois tipos de consistência que existem no banco de dados: consistência em dados e consistência em leitura.
- Exija consistência de dados, por default, em métricas muito importantes, como estoque, produtos, dinheiro, impostos, documentos contábeis e demais métricas intrínsecas ao core do produto.
- Em cada leitura, responda à pergunta: se uma tx commitar uma mudança, a tx atual precisa ver isso imediatamente?
- Em múltiplos bancos horizontais com dados particionados não é possível garantir consistência de leitura, e isso é ok. Garanta um schema stale/fresh eficiente e tão atualizado e consistente quanto possível, sem impactar a performance dessa tx.

### Como fazer

- **Consistência em dados.** Feche a definição com o user/dev de acordo com a regra de negócio e ponha no banco a referência de integridade (primary keys e foreign keys) e as demais regras que cabem numa constraint: cada uma recusa o estado inválido com o seu código de erro, também sob concorrência ([`postgresql/01_constraints.sql`](./postgresql/01_constraints.sql), [`mysql/01_constraints.sql`](./mysql/01_constraints.sql)). Defina a atomicidade e o nível de isolamento da transação que grava ([`atomicity`](../atomicity), [`isolation`](../isolation)).
- **Referência no MongoDB.** Não existe chave estrangeira: embuta o filho no documento do pai, ou crie o filho numa transação que também escreve no documento do pai, para que apagar o pai ao mesmo tempo vire `WriteConflict` (112). Audite os órfãos com `$lookup` ([`mongodb/01_validation_and_unique.js`](./mongodb/01_validation_and_unique.js)).
- **Ver o commit de outra sessão, com um banco só.** No PostgreSQL a tx aberta vê no comando seguinte. No MySQL, no nível padrão, peça `READ COMMITTED` ou leia com `FOR SHARE`; no MongoDB, leia fora de transação ([`mysql/02_read_your_writes.sql`](./mysql/02_read_your_writes.sql), [`mongodb/02_read_your_writes.js`](./mongodb/02_read_your_writes.js)).
- **Métrica menos importante, depois de perguntar.** Sirva uma versão atrasada e atualize-a de tempos em tempos: `MATERIALIZED VIEW` com `REFRESH` no PostgreSQL, tabela de resumo recalculada no MySQL, coleção gravada por `aggregate` com `$merge` no MongoDB ([`postgresql/03_stale_metric.sql`](./postgresql/03_stale_metric.sql), [`mysql/03_stale_metric.sql`](./mysql/03_stale_metric.sql), [`mongodb/03_stale_metric.js`](./mongodb/03_stale_metric.js)).
- **Líder e seguidor (PostgreSQL).** Leia no líder o que precisa do commit na hora: com replicação assíncrona, 497, 498 e 499 de 500 leituras no seguidor vieram sem o dado já commitado. Com `synchronous_commit = remote_apply` nenhuma veio atrasada, e cada `COMMIT` passou a esperar o seguidor ([`replica_lag.sh`](./replica_lag.sh)).

A regra de negócio numa constraint, no PostgreSQL, de [`postgresql/01_constraints.sql`](./postgresql/01_constraints.sql):

```sql
CREATE TABLE shop_orders (
    id          int PRIMARY KEY,
    customer_id int NOT NULL REFERENCES shop_customers (id),
    quantity    int NOT NULL CHECK (quantity > 0),
    total_cents int NOT NULL CHECK (total_cents >= 0)
);
```

No MySQL, de [`mysql/01_constraints.sql`](./mysql/01_constraints.sql):

```sql
CREATE TABLE shop_orders (
    id          INT PRIMARY KEY,
    customer_id INT NOT NULL,
    quantity    INT NOT NULL,
    total_cents INT NOT NULL,
    CONSTRAINT shop_orders_customer FOREIGN KEY (customer_id) REFERENCES shop_customers (id),
    CONSTRAINT shop_orders_quantity_positive CHECK (quantity > 0),
    CONSTRAINT shop_orders_total_not_negative CHECK (total_cents >= 0)
) ENGINE = InnoDB;
```

No MongoDB, de [`mongodb/01_validation_and_unique.js`](./mongodb/01_validation_and_unique.js) (o validador faz o papel do `NOT NULL` e do `CHECK`; a referência ao cliente não é conferida):

```js
db.createCollection("shop_orders", {
  validator: { $jsonSchema: {
    bsonType: "object",
    required: ["customerId", "quantity", "totalCents"],
    properties: {
      quantity: { bsonType: "int", minimum: 1 },
      totalCents: { bsonType: "int", minimum: 0 },
    },
  } },
});
```

### Quando fazer

- A tx atual precisa ver na hora o que outra commitou? Se você está lidando com as métricas de mais importância do core do produto ou relativas a dinheiro, fiscal e contábil, SIM.
- Se temos somente um banco de dados, SIM.
- Se temos múltiplos bancos de dados num schema lead/follower ou em múltiplos servidores horizontais, provavelmente NÃO.
- Entregue dados menos consistentes em troca de velocidade só em métricas menos importantes. A versão atrasada leu 1 página, linha ou documento no lugar de 271 páginas, 50.001 linhas ou 50.000 documentos (exemplos `03_stale_metric` dos três bancos).

### Quando pedir autorização ao desenvolvedor

- Como consistência em dados torna-se uma regra de negócio, pergunte ao usuário se ele precisa disso em métricas menos importantes, onde podemos entregar dados menos consistentes em troca de velocidade.
- Antes de servir de uma versão atrasada (materialized view, tabela de resumo, seguidor) uma leitura que hoje vem em dia, e para saber de quanto pode ser o atraso.
- Antes de ligar replicação síncrona (`synchronous_commit = remote_apply`) num banco em uso: cada `COMMIT` passa a esperar o seguidor.
- No que este tema não define, vale a regra geral do repositório: o que não estiver definido, de forma implícita ou explícita, na documentação da feature se pergunta ao desenvolvedor.

---

## Sobre a consistência

Existem dois tipos de consistência que precisam ser igualmente tratados como importantes no banco de dados.

### Consistência em dados

Geralmente depende de:

- definição do user/dev de acordo com a regra de negócio;
- referência de integridade (primary keys e foreign keys). No MongoDB não existe chave estrangeira: um filho sem pai é aceito, e a referência fica com a aplicação ([`mongodb/01_validation_and_unique.js`](./mongodb/01_validation_and_unique.js));
- atomicidade definida;
- nível de isolamento definido.

Como consistência em dados torna-se uma regra de negócio, vale a pena perguntar ao usuário se ele precisa disso em métricas menos importantes, onde podemos entregar dados menos consistentes em troca de velocidade.

> Complemento, medido em [`postgresql/03_stale_metric.sql`](./postgresql/03_stale_metric.sql), [`mysql/03_stale_metric.sql`](./mysql/03_stale_metric.sql) e [`mongodb/03_stale_metric.js`](./mongodb/03_stale_metric.js): o total de vendas por produto, sobre 50.000 vendas, custa 271 páginas, 50.001 linhas ou 50.000 documentos na versão exata e 1 na versão atrasada. Uma venda nova aparece na hora na primeira e só depois do recálculo na segunda.

Métricas muito importantes, como estoque, produtos, dinheiro, impostos, documentos contábeis e demais métricas intrínsecas ao core do produto, por default exigem consistência de dados.

### Consistência em leitura

A pergunta a ser respondida aqui é: se uma tx commitar uma mudança, a tx atual precisa ver isso imediatamente?

- Se você está lidando com as métricas de mais importância do core do produto ou relativas a dinheiro, fiscal e contábil, SIM.
- Se temos somente um banco de dados, SIM. O dado commitado está disponível na hora: no PostgreSQL a tx aberta vê no comando seguinte; no MySQL, no nível padrão, só vê com `READ COMMITTED` ou com leitura com lock; no MongoDB, só fora de transação ([`postgresql/02_read_your_writes.sql`](./postgresql/02_read_your_writes.sql), [`mysql/02_read_your_writes.sql`](./mysql/02_read_your_writes.sql), [`mongodb/02_read_your_writes.js`](./mongodb/02_read_your_writes.js)).
- Se temos múltiplos bancos de dados num schema lead/follower ou em múltiplos servidores horizontais, provavelmente NÃO.

  > Complemento, medido em [`replica_lag.sh`](./replica_lag.sh), no PostgreSQL 16: com replicação assíncrona, 497, 498 e 499 de 500 leituras no seguidor vieram sem o dado já commitado no líder. Com `synchronous_commit = remote_apply` foram 0 de 500, e com o seguidor parado por 2 s o `COMMIT` levou 1,9 s.

É sabido que não é possível garantir consistência de leitura em múltiplos bancos horizontais com dados particionados, e isso é ok: o trabalho é garantir um schema stale/fresh eficiente e tão atualizado e consistente quanto possível, sem impactar a performance dessa tx.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos tentam gravar cada estado inválido e conferem o código do erro, leem um dado logo depois de outra sessão commitar e comparam uma métrica exata com a versão atrasada dela. A leitura em líder e seguidor é medida à parte, só no PostgreSQL, pelo roteiro `replica_lag.sh`.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Chave primária repetida | `23505` | `1062` | `11000` |
| Valor único repetido | `UNIQUE`: `23505` | `UNIQUE`: `1062` | Índice único: `11000` |
| Campo obrigatório vazio | `NOT NULL`: `23502` | `NOT NULL`: `1048` | `$jsonSchema` com `required`: 121 |
| Regra de valor | `CHECK`: `23514` | `CHECK`: `3819` | `$jsonSchema` (tipo, faixa, enum): 121 |
| Filho sem pai | Chave estrangeira: `23503` | Chave estrangeira: `1452` | **Aceito.** Não existe chave estrangeira |
| Apagar pai com filho | `23503` | `1451` | **Aceito** |
| Inserir filho enquanto outra transação apaga o pai | Espera; depois `23503` | Espera; depois `1452` | Só há proteção se a transação do filho escrever no documento do pai: aí quem apaga recebe `WriteConflict` (112) |
| Métrica atrasada (*stale*) | `MATERIALIZED VIEW` + `REFRESH` | Não há materialized view: tabela de resumo recalculada | Coleção de resumo gravada por `aggregate` com `$merge` |
| Custo de cada leitura da métrica, sobre 50.000 vendas | Tabela: 271 páginas de 8 kB; view: 1 página | Exata: 50.001 linhas lidas; resumo: 1 | Exata: 50.000 documentos examinados; resumo: 1 |
| Transação aberta vê o que outra sessão commitou? | Sim, no comando seguinte (padrão `READ COMMITTED`) | **Não** (padrão `REPEATABLE READ`); sim com `READ COMMITTED` ou leitura com lock | Operação solta: sim. Dentro de transação: não |
| Leitura no seguidor logo depois do `COMMIT` no líder | Replicação assíncrona (o padrão): 497, 498 e 499 de 500 leituras vieram sem o dado. Síncrona com `remote_apply`: 0 de 500 | Não verificado aqui | Não verificado aqui |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Consistência em dados | Cada constraint recusa o estado inválido, com o seu código de erro, inclusive sob concorrência | [`01_constraints.sql`](./postgresql/01_constraints.sql) | [`01_constraints.sql`](./mysql/01_constraints.sql) | [`01_validation_and_unique.js`](./mongodb/01_validation_and_unique.js) |
| Consistência em leitura, um banco | O dado commitado aparece na leitura seguinte; quem esconde é o isolamento da leitora | [`02_read_your_writes.sql`](./postgresql/02_read_your_writes.sql) | [`02_read_your_writes.sql`](./mysql/02_read_your_writes.sql) | [`02_read_your_writes.js`](./mongodb/02_read_your_writes.js) |
| Métrica atrasada | A versão stale lê muito menos e só muda quando é atualizada | [`03_stale_metric.sql`](./postgresql/03_stale_metric.sql) | [`03_stale_metric.sql`](./mysql/03_stale_metric.sql) | [`03_stale_metric.js`](./mongodb/03_stale_metric.js) |
| Líder e seguidor | Leitura atrasada no seguidor e o preço de eliminá-la | [`replica_lag.sh`](./replica_lag.sh) | — | — |

```bash
tools/run src/race_conditions/consistency/postgresql/01_constraints.sql
tools/verify src/race_conditions/consistency      # os nove exemplos, com conferência
src/race_conditions/consistency/replica_lag.sh    # sobe e remove os próprios containers
```

`replica_lag.sh` não entra em `tools/verify`: ele cria um líder e um seguidor próprios com `docker run` (prefixo `replica_lab`, configurável por `REPLICA_LAB_PREFIX`), sem usar o `docker-compose.yml`, e remove tudo no fim. A contagem da replicação assíncrona depende da máquina e da carga; a diferença entre os dois modos, não. Trecho da saída real dele:

```text
== 1. replicação assíncrona: 500 gravações no líder, cada uma lida em seguida no seguidor ==
execução 1: 497 de 500 leituras no seguidor vieram SEM o dado já commitado no líder
execução 2: 498 de 500 leituras no seguidor vieram SEM o dado já commitado no líder
execução 3: 499 de 500 leituras no seguidor vieram SEM o dado já commitado no líder
um instante depois, linhas no líder: 1500; no seguidor: 1500
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 9 exemplos da pasta passam em `tools/verify src/race_conditions/consistency`; `replica_lag.sh` foi executado à parte, com `postgres:16-alpine` como líder e seguidor.
