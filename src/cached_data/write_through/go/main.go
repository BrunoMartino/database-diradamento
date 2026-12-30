// Write-through · Go (go-redis + pgx)
//
// A escrita só é confirmada depois de gravada no PostgreSQL e no Redis, então a
// leitura seguinte acha o valor novo no cache sem ir ao banco. O programa mostra
// as duas implementações (a aplicação escreve nos dois; uma camada de cache
// propaga), mede a latência contra escrever só no banco e contra write-back, e
// provoca falha no meio das duas escritas para mostrar que a ordem importa.
//
// Rodar: tools/run src/cached_data/write_through/go/main.go
package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sort"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/redis/go-redis/v9"
)

const (
	ttl        = 30 * time.Second // mesmo no write-through toda chave nasce com prazo
	rounds     = 200              // escritas de cada tipo na medição de latência
	key        = "write_through:product:1"
	benchKey   = "write_through:product:2"
	benchDirty = "write_through:dirty"
)

type counters struct{ hits, misses, dbReads, dbWrites, cacheWrites int }

var (
	ctx    = context.Background()
	pg     *pgx.Conn
	rd     *redis.Client
	dead   *redis.Client
	stats  counters
	checks int
)

func env(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}

func must[T any](value T, err error) T {
	if err != nil {
		fmt.Println("    ✘ erro:", err)
		os.Exit(1)
	}
	return value
}

func check(ok bool, msg string) {
	if !ok {
		fmt.Println("    ✘ não confere: " + msg)
		os.Exit(1)
	}
	checks++
	fmt.Println("    ✔ " + msg)
}

// go-redis escreve no stderr cada falha de conexão do pool. Na seção 4 a falha
// é provocada de propósito, então o log é descartado.
type quiet struct{}

func (quiet) Printf(context.Context, string, ...any) {}

// ---- banco e cache ---------------------------------------------------------

func dbRead() int {
	stats.dbReads++
	var price int
	must(0, pg.QueryRow(ctx, "SELECT price_cents FROM wt_products WHERE id = 1").Scan(&price))
	return price
}

func dbWrite(price, id int) error {
	stats.dbWrites++
	_, err := pg.Exec(ctx, "UPDATE wt_products SET price_cents = $1 WHERE id = $2", price, id)
	return err
}

func cacheWrite(price int, key string, cache *redis.Client) error {
	stats.cacheWrites++
	return cache.Set(ctx, key, price, ttl).Err()
}

// O que está no cache agora, sem contar como leitura da aplicação.
func cached() (int, bool) {
	raw, err := rd.Get(ctx, key).Result()
	if errors.Is(err, redis.Nil) {
		return 0, false
	}
	must(0, err)
	return must(strconv.Atoi(raw)), true
}

func cachedPrice() int {
	price, _ := cached()
	return price
}

// ---- implementação 1: a aplicação escreve nos dois -------------------------

// Banco primeiro, cache depois; só retorna com os dois gravados.
func writeThrough(price int, cache *redis.Client) error {
	if err := dbWrite(price, 1); err != nil {
		return err
	}
	return cacheWrite(price, key, cache)
}

// A ordem invertida, para a seção 4.
func writeCacheFirst(price int, cache *redis.Client) error {
	if err := cacheWrite(price, key, cache); err != nil {
		return err
	}
	return dbWrite(price, 1)
}

func read() int {
	if price, found := cached(); found {
		stats.hits++
		return price
	}
	stats.misses++
	price := dbRead()
	must(0, cacheWrite(price, key, rd))
	return price
}

// ---- implementação 2: o cache propaga --------------------------------------

// A aplicação só conhece esta camada; quem fala com o banco é ela.
type writeThroughCache struct {
	load func() int
	save func(price int) error
}

func (c writeThroughCache) put(price int) error {
	if err := c.save(price); err != nil { // síncrono: não confirma antes de o banco confirmar
		return err
	}
	return cacheWrite(price, key, rd)
}

func (c writeThroughCache) get() int {
	if price, found := cached(); found {
		stats.hits++
		return price
	}
	stats.misses++
	price := c.load()
	must(0, cacheWrite(price, key, rd))
	return price
}

// ---- as três escritas da medição -------------------------------------------

func benchDBOnly(price int) { must(0, dbWrite(price, 2)) }

func benchWriteThrough(price int) {
	must(0, dbWrite(price, 2))
	must(0, cacheWrite(price, benchKey, rd))
}

// Confirma só com o cache: valor e marca de dirty numa viagem (ver ../write_back).
func benchWriteBack(price int) {
	stats.cacheWrites++
	must(rd.TxPipelined(ctx, func(pipe redis.Pipeliner) error {
		pipe.Set(ctx, benchKey, price, 0)
		pipe.SAdd(ctx, benchDirty, 2)
		return nil
	}))
}

func median(values []float64) float64 {
	sort.Float64s(values)
	middle := len(values) / 2
	if len(values)%2 == 0 {
		return (values[middle-1] + values[middle]) / 2
	}
	return values[middle]
}

func pttlMs() int64 { return must(rd.PTTL(ctx, key).Result()).Milliseconds() }

