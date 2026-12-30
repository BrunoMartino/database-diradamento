# Cache stampede — Cached data

## Intenção

*Impedir que a expiração de uma chave quente mande todas as requisições ao banco ao mesmo tempo.*

---

## Regra de conduta

### O que fazer

- Proteja a chave quente contra a própria expiração. Sem proteção, 50 requisições simultâneas numa chave que acabou de expirar viraram 50 consultas ao banco para o mesmo valor ([`python/main.py`](./python/main.py), seção 1).
- Mitigue com lock de recomputação (só um recalcula, os outros esperam ou servem o valor velho), jitter no TTL (expirações espalhadas no tempo em vez de sincronizadas) e refresh antecipado antes de expirar.
- Cacheie também o "não existe" (negative caching, com TTL curto), para buscas repetidas de chave inexistente não martelarem o banco.
- Dê expiração ao lock, maior que o tempo de recalcular, e libere conferindo o dono. Um lock abandonado com 400 ms de expiração barrou a tentativa seguinte e, passado esse tempo, outro conseguiu; o dono antigo tentou liberar com o token dele, e o script não apagou o lock do novo dono (seção 2).

### Como fazer

No Redis, o lock é um `SET` com `NX` e `PX`, e a liberação é um script que confere o token. De [`python/main.py`](./python/main.py); o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

```python
def acquire() -> str | None:
    """Lock de recomputação: SET NX com expiração. Devolve o token de quem ganhou."""
    token = uuid.uuid4().hex
    return token if rd.set(LOCK, token, nx=True, px=LOCK_TTL_MS) else None

# Só apaga o lock se ele ainda for de quem pede (o token confere).
RELEASE = rd.register_script("""
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
""")
```

- **Quem perde o lock.** Escolha entre esperar o valor aparecer no cache, relendo até um prazo (`lock_and_wait`), e responder com o valor velho (`lock_and_serve_stale`). Para servir o valor velho, os exemplos guardam o valor com TTL longo e o prazo de validade numa chave `:fresh`.
- **Jitter.** Some ao TTL um valor aleatório. No teste, 600 ± 300 ms (seção 5).
- **Refresh antecipado.** Quem lê e encontra o TTL restante abaixo de um limite tenta o lock; quem ganha recalcula e regrava a chave, e os outros seguem servindo o valor do cache (`early_refresh`, seção 4).
- **Cache negativo.** Grave um marcador de "não existe" com TTL curto. Nos exemplos é uma string vazia com TTL de 1.000 ms (seção 6).
- **Memcached.** O lock é `add chave token <segundos>` (seção 7). No pymemcache 4.0.0, passe `noreply=False`: com o padrão, `add` não espera a resposta do servidor e devolve `True` sempre.

### Quando fazer

- Use o lock com espera quando a resposta tem de ser a nova. O banco recebeu 1 consulta, e as outras 49 requisições esperaram o tempo dela: mediana de 410 a 448 ms (seção 2).
- Use o lock servindo o valor velho onde o negócio tolera dado velho por instantes. As outras 49 responderam com mediana de 1 a 24 ms e receberam `report v1` com o banco já em `report v2` (seção 3).
- Use refresh antecipado quando a chave quente não pode dar miss. De 50 requisições, 1 renovou a chave e 49 foram hit (seção 4).
- Use jitter quando muitas chaves são gravadas no mesmo instante. Ele não reduz o total de consultas, só espalha: de 200 chaves, expiraram 200 no mesmo intervalo de 50 ms sem jitter e de 20 a 29 com, e o banco recebeu 200 consultas nos dois casos (seção 5).
- Use cache negativo para buscas repetidas de chave inexistente: 20 buscas foram 20 consultas sem ele e 1 com. Mantenha o TTL curto, porque a linha criada no banco só apareceu depois de o TTL do "não existe" vencer (seção 6).

### Quando pedir autorização ao desenvolvedor

- Antes de servir valor velho durante a recomputação: quem não espera recebe dado velho, e aceitar isso é decisão do negócio.
- Antes de escolher o TTL do "não existe": por esse tempo, o que acabou de ser criado continua aparecendo como inexistente.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Complementos práticos

