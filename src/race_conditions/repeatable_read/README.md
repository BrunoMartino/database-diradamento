# Repeatable read — Race conditions

## Intenção

*Mostrar o que duas transações em `REPEATABLE READ` enxergam uma da outra e como travar a linha, ou a tabela, antes de executar uma transação real.*

---

## Regra de conduta

### O que fazer

- Numa tx real, obrigue primeiro o lock da linha ou mesmo da tabela antes de executar: o da tabela no PostgreSQL, o da linha no MySQL, um documento de guarda no MongoDB ([`03_lock_first`](./postgresql/03_lock_first.sql)).
- Não conte com o `REPEATABLE READ` sozinho para pôr uma tx depois da outra: com as duas abertas ao mesmo tempo, a troca deste tema terminou em (`bb`, `aa`) no PostgreSQL e no MongoDB, sem espera e sem erro ([`postgresql/01_swap_concurrent.sql`](./postgresql/01_swap_concurrent.sql), [`mongodb/01_swap_concurrent.js`](./mongodb/01_swap_concurrent.js)).
- No PostgreSQL e no MongoDB, trate o retry: quando duas tx gravam a mesma linha, a segunda é abortada (`40001` no PostgreSQL, depois que a primeira commita; `WriteConflict` 112 no MongoDB, na hora) e tem de ser refeita inteira ([`postgresql/02_same_row_conflict.sql`](./postgresql/02_same_row_conflict.sql), [`mongodb/02_same_document_conflict.js`](./mongodb/02_same_document_conflict.js)).
- No MySQL, não espere um erro avisar do conflito: ler com `SELECT` comum, decidir na aplicação e gravar pela chave sobrescreveu a escrita da outra tx sem erro nenhum ([`mysql/02_same_row_conflict.sql`](./mysql/02_same_row_conflict.sql)).

### Como fazer

- **PostgreSQL:** trave a tabela com `LOCK TABLE` logo depois do `BEGIN`, antes do primeiro comando que lê ou grava. tx2 espera ali e só depois enxerga os dados, já com o resultado de tx1. Trecho de [`postgresql/03_lock_first.sql`](./postgresql/03_lock_first.sql):

  ```sql
  BEGIN ISOLATION LEVEL REPEATABLE READ;
  LOCK TABLE swap_rows IN SHARE ROW EXCLUSIVE MODE;
  UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';
  ```

- **PostgreSQL:** não use o lock da linha (`SELECT ... FOR UPDATE`) sem retry nesse nível: tx2 espera, acorda com `40001` e tem de ser repetida. Em `READ COMMITTED` o mesmo `FOR UPDATE` espera, relê e segue sem erro ([`postgresql/03_lock_first.sql`](./postgresql/03_lock_first.sql)).
- **MySQL:** trave as linhas com `SELECT ... FOR UPDATE` como primeiro passo da tx. tx2 espera e, quando acorda, lê o dado atual, sem erro. Trecho de [`mysql/03_lock_first.sql`](./mysql/03_lock_first.sql):

  ```sql
  SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
  START TRANSACTION;
  SELECT id FROM swap_rows ORDER BY id FOR UPDATE;
  UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';
  ```

- **MongoDB:** não existe o nível nem `LOCK TABLE`. Faça da primeira operação da transação uma escrita num documento de guarda: quem chega depois recebe `WriteConflict` (112) e repete ([`mongodb/03_lock_first.js`](./mongodb/03_lock_first.js)).

### Quando fazer

- Trave antes de executar sempre que a tx lê, decide e grava, e o resultado tem de ser o de uma tx depois da outra: com o lock, a troca terminou em (`aa`, `aa`) nos três bancos ([`03_lock_first`](./postgresql/03_lock_first.sql)).
- Não troque o lock por `REPEATABLE READ`: no PostgreSQL a mesma troca terminou igual em `READ COMMITTED` e em `REPEATABLE READ`, em (`bb`, `aa`) ([`postgresql/01_swap_concurrent.sql`](./postgresql/01_swap_concurrent.sql)).

### Quando pedir autorização ao desenvolvedor

- Antes de pôr uma transação em `REPEATABLE READ` sem a feature pedir: quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, pergunte ao desenvolvedor sobre o isolamento naquela transação, tabela ou banco ([`isolation`](../isolation)).
- Antes de trocar o nível de isolamento padrão do banco: o nível se pede por transação.
- No PostgreSQL, antes de escolher entre `LOCK TABLE` e `SELECT ... FOR UPDATE` com retry do `40001`: de um lado toda tx que pede o mesmo lock da tabela espera, do outro a tx que perde é repetida.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre o repeatable read

```text
tx1 muda de aa para bb
tx2 muda de bb para aa

aa           bb                           bb
             bb - duplicado não toca
      tx1 =>
      tx2 =>
             aa - duplicado não toca
bb           aa                           aa
```

