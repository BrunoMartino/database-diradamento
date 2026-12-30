# Write-through — Cached data

## Intenção

*Só confirmar a escrita depois de gravada no banco e no cache, para que a leitura seguinte ache o valor novo no cache sem ir ao banco.*

---

## Regra de conduta

### O que fazer

- Só confirme a escrita ao cliente depois de gravada **no cache e no banco**.
- Grave no banco primeiro e no cache depois. Com o cache primeiro, quando o banco recusou a escrita os leitores receberam do cache um valor que o banco nunca aceitou; com o banco primeiro, a falha do cache deixou no cache o valor anterior, com TTL para sair ([`python/main.py`](./python/main.py), seção 4).
- Grave a chave do cache com TTL: "sempre algum TTL, porque chave sem expiração é dado velho esperando acontecer". A ressalva dessa regra é a chave do write-back que ainda não foi para o banco: ver [`write_back`](../write_back).

### Como fazer

A aplicação escreve nos dois. Função `write_through` de [`python/main.py`](./python/main.py); o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

```python
def write_through(price: int, cache: redis.Redis = rd) -> None:
    """Banco primeiro, cache depois; só retorna com os dois gravados."""
    db_write(price)
    cache_write(price, cache=cache)
```

- Para o cache que propaga, ponha as duas escritas numa camada só, a única que fala com o cache. Nos exemplos é a classe `WriteThroughCache`, e o resto do código só chama `cache.put()` e `cache.get()` (seção 2).
- Na escrita no cache, passe o TTL junto com o valor: `cache.set(key, price, px=TTL_MS)`.
- Configure o cliente de Redis para falhar na hora quando o cache está fora do ar. Com a configuração padrão a escrita espera, e no node-redis fica parada numa fila; a opção de cada cliente está na tabela por linguagem, abaixo.

### Quando fazer

- Use write-through quando a leitura precisa ver dado recente. Nas duas implementações, as 10 leituras depois da escrita foram hit com o valor novo, sem consulta ao banco (seções 1 e 2).
- Para dado que não pode sumir, a confirmação tem que esperar a fonte: use write-through ou escrita direto no banco.
- Não use para deixar a escrita mais rápida: o write-through acelera leitura à custa de não acelerar (ou até desacelerar) a escrita. A mediana ficou entre 1,05× e 1,33× a de uma escrita direto no banco (seção 3).

### Quando pedir autorização ao desenvolvedor

- Antes de trocar write-through por [write-back](../write_back) para ganhar velocidade de escrita: aceitar a perda da última escrita é decisão do negócio.
- Antes de definir o que o cliente recebe quando o cache falha depois de o banco gravar. No exemplo ele recebe erro com a escrita já gravada no banco (seção 4).
- Antes de escolher o TTL das chaves: é por quanto tempo um valor velho pode ficar no cache depois de uma falha.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## 5. Write-through: escrita síncrona nos dois

No write-through, a escrita só é confirmada ao cliente depois de gravada **no cache e no banco**. Leitura posterior tende a enxergar o dado recente, porque o cache nunca fica para trás em relação ao que foi confirmado.

Duas implementações:

1. **A aplicação escreve nos dois:** atualiza banco e cache (ou invalida a chave) na mesma operação. É aqui que se menciona de passagem o padrão **[cache-aside](../cache_aside)** e serviços da AWS, sem detalhar.
2. **O cache propaga:** a aplicação escreve no cache, e o próprio cache grava sincronamente no armazenamento principal antes de confirmar.

```mermaid
sequenceDiagram
    participant App as Aplicação
    participant Cache as Cache
    participant DB as Banco
    App->>Cache: escreve valor novo
    Cache->>DB: grava (síncrono)
    DB-->>Cache: confirmado
    Cache-->>App: ok — só agora responde
```

> Complemento, medido em [`python/main.py`](./python/main.py), seção 2: com Redis, o cache que propaga é uma camada da aplicação, a única a falar com o Redis. A escrita por ela retornou com o banco e o cache no valor novo, como na implementação 1.

**Vantagem:** consistência forte entre cache e fonte para o que foi escrito, enquanto as duas escritas dão certo; leitura raramente vê dado velho. Se uma falha entre as duas, cache e fonte ficam diferentes, e a ordem decide como: gravando no cache primeiro, o banco recusou a escrita e os leitores receberam do cache um valor que o banco nunca aceitou; gravando no banco primeiro, a falha do cache deixou no cache o valor anterior, com TTL para sair ([`python/main.py`](./python/main.py), seção 4).

**Custo:** latência de escrita. O cliente espera a viagem completa, incluindo o banco lento que o cache existia para evitar. Na prática, o write-through acelera leitura à custa de não acelerar (ou até desacelerar) a escrita.

