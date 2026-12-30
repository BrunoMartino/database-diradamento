# Cache-aside — Cached data

## Intenção

*Deixar a aplicação cuidar do cache: ler dele primeiro, buscar no banco só quando faltar e, ao escrever, gravar no banco e apagar a chave para o próximo leitor repopular.*

---

## Regra de conduta

### O que fazer

- Leia do cache; no miss, leia do banco e popule o cache com **TTL**.
- Na escrita, grave no banco e **invalide** (apague) a chave, deixando o próximo leitor repopular. Não atualize o valor no cache: com dois escritores em ordem trocada, o banco ficou com a última escrita (15000) e o cache com a penúltima (14000) ([`python/main.py`](./python/main.py), seção 4).
- Ponha sempre algum TTL, porque chave sem expiração é dado velho esperando acontecer: TTL curto para dado que muda e importa, longo para dado quase estático. A ressalva é a chave do write-back que ainda não foi para o banco: ela fica sem TTL até o flush, porque com TTL expirou e levou a escrita confirmada ([`../write_back/python/main.py`](../write_back/python/main.py), seção 6).
- Limite a janela de inconsistência e aceite dado velho por segundos onde o negócio tolera. Não há eliminação perfeita sem coordenação.

### Como fazer

A leitura é um `GET`; sem valor, `SELECT` no banco e `SET` com `PX` (função `get_product`). A escrita é a função `update_price` de [`python/main.py`](./python/main.py), em que `invalidate` é um `DEL` da chave; o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

```python
def update_price(price: int) -> dict:
    """Escrita cache-aside: grava no banco e apaga a chave."""
    product = db_update(price)
    invalidate(product)
    return product
```

- **TTL curto.** A janela fica do tamanho do TTL: com 300 ms, o preço velho foi servido por 301 a 322 ms e sumiu sozinho (seção 6).
- **Versionar o valor.** Guarde a versão da linha no valor e grave no cache por um script que recusa versão menor que a da chave. Invalide deixando uma lápide com a versão nova e TTL curto: com `DEL` não sobrou versão para comparar, e o valor velho entrou (seção 7).
- **Double-delete.** Apague a chave, espere e apague de novo, com atraso maior que o tempo que o leitor leva entre ler do banco e gravar no cache. Com 200 ms de atraso, um leitor mais lento gravou depois da segunda remoção, e o valor velho ficou até o TTL (seção 8).
- **Miss em cada cliente.** Teste o miss pelo que o cliente devolve: erro `redis.Nil` no go-redis, `None` no redis-py, `false` no phpredis (compare com `=== false`) e `null` no node-redis.

### Quando fazer

- Use cache-aside como o padrão: é o que a maioria das aplicações faz de verdade. Em 10 leituras seguidas do mesmo produto, foram 1 miss, 9 hits e 1 consulta ao banco (seção 1).
- Fique só com TTL curto onde o negócio tolera dado velho pelo tempo do TTL. Acrescente versão com lápide ou double-delete onde o valor velho não pode durar o TTL inteiro: sem mitigação, o cache ficou com 16000 e o banco com 17000, com mais de 29 dos 30 segundos de TTL pela frente (seção 5).
- Não use cache para dado que muda o tempo todo e precisa ser exato (saldo, estoque no checkout): cache só adiciona uma fonte de erro.

### Quando pedir autorização ao desenvolvedor

- Antes de escolher o TTL de um dado: quanto dado velho se aceita, e por quanto tempo, é decisão do negócio.
- Antes de pôr em cache um dado que precisa ser exato (saldo, estoque no checkout).
- Antes de criar uma coluna de versão numa tabela que já existe para versionar o valor no cache.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Complementos práticos

**Cache-aside é o padrão dominante.** É o que a maioria das aplicações faz de verdade: a aplicação lê do cache; no miss, lê do banco e popula o cache com **TTL**; na escrita, grava no banco e **invalida** (apaga) a chave, deixando o próximo leitor repopular. Invalidar em vez de atualizar evita gravar no cache um valor que talvez ninguém leia, e o TTL é a rede de segurança que limita por quanto tempo um dado velho pode sobreviver a um bug de invalidação. Regra prática: TTL curto para dado que muda e importa, longo para dado quase estático, e sempre algum TTL, porque chave sem expiração é dado velho esperando acontecer. A ressalva é a chave do write-back que ainda não foi para o banco: com TTL de 200 ms ela expirou antes do flush e levou a escrita confirmada, então ali o TTL só entra depois do flush ([`../write_back/python/main.py`](../write_back/python/main.py), seção 6).