- tx1 não vê a mudança feita pela tx2 e ignora o novo `aa`
- tx2 não vê a mudança feita pela tx1 e ignora o novo `bb`

É assim no PostgreSQL e no MongoDB, com as duas tx abertas ao mesmo tempo ([`postgresql/01_swap_concurrent.sql`](./postgresql/01_swap_concurrent.sql), [`mongodb/01_swap_concurrent.js`](./mongodb/01_swap_concurrent.js)). No MySQL o `UPDATE` de tx2 espera tx1, enxerga o novo `bb` e altera as 2 linhas, e a tabela termina em (`aa`, `aa`) ([`mysql/01_swap_concurrent.sql`](./mysql/01_swap_concurrent.sql)).

Isso aqui funcionou porque não tinha concorrência pela mesma linha, e o isolamento impediu que as duplicatas de valor vivessem, mas uma tx real precisaria obrigar primeiro o lock da linha ou mesmo da tabela antes de executar. No PostgreSQL quem entrega isso sem erro é o lock da tabela, antes do primeiro comando; o lock da linha faz tx2 esperar e terminar em `40001`. No MySQL basta o lock da linha ([`postgresql/03_lock_first.sql`](./postgresql/03_lock_first.sql), [`mysql/03_lock_first.sql`](./mysql/03_lock_first.sql)).

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos rodam o cenário na tabela `swap_rows (id, val)`, com as linhas (1, `aa`) e (2, `bb`) e as duas transações abertas ao mesmo tempo, e conferem em cada banco quem espera, quem recebe erro e como a tabela termina.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Como se pede | `BEGIN ISOLATION LEVEL REPEATABLE READ` | É o padrão do banco; por transação, `SET TRANSACTION ISOLATION LEVEL REPEATABLE READ` | Não existe o nível. O equivalente é a transação multi-documento, que lê de um snapshot |
| A troca `aa`/`bb` | Ninguém espera, nenhum erro, resultado (`bb`, `aa`) | tx2 espera tx1 e depois altera **2** linhas; resultado (`aa`, `aa`) | Ninguém espera, nenhum erro, resultado (`bb`, `aa`) |
| O que o `UPDATE` enxerga | O snapshot da transação | O dado commitado mais recente, não o snapshot. O snapshot vale só para `SELECT` comum | O snapshot da transação |
| O que o `UPDATE` de tx1 trava, alterando 1 de 2 linhas | A outra linha ficou livre: tx2 gravou nela sem esperar | 3 locks de registro: as duas linhas examinadas e o fim do índice | O outro documento ficou livre |
| As duas gravando a mesma linha | A segunda espera; se a primeira commita, erro `40001` | A segunda espera, acorda e grava sem erro: 0 linhas se o filtro é pelo valor, lost update se é pela chave | A segunda recebe `WriteConflict` (112) na hora, sem esperar |
| Travar antes de executar | `LOCK TABLE` antes do primeiro comando: (`aa`, `aa`) sem erro. `SELECT ... FOR UPDATE`: `40001` e retry | `SELECT ... FOR UPDATE`: espera e lê o dado atual; (`aa`, `aa`) sem erro | Escrita num documento de guarda: `WriteConflict` e retry |
| A mesma troca em `READ COMMITTED` | (`bb`, `aa`), igual ao `REPEATABLE READ` | (`bb`, `aa`): tx1 só segura o lock da linha que alterou e tx2 não espera | — |
| Erro que a aplicação tem de repetir | `40001` | Nenhum neste cenário | 112, com o rótulo `TransientTransactionError` |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| A troca com as duas abertas | O resultado do cenário quando há concorrência de verdade | [`01_swap_concurrent.sql`](./postgresql/01_swap_concurrent.sql) | [`01_swap_concurrent.sql`](./mysql/01_swap_concurrent.sql) | [`01_swap_concurrent.js`](./mongodb/01_swap_concurrent.js) |
| As duas na mesma linha | O que o nível faz quando as escritas colidem | [`02_same_row_conflict.sql`](./postgresql/02_same_row_conflict.sql) | [`02_same_row_conflict.sql`](./mysql/02_same_row_conflict.sql) | [`02_same_document_conflict.js`](./mongodb/02_same_document_conflict.js) |
| Travar antes de executar | Como chegar ao resultado de uma depois da outra | [`03_lock_first.sql`](./postgresql/03_lock_first.sql) | [`03_lock_first.sql`](./mysql/03_lock_first.sql) | [`03_lock_first.js`](./mongodb/03_lock_first.js) |

```bash
tools/run src/race_conditions/repeatable_read/postgresql/01_swap_concurrent.sql
tools/verify src/race_conditions/repeatable_read      # todos, com conferência
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 9 exemplos da pasta passam em `tools/verify src/race_conditions/repeatable_read`.