> Complemento, medido em [`python/main.py`](./python/main.py) e nos outros três programas, seção 3: em 12 execuções, a mediana de uma escrita write-through ficou entre 1,05× e 1,33× a de uma escrita direto no banco. A tabela está na seção seguinte.

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem, com a mesma história e a mesma saída, grava em PostgreSQL e Redis de verdade e confere, contando as idas ao banco e ao cache, o que ficou em cada lado depois de cada escrita. Os resultados são iguais nas quatro linguagens; muda o que cada cliente de Redis faz com o cache fora do ar:

| | Go (go-redis 9.24.1) | Python (redis-py 8.2.1) | PHP (phpredis 6.4.0) | TypeScript (node-redis 4.7.1) |
| --- | --- | --- | --- | --- |
| Exemplo | [`go/main.go`](./go/main.go) | [`python/main.py`](./python/main.py) | [`php/main.php`](./php/main.php) | [`ts/main.ts`](./ts/main.ts) |
| Redis inacessível, configuração padrão do cliente | 5 tentativas de conexão; erro depois de 0,4 s | 10 tentativas com espera crescente; `ConnectionError` depois de 4,5 s | `connect` lança `RedisException` na hora; os comandos seguintes também | O comando fica numa fila enquanto o cliente tenta reconectar; depois de 5 s ainda não tinha falhado |
| Opção que os exemplos usam para falhar na hora | `MaxRetries: -1`, `DialerRetries: 1` | `retry=Retry(NoBackoff(), 0)` | Nenhuma | `reconnectStrategy: false` |
| Tempo da escrita que falha, com essa opção | 1 a 3 ms | 2 a 4 ms | 1 a 3 ms | 2 a 4 ms em 9 execuções; 29 e 67 ms em duas |

A linha da configuração padrão foi medida à parte, com cada cliente apontado para uma porta fechada, uma execução por cliente. A do tempo é a linha `~ essa escrita levou ... para falhar` dos exemplos, em 11 execuções por linguagem.

Latência, em 200 escritas de cada tipo, intercaladas:

| Escrita | Viagens | Mediana por escrita | Em relação à escrita direto no banco |
| --- | --- | --- | --- |
| Direto no banco | 1 ao banco | 1,5 a 3,6 ms (mediana 2,1 ms) | 1,0× |
| Write-through | 1 ao banco + 1 ao cache | 1,6 a 4,0 ms (mediana 2,5 ms) | 1,05× a 1,33× (mediana 1,17×) |
| Write-back | 1 ao cache | 0,14 a 0,41 ms (mediana 0,34 ms) | 5 a 15 vezes mais rápida (mediana 7 vezes) |

As faixas são de 12 execuções (3 por linguagem), com PostgreSQL 16, Redis 7 e a aplicação na mesma máquina de 7 núcleos, dividida com outros processos (load average entre 4 e 8). Tempo varia de máquina para máquina. Em outras 32 execuções, com a máquina bem mais carregada (load average de 16 a 48), a relação do write-through ficou entre 0,9× e 1,4×.

| Seção do programa | O que prova |
| --- | --- |
| 1. A aplicação escreve nos dois | A escrita retorna com banco e cache gravados; nas 10 leituras seguintes, 10 hits e 0 consultas ao banco. A chave tem TTL |
| 2. O cache propaga | O mesmo resultado, com a aplicação falando só com a camada de cache: uma classe que é a única a falar com o Redis |
| 3. O custo | As viagens contadas e a latência da tabela acima |
| 4. Falha no meio | Ordem cache → banco, com o banco recusando a escrita (um `CHECK` violado): o cliente recebe erro, e os leitores recebem do cache um valor que o banco nunca aceitou. Ordem banco → cache, com o cache fora do ar (um cliente apontado para uma porta fechada): o cliente recebe erro com o banco em 13000 e o cache em 12000, o valor anterior, com TTL para sair. Nas outras duas combinações nada muda |

```bash
tools/run src/cached_data/write_through/go/main.go
tools/verify src/cached_data/write_through     # as quatro linguagens
```

## Verificado em

Redis 7.4.12 e PostgreSQL 16.15, com Go 1.27.2 (go-redis 9.24.1, pgx 5.14.1), Python 3.14.8 (redis-py 8.2.1, psycopg 3.3.11), PHP 8.4.29 (phpredis 6.4.0) e Node.js 24.21.0 (node-redis 4.7.1, pg 8.23.1), em 2026-12-30. Os 4 exemplos da pasta passam em `tools/verify src/cached_data/write_through`.