func main() {
	pgURL := fmt.Sprintf("postgres://lab:lab@%s:%s/lab", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))
	pg = must(pgx.Connect(ctx, pgURL))
	defer pg.Close(ctx)
	redisHost := env("REDIS_HOST", "localhost")
	rd = redis.NewClient(&redis.Options{Addr: redisHost + ":" + env("REDIS_PORT", "56379")})
	defer rd.Close()
	// Cache fora do ar: um cliente apontado para uma porta fechada. Todo comando
	// falha de verdade, sem derrubar o Redis que os outros exemplos usam. Sem
	// DialerRetries: 1, o go-redis tenta conectar 5 vezes antes de devolver o erro.
	dead = redis.NewClient(&redis.Options{Addr: redisHost + ":1", MaxRetries: -1, DialerRetries: 1, DialTimeout: time.Second})
	redis.SetLogger(quiet{})
	defer dead.Close()

	// ---- preparação --------------------------------------------------------
	must(pg.Exec(ctx, "DROP TABLE IF EXISTS wt_products"))
	must(pg.Exec(ctx, "CREATE TABLE wt_products (id int PRIMARY KEY, name text NOT NULL, "+
		"price_cents int NOT NULL CHECK (price_cents >= 0))"))
	must(pg.Exec(ctx, "INSERT INTO wt_products VALUES (1, 'teclado', 10000), (2, 'mouse', 5000)"))
	must(rd.Del(ctx, key, benchKey, benchDirty).Result())

	fmt.Println("Write-through · Redis + PostgreSQL")

	fmt.Println("\n== 1. A aplicação escreve nos dois: só confirma depois do banco e do cache ==")
	must(0, writeThrough(11000, rd))
	check(dbRead() == 11000 && cachedPrice() == 11000, "write_through(11000) retornou com o banco e o cache em 11000")
	stats = counters{}
	allNew := true
	for i := 0; i < 10; i++ {
		allNew = allNew && read() == 11000
	}
	check(allNew && stats.hits == 10 && stats.dbReads == 0,
		"as 10 leituras seguintes são hit com 11000: 0 consultas ao banco")
	hasTTL := pttlMs() > 0 && pttlMs() <= ttl.Milliseconds()
	must(rd.Del(ctx, key).Result())
	check(hasTTL && read() == 11000 && stats.dbReads == 1 && cachedPrice() == 11000,
		"a chave tem TTL; sem ela, a leitura vai ao banco (1 consulta) e repopula o cache")

	fmt.Println("\n== 2. O cache propaga: a aplicação só fala com a camada de cache ==")
	cache := writeThroughCache{load: dbRead, save: func(price int) error { return dbWrite(price, 1) }}
	must(0, cache.put(12000))
	check(dbRead() == 12000 && cachedPrice() == 12000, "cache.put(12000) retornou com o banco e o cache em 12000")
	stats = counters{}
	check(cache.get() == 12000 && stats.dbReads == 0, "cache.get() devolve 12000 sem consulta ao banco")

	fmt.Println("\n== 3. O custo: a escrita espera as duas viagens ==")
	names := []string{"direto no banco", "write-through", "write-back"}
	writes := map[string]func(int){
		"direto no banco": benchDBOnly, "write-through": benchWriteThrough, "write-back": benchWriteBack,
	}
	trips := map[string][2]int{}
	for _, name := range names {
		stats = counters{}
		writes[name](5000)
		trips[name] = [2]int{stats.dbWrites, stats.cacheWrites}
	}
	check(trips["direto no banco"] == [2]int{1, 0} && trips["write-through"] == [2]int{1, 1} &&
		trips["write-back"] == [2]int{0, 1},
		"idas por escrita: direto no banco = 1 ao banco; write-through = 1 ao banco + 1 ao cache; write-back = 1 ao cache")
	fmt.Printf("    %d escritas de cada tipo, intercaladas (mediana por escrita)\n", rounds)
	samples := map[string][]float64{}
	for i := 0; i < rounds; i++ {
		for _, name := range names {
			started := time.Now()
			writes[name](5000 + i)
			samples[name] = append(samples[name], float64(time.Since(started).Microseconds())/1000)
		}
	}
	base := median(samples["direto no banco"])
	fmt.Printf("    ~ %-16s%6.2f ms\n", "direto no banco", base)
	for _, name := range names[1:] {
		fmt.Printf("    ~ %-16s%6.2f ms   %.1fx a escrita direto no banco\n",
			name, median(samples[name]), median(samples[name])/base)
	}
	check(median(samples["write-back"]) < base && median(samples["write-back"]) < median(samples["write-through"]),
		"write-back, que confirma só com o cache, é o mais rápido; write-through paga o banco inteiro")

	fmt.Println("\n== 4. Falha no meio: a ordem das duas escritas importa ==")
	fmt.Println("    ordem cache → banco")
	check(writeCacheFirst(-500, rd) != nil && cachedPrice() == -500 && dbRead() == 12000,
		"o banco recusa -500 (CHECK): o cliente recebe erro, mas o cache ficou com -500")
	check(read() == -500, "os leitores recebem do cache um preço que o banco nunca aceitou")
	must(0, cacheWrite(12000, key, rd))
	check(writeCacheFirst(12500, dead) != nil && cachedPrice() == 12000 && dbRead() == 12000,
		"o cache está fora do ar: a escrita para antes do banco e nada muda")
	fmt.Println("    ordem banco → cache")
	check(writeThrough(-500, rd) != nil && cachedPrice() == 12000 && dbRead() == 12000,
		"o banco recusa -500 (CHECK): a escrita para antes do cache e nada muda")
	started := time.Now()
	cacheDown := writeThrough(13000, dead) != nil
	downMs := time.Since(started).Milliseconds()
	check(cacheDown && dbRead() == 13000 && cachedPrice() == 12000,
		"o cache cai depois do COMMIT: o cliente recebe erro com o banco em 13000 e o cache em 12000")
	fmt.Printf("    ~ essa escrita levou %d ms para falhar\n", downMs)
	check(pttlMs() > 0 && pttlMs() <= ttl.Milliseconds(), "esse 12000 é velho, mas já foi verdade, e tem TTL para sair")

	must(rd.Del(ctx, key, benchKey, benchDirty).Result())
	fmt.Printf("\nOK: %d conferências\n", checks)
}
