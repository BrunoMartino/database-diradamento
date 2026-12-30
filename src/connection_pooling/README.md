# Connection pooling

## Por onde começar

| Situação | O que fazer | Tema |
| --- | --- | --- |
| A aplicação abre e fecha uma conexão a cada requisição | Crie **um** pool na subida do servidor e chame `pool.query(sql)`. No MongoDB, um cliente para a aplicação inteira | [Pool × conexão nova](./pool_vs_new_connection) |
| Várias queries precisam ser atômicas (uma transação) | Peça um cliente ao pool, execute as queries nele e libere-o de volta, sempre. No MongoDB, use a mesma sessão em todas as operações | [Transação no pool](./pooled_transactions) |
| O pool satura, ou a aplicação tem muitas instâncias | Dimensione `max` para caber no limite do banco com folga, ponha tempo de espera finito e, se a soma dos pools explodir, um pooler externo | [Dimensionar o pool](./pool_sizing) |

## Regra de conduta

### O que fazer sem perguntar

- Crie **um** objeto `Pool` na subida do servidor, não por requisição, e não gerencie conexão na aplicação: chame `pool.query(sql)` e deixe o pool escolher uma conexão livre, executar e devolvê-la ao conjunto ([`pool_vs_new_connection`](./pool_vs_new_connection)).
- Nunca mande `SELECT *` sem limite/paginação para produção: é a pior query possível ([`pool_vs_new_connection`](./pool_vs_new_connection)).
- Use `pool.query` só para query avulsa. Para uma **transação**, use a **mesma** conexão do início ao fim (no MongoDB, a mesma sessão): peça um cliente ao pool, trave-o para você, execute as queries e libere-o de volta ([`pooled_transactions`](./pooled_transactions)).
- Nunca esqueça o release: é o vazamento clássico. Libere num `finally` (`defer` em Go, `with` em Python) ([`pooled_transactions`](./pooled_transactions)).
- Dimensione `max`: mais conexão não é mais performance. Dezenas costumam bastar por instância da aplicação, e o total (instâncias × `max`) precisa caber no `max_connections` do banco com folga ([`pool_sizing`](./pool_sizing)).
- Trate a fila como feature: quando o pool satura, as requisições esperam no cliente, que é o lugar certo. Ponha `connectionTimeoutMillis` finito, que transforma espera infinita em erro tratável e em sinal de saturação para monitorar ([`pool_sizing`](./pool_sizing)).
- Com serverless ou muitas instâncias, ponha um pooler externo (PgBouncer em modo `transaction`, ou o pooler do provedor) entre aplicação e banco ([`pool_sizing`](./pool_sizing)).
- Não espere que o pool conserte query lenta: ele elimina o custo de conectar, não o de executar ([`pool_sizing`](./pool_sizing)).

### Quando pedir autorização ao desenvolvedor

- Antes de trocar a forma como uma aplicação que já está no ar abre conexões, ou de mudar `max` e o tempo de espera do pool dela.
- Antes de mudar configuração do servidor de banco: `max_connections` e os tempos limite de sessão e de transação parada.
- Antes de instalar um pooler externo entre a aplicação e o banco, e antes de usar o modo `transaction` dele numa aplicação que depende de estado de sessão.
- No que este assunto não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

## O padrão

**Connection pooling** é manter um conjunto de conexões já abertas, geralmente TCP, e deixar vários clientes **compartilharem** esse conjunto, em vez de cada um abrir e fechar a sua. Ele resolve dois problemas ao mesmo tempo:

1. **Estabelecer conexão é caro:** handshake TCP, handshake do protocolo do banco, autenticação, alocação de recursos no servidor, e fechar também custa. Pagar isso a cada requisição é desperdício.
2. **O servidor tem limite de conexões:** banco aceita um número finito de conexões simultâneas, mas a aplicação pode ter muito mais clientes que isso. O pool é o porteiro que enfileira.

O exemplo do texto compara os dois jeitos numa API REST Express + biblioteca `pg`, consultando uma tabela `employees` num PostgreSQL local (Docker).

## O que os exemplos provam

O texto trata de PostgreSQL com Node.js. Como complemento, os exemplos de cada tema repetem as medições em PostgreSQL, MySQL e MongoDB, com Go, Python, PHP e TypeScript, sem a camada HTTP: há um `main` por banco e por linguagem, em `<tema>/{postgresql,mysql,mongodb}/{go,python,php,ts}/`. As tabelas com o que foi medido estão no README de cada tema.

```bash
tools/run src/connection_pooling/pool_vs_new_connection/postgresql/go/main.go
tools/verify src/connection_pooling          # todos os exemplos do assunto, com conferência
```