**Cache stampede.** Chave quente expira e mil requisições simultâneas dão miss e vão todas ao banco ao mesmo tempo: o cache, ao expirar, vira um amplificador de carga justamente no dado mais pedido. Mitigações: **lock de recomputação** (só um recalcula, os outros esperam ou servem o valor velho), **jitter no TTL** (expirações espalhadas no tempo em vez de sincronizadas) e refresh antecipado antes de expirar. Vale também cachear o "não existe" (negative caching, com TTL curto) para buscas repetidas de chave inexistente não martelarem o banco.

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem, com a mesma história e a mesma saída: 50 requisições simultâneas largam juntas de uma barreira sobre uma chave do Redis que acabou de expirar, e a consulta ao PostgreSQL leva 400 ms. As consultas são contadas no banco, por uma sequence que a função `cs_load_report` avança a cada chamada. As contagens são iguais nas quatro linguagens; muda o jeito de pôr 50 requisições no ar ao mesmo tempo e o que cada cliente devolve para quem perde o lock:

| | Go | Python | PHP | TypeScript |
| --- | --- | --- | --- | --- |
| Exemplo | [`go/main.go`](./go/main.go) | [`python/main.py`](./python/main.py) | [`php/main.php`](./php/main.php) | [`ts/main.ts`](./ts/main.ts) |
| As 50 requisições | 50 goroutines, pool `pgxpool` | 50 threads, uma conexão `psycopg` por thread | 50 processos (`pcntl_fork`), cada um com as próprias conexões | 50 promises num `Promise.all`, `pg.Pool` de 50 conexões |
| `SET ... NX PX` para quem perde | `SetNX` devolve `false` | `set(nx=True)` devolve `None` | `set(..., ['nx', 'px' => ...])` devolve `false` | `set(..., { NX: true, PX })` devolve `null` |
| `add` do Memcached para quem perde | Erro `memcache.ErrNotStored` | `False`, mas só com `noreply=False` | `false` | `false` |

O `noreply` do pymemcache foi medido à parte: três `add` seguidos na mesma chave devolveram `True, True, True` com o padrão `noreply=True` e `True, False, False` com `noreply=False`.

| Seção do programa | O que prova |
| --- | --- |
| 1. Sem proteção | As 50 requisições dão miss, e o banco recebe 50 consultas para o mesmo valor |
| 2. Lock, os outros esperam | 1 consulta; as outras 49 esperam o tempo da consulta: mediana de 410 a 448 ms. Um lock abandonado com 400 ms de expiração barra a tentativa seguinte e, passado esse tempo, outro consegue. O dono antigo tenta liberar com o token dele, e o script não apaga o lock do novo dono |
| 3. Lock, os outros servem o valor velho | 1 consulta; as outras 49 respondem com mediana de 1 a 24 ms e recebem `report v1` com o banco já em `report v2` |
| 4. Refresh antecipado | Com a chave a 1.500 ms de expirar e limite de 2.000 ms, 1 requisição renova a chave (1 consulta ao banco) e 49 são hit; nenhuma dá miss. Nas 50 seguintes, com o TTL renovado, 50 hits e nenhuma consulta |
| 5. Jitter | 200 chaves gravadas juntas e lidas a cada 50 ms. Com TTL de 600 ms para todas, as 200 expiram na mesma leitura. Com 600 ± 300 ms, o intervalo de 50 ms mais cheio tem de 20 a 29 expirações (32 execuções), espalhadas entre 300 e 900 ms. Nos dois casos, 200 consultas |
| 6. Cache negativo | 20 buscas pelo mesmo id inexistente: 20 consultas ao banco sem cache negativo, 1 com ele. Com TTL de 1.000 ms no "não existe", a linha é criada no banco e o cache continua respondendo "não existe" até o TTL vencer |
| 7. Memcached | 50 `add` simultâneos na mesma chave: 1 ganha, 49 recebem "já existe" |

As medianas são de 12 execuções (3 por linguagem) numa máquina de 7 núcleos dividida com outros processos (load average entre 4 e 8). Tempo varia de máquina para máquina; o número de consultas, não.

```bash
tools/run src/cached_data/cache_stampede/go/main.go
tools/verify src/cached_data/cache_stampede    # as quatro linguagens
```

## Verificado em

Redis 7.4.12, Memcached 1.6.47 e PostgreSQL 16.15, com Go 1.27.2 (go-redis 9.24.1, gomemcache, pgx 5.14.1), Python 3.14.8 (redis-py 8.2.1, pymemcache 4.0.0, psycopg 3.3.11), PHP 8.4.29 (phpredis 6.4.0, ext-memcached 3.4.0) e Node.js 24.21.0 (node-redis 4.7.1, memjs 1.3.2, pg 8.23.1), em 2026-12-30. Os 4 exemplos da pasta passam em `tools/verify src/cached_data/cache_stampede`.