**A janela de inconsistência.** Mesmo invalidando na escrita, existe uma corrida clássica: leitor A dá miss, lê o valor velho do banco; escritor B atualiza o banco e invalida a chave; leitor A então grava no cache o valor velho que tinha lido, e ele fica lá até o TTL. Mitigações: TTL curto, versionar o valor, ou apagar a chave de novo após um atraso curto (double-delete). Versionar exige que a invalidação deixe uma lápide com a versão nova: com `DEL` não sobra versão para comparar, e o valor velho entrou. No double-delete, o atraso tem de ser maior que o tempo que o leitor leva entre ler do banco e gravar no cache ([`python/main.py`](./python/main.py), seções 7 e 8). Não há eliminação perfeita sem coordenação; o que se faz é **limitar a janela** e aceitar dado velho por segundos onde o negócio tolera.

> Complemento, medido em [`python/main.py`](./python/main.py), seção 5: depois da corrida o banco tinha 17000 e o cache 16000; as 5 leituras seguintes foram hit com 16000, e a chave ainda tinha mais de 29 dos 30 segundos de TTL pela frente.

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem, com a mesma história e a mesma saída, lê e grava em PostgreSQL e Redis de verdade, conta hits, misses e consultas ao banco e reproduz a corrida passo a passo, em ordem controlada. Os resultados são iguais nas quatro linguagens; muda o que cada cliente de Redis devolve:

| | Go (go-redis) | Python (redis-py) | PHP (phpredis) | TypeScript (node-redis) |
| --- | --- | --- | --- | --- |
| Exemplo | [`go/main.go`](./go/main.go) | [`python/main.py`](./python/main.py) | [`php/main.php`](./php/main.php) | [`ts/main.ts`](./ts/main.ts) |
| `GET` de chave que não existe | Erro `redis.Nil` | `None` | `false` | `null` |
| `PTTL` de chave sem TTL | `time.Duration(-1)`, ou seja, -1 nanossegundo, não -1 ms | `-1` | `-1` | `-1` |

| Seção do programa | O que prova |
| --- | --- |
| 1. Leitura | Em 10 leituras seguidas do mesmo produto, 1 miss, 9 hits e 1 consulta ao banco |
| 2. TTL | Outro sistema altera a linha direto no banco e não avisa o cache. Com TTL de 1.000 ms, o cache serve o preço velho até expirar, e a leitura seguinte dá miss e traz o preço novo. Sem TTL (`PTTL` devolve `-1`), o cache continua servindo o preço velho |
| 3. Escrita | Depois de gravar no banco e apagar a chave, a leitura seguinte dá miss e traz o valor novo |
| 4. Invalidar ou atualizar | Em 5 escritas seguidas sem leitura entre elas, atualizar grava 5 valores no cache que nunca são lidos; invalidar não grava nenhum. Atualizando, dois escritores em ordem trocada deixam o banco com a última escrita (15000) e o cache com a penúltima (14000); apagando a chave, a ordem das duas remoções não importa |
| 5. Janela de inconsistência | O leitor atrasado grava o valor velho depois da invalidação, e ele fica até o TTL |
| 6. Mitigação: TTL curto | Com TTL de 300 ms, o preço velho foi servido por 301 a 322 ms (32 execuções, 8 por linguagem) e sumiu sozinho. A janela tem o tamanho do TTL |
| 7. Mitigação: versionar o valor | O valor leva a versão da linha, e um script só grava no cache se a versão que chega não for menor que a da chave. Invalidando com `DEL` não sobra versão para comparar, e o valor velho entra. Com a invalidação deixando uma lápide com a versão nova, a gravação atrasada é recusada. A lápide também expira: um leitor mais lento que o TTL dela (1000 ms no teste) grava o valor velho |
| 8. Mitigação: double-delete | O escritor apaga a chave, espera 200 ms e apaga de novo. A segunda remoção apaga o valor velho que o leitor gravou no intervalo. Um leitor mais lento que o atraso grava depois da segunda remoção, e o valor velho fica até o TTL |

```bash
tools/run src/cached_data/cache_aside/python/main.py
tools/verify src/cached_data/cache_aside       # as quatro linguagens
```

## Verificado em

Redis 7.4.12 e PostgreSQL 16.15, com Go 1.27.2 (go-redis 9.24.1, pgx 5.14.1), Python 3.14.8 (redis-py 8.2.1, psycopg 3.3.11), PHP 8.4.29 (phpredis 6.4.0) e Node.js 24.21.0 (node-redis 4.7.1, pg 8.23.1), em 2026-12-30. Os 4 exemplos da pasta passam em `tools/verify src/cached_data/cache_aside`.
