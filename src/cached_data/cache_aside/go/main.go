// Cache-aside · Go (go-redis + pgx)
//
// A aplicação lê do Redis; no miss, lê do PostgreSQL e grava no cache com TTL;
// na escrita, grava no banco e apaga a chave. O programa conta hits, misses e
// consultas ao banco, reproduz em ordem controlada a janela de inconsistência
// (o leitor atrasado grava o valor velho depois da invalidação) e mede o que
// cada mitigação muda: TTL curto, valor versionado e double-delete.
//
// Rodar: tools/run src/cached_data/cache_aside/go/main.go
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/redis/go-redis/v9"
)

const (
	ttlMs          = 30_000 // TTL de trabalho: toda chave nasce com prazo
	bugTTLMs       = 1_000  // TTL da seção 2: quanto dura o dado velho de uma invalidação esquecida
	shortTTLMs     = 300    // TTL curto da seção 6
	tombstoneTTLMs = 1_000  // por quanto tempo a lápide da seção 7 guarda a versão
	delayMs        = 200    // atraso da segunda remoção do double-delete
	key            = "cache_aside:product:1"
)

type product struct {
	ID         int    `json:"id,omitempty"`
	Name       string `json:"name,omitempty"`
	PriceCents int    `json:"price_cents,omitempty"`
	Version    int    `json:"version"`
	Tombstone  bool   `json:"tombstone,omitempty"`
}

type counters struct{ hits, misses, dbReads, cacheSets int }

var (
	ctx    = context.Background()
	pg     *pgx.Conn
	rd     *redis.Client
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

func sleepMs(ms int) { time.Sleep(time.Duration(ms) * time.Millisecond) }

func encode(p product) string { return string(must(json.Marshal(p))) }

// ---- banco: a fonte da verdade ---------------------------------------------

func scan(row pgx.Row) product {
	var p product
	must(0, row.Scan(&p.ID, &p.Name, &p.PriceCents, &p.Version))
	return p
}

func dbGet() product {
	stats.dbReads++
	return scan(pg.QueryRow(ctx, "SELECT id, name, price_cents, version FROM ca_products WHERE id = 1"))
}

func dbUpdate(price int) product {
	return scan(pg.QueryRow(ctx,
		"UPDATE ca_products SET price_cents = $1, version = version + 1 WHERE id = 1 "+
			"RETURNING id, name, price_cents, version", price))
}

// ---- cache -----------------------------------------------------------------

func cacheSet(p product, ttl int) bool {
	stats.cacheSets++
	must(rd.Set(ctx, key, encode(p), time.Duration(ttl)*time.Millisecond).Result())
	return true
}

// O que está no cache agora, sem contar como leitura da aplicação.
// go-redis devolve o erro redis.Nil quando a chave não existe.
func cachePeek() (product, bool) {
	raw, err := rd.Get(ctx, key).Result()
	if errors.Is(err, redis.Nil) {
		return product{}, false
	}
	must(0, err)
	var p product
	must(0, json.Unmarshal([]byte(raw), &p))
	return p, true
}

// Só grava se a versão que chega não for menor que a que já está na chave.
// GET, comparação e SET rodam como um comando só dentro do Redis.
var setIfNewer = redis.NewScript(`
local current = redis.call('GET', KEYS[1])
if current and cjson.decode(current).version > tonumber(ARGV[1]) then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2], 'PX', ARGV[3])
return 1
`)

func cacheSetVersioned(p product, ttl int) bool {
	stats.cacheSets++
	return must(setIfNewer.Run(ctx, rd, []string{key}, p.Version, encode(p), ttl).Int()) == 1
}

// ---- o padrão --------------------------------------------------------------

// Leitura cache-aside: cache primeiro; no miss, banco e depois cache.
func getProduct(ttl int, populate func(product, int) bool) product {
	if p, found := cachePeek(); found && !p.Tombstone { // lápide (seção 7) conta como miss
		stats.hits++
		return p
	}
	stats.misses++
	p := dbGet()
	populate(p, ttl)
	return p
}

func invalidate(product) { must(rd.Del(ctx, key).Result()) }

func invalidateWithTombstone(p product) {
	tombstone := product{Version: p.Version, Tombstone: true}
	must(setIfNewer.Run(ctx, rd, []string{key}, p.Version, encode(tombstone), tombstoneTTLMs).Int())
}

// Escrita cache-aside: grava no banco e apaga a chave.
func updatePrice(price int) product {
	p := dbUpdate(price)
	invalidate(p)
	return p
}

// A janela, passo a passo: A lê o valor velho, B grava e invalida, A popula o cache.
func race(newPrice, ttl int, invalidate func(product), populate func(product, int) bool) (product, bool) {
	must(rd.Del(ctx, key).Result())
	if _, found := cachePeek(); found { // [leitor A]   GET: miss
		panic("a chave deveria estar vazia")
	}
	old := dbGet()                 // [leitor A]   SELECT: valor velho, ainda fora do cache
	invalidate(dbUpdate(newPrice)) // [escritor B] UPDATE + invalidação
	stored := populate(old, ttl)   // [leitor A]   grava no cache o que tinha lido
	return old, stored
}

func pttl() int64 {
	// go-redis devolve time.Duration; -1 (sem TTL) e -2 (sem chave) vêm como -1ns e -2ns.
	d := must(rd.PTTL(ctx, key).Result())
	if d < 0 {
		return int64(d)
	}
	return d.Milliseconds()
}

func peekPrice() int {
	p, _ := cachePeek()
	return p.PriceCents
}

func main() {
	pgURL := fmt.Sprintf("postgres://lab:lab@%s:%s/lab", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))
	pg = must(pgx.Connect(ctx, pgURL))
	defer pg.Close(ctx)
	rd = redis.NewClient(&redis.Options{Addr: env("REDIS_HOST", "localhost") + ":" + env("REDIS_PORT", "56379")})
	defer rd.Close()

	// ---- preparação --------------------------------------------------------
	must(pg.Exec(ctx, "DROP TABLE IF EXISTS ca_products"))
	must(pg.Exec(ctx, "CREATE TABLE ca_products (id int PRIMARY KEY, name text NOT NULL, "+
		"price_cents int NOT NULL, version int NOT NULL DEFAULT 1)"))
	must(pg.Exec(ctx, "INSERT INTO ca_products (id, name, price_cents) VALUES (1, 'teclado', 10000)"))
	must(rd.Del(ctx, key).Result())

	fmt.Println("Cache-aside · Redis + PostgreSQL")

	fmt.Println("\n== 1. Leitura: miss na primeira vez, hit nas seguintes ==")
	first := getProduct(ttlMs, cacheSet)
	fmt.Printf("    leitura 1: miss, foi ao banco e gravou no cache (preço %d)\n", first.PriceCents)
	for i := 0; i < 9; i++ {
		getProduct(ttlMs, cacheSet)
	}
	fmt.Println("    leituras 2 a 10: vieram do cache")
	check(stats == counters{hits: 9, misses: 1, dbReads: 1, cacheSets: 1},
		"10 leituras = 1 miss, 9 hits e 1 consulta ao banco")

	fmt.Println("\n== 2. TTL: toda chave nasce com prazo ==")
	check(pttl() > 0 && pttl() <= ttlMs, fmt.Sprintf("a chave tem TTL: PTTL entre 1 e %d ms", ttlMs))
	must(rd.Del(ctx, key).Result())
	getProduct(bugTTLMs, cacheSet)
	dbUpdate(12000)
	fmt.Printf("    chave regravada com TTL de %d ms; outro sistema muda o preço no banco e não invalida\n", bugTTLMs)
	check(getProduct(bugTTLMs, cacheSet).PriceCents == 10000, "o cache serve 10000 com o banco em 12000")
	sleepMs(bugTTLMs + 100)
	check(getProduct(bugTTLMs, cacheSet).PriceCents == 12000,
		fmt.Sprintf("passado o TTL a leitura dá miss e traz 12000: o dado velho durou no máximo %d ms", bugTTLMs))
	must(rd.Set(ctx, key, encode(dbGet()), 0).Result()) // o erro: SET sem expiração
	dbUpdate(12500)
	sleepMs(bugTTLMs + 100)
	check(pttl() == -1 && getProduct(ttlMs, cacheSet).PriceCents == 12000,
		"a mesma chave sem TTL (PTTL = -1) continua servindo 12000 com o banco em 12500")

	fmt.Println("\n== 3. Escrita: grava no banco e apaga a chave ==")
	updatePrice(13000)
	check(must(rd.Exists(ctx, key).Result()) == 0, "depois de update_price(13000) a chave não existe no cache")
	stats = counters{}
	check(getProduct(ttlMs, cacheSet).PriceCents == 13000 && stats.misses == 1,
		"a leitura seguinte dá miss, lê 13000 do banco e repopula")
	check(getProduct(ttlMs, cacheSet).PriceCents == 13000 && stats.hits == 1, "a leitura depois dela é hit com 13000")

	fmt.Println("\n== 4. Por que apagar a chave em vez de atualizar o valor ==")
	fmt.Println("    atualizando o cache na escrita, com dois escritores em ordem trocada:")
	fmt.Println("    [A] UPDATE 14000   [B] UPDATE 15000   [B] SET 15000   [A] SET 14000")
	fromA := dbUpdate(14000)
	fromB := dbUpdate(15000)
	cacheSet(fromB, ttlMs)
	cacheSet(fromA, ttlMs)
	check(dbGet().PriceCents == 15000 && peekPrice() == 14000,
		"banco em 15000, cache em 14000: ficou no cache a escrita mais antiga")
	fmt.Println("    apagando a chave, na mesma ordem:")
	fmt.Println("    [A] UPDATE 14000   [B] UPDATE 15000   [B] DEL   [A] DEL")
	dbUpdate(14000)
	dbUpdate(15000)
	must(rd.Del(ctx, key).Result())
	must(rd.Del(ctx, key).Result())
	check(must(rd.Exists(ctx, key).Result()) == 0 && getProduct(ttlMs, cacheSet).PriceCents == 15000,
		"a chave não existe; o próximo leitor lê 15000 do banco")
	stats = counters{}
	for _, price := range []int{15100, 15200, 15300, 15400, 15500} {
		cacheSet(dbUpdate(price), ttlMs)
	}
	setsUpdating := stats.cacheSets
	stats = counters{}
	for _, price := range []int{15600, 15700, 15800, 15900, 16000} {
		updatePrice(price)
	}
	check(setsUpdating == 5 && stats.cacheSets == 0,
		"5 escritas sem leitura entre elas: atualizando, 5 valores gravados no cache e nunca lidos; apagando, 0")

	fmt.Println("\n== 5. A janela de inconsistência, em ordem controlada ==")
	fmt.Println("    [leitor A]   GET: miss")
	fmt.Println("    [leitor A]   SELECT: preço 16000 (ainda não gravou no cache)")
	fmt.Println("    [escritor B] UPDATE preço = 17000 e DEL da chave")
	fmt.Println("    [leitor A]   SET com o 16000 que tinha lido")
	race(17000, ttlMs, invalidate, cacheSet)
	check(dbGet().PriceCents == 17000 && peekPrice() == 16000,
		"banco em 17000, cache em 16000: a invalidação de B já passou")
	stats = counters{}
	allStale := true
	for i := 0; i < 5; i++ {
		allStale = allStale && getProduct(ttlMs, cacheSet).PriceCents == 16000
	}
	check(allStale && stats.hits == 5 && stats.dbReads == 0,
		"as 5 leituras seguintes são hit com 16000; nenhuma vai ao banco")
	check(pttl() > ttlMs-1000, fmt.Sprintf("e continua assim até o TTL: faltam mais de %d s", (ttlMs-1000)/1000))

	fmt.Println("\n== 6. Mitigação: TTL curto ==")
	fmt.Printf("    a mesma corrida, com TTL de %d ms\n", shortTTLMs)
	race(18000, shortTTLMs, invalidate, cacheSet)
	started := time.Now()
	check(getProduct(shortTTLMs, cacheSet).PriceCents == 17000, "logo depois da corrida o cache serve 17000")
	for getProduct(shortTTLMs, cacheSet).PriceCents != 18000 {
		sleepMs(10)
	}
	staleMs := int(time.Since(started).Milliseconds())
	fmt.Printf("    ~ o preço velho foi servido por %d ms\n", staleMs)
	check(staleMs >= shortTTLMs-50 && staleMs <= shortTTLMs+700,
		"o preço velho some sozinho: a janela tem o tamanho do TTL, não é fechada")

	fmt.Println("\n== 7. Mitigação: versionar o valor ==")
	fmt.Println("    o valor leva a versão da linha; um script só grava se a versão não for menor que a da chave")
	_, stored := race(19000, ttlMs, invalidate, cacheSetVersioned)
	check(stored && peekPrice() == 18000,
		"invalidando com DEL não sobra versão para comparar: o 18000 do leitor atrasado entra")
	old, stored := race(20000, ttlMs, invalidateWithTombstone, cacheSetVersioned)
	left, _ := cachePeek()
	check(!stored && left.Tombstone && left.Version == old.Version+1,
		fmt.Sprintf("invalidando com lápide (versão %d), o script recusa o 19000 de versão %d", left.Version, old.Version))
	stats = counters{}
	fresh := getProduct(ttlMs, cacheSetVersioned)
	check(fresh.PriceCents == 20000 && stats.misses == 1 && peekPrice() == 20000,
		"a lápide conta como miss: o próximo leitor lê 20000 do banco e grava por cima dela")
	fmt.Printf("    limite: um leitor mais lento que o TTL da lápide (%d ms) não acha versão para comparar\n", tombstoneTTLMs)
	must(rd.Del(ctx, key).Result())
	old = dbGet()                            // [leitor A]   miss e SELECT: 20000
	invalidateWithTombstone(dbUpdate(20500)) // [escritor B] UPDATE + lápide
	sleepMs(tombstoneTTLMs + 100)
	stored = cacheSetVersioned(old, ttlMs) // [leitor A]   grava depois de a lápide expirar
	check(stored && peekPrice() == 20000 && dbGet().PriceCents == 20500,
		"a lápide expirou e o 20000 atrasado entrou no cache com o banco em 20500")

	fmt.Println("\n== 8. Mitigação: double-delete ==")
	fmt.Println("    [leitor A]   GET: miss; SELECT: preço 20500")
	fmt.Println("    [escritor B] UPDATE preço = 21000 e DEL (primeira remoção)")
	fmt.Println("    [leitor A]   SET com o 20500 que tinha lido")
	race(21000, ttlMs, invalidate, cacheSet)
	check(peekPrice() == 20500, "entre as duas remoções o cache serve 20500")
	sleepMs(delayMs)
	fmt.Printf("    [escritor B] DEL de novo, %d ms depois\n", delayMs)
	check(must(rd.Del(ctx, key).Result()) == 1 && getProduct(ttlMs, cacheSet).PriceCents == 21000,
		"a segunda remoção apagou o valor velho; o próximo leitor lê 21000")
	fmt.Println("    limite: um leitor mais lento que o atraso grava depois da segunda remoção")
	must(rd.Del(ctx, key).Result())
	old = dbGet()               // [leitor A]   miss e SELECT: 21000
	invalidate(dbUpdate(22000)) // [escritor B] UPDATE + DEL
	sleepMs(delayMs)
	removed := must(rd.Del(ctx, key).Result()) // [escritor B] segunda remoção: não havia nada
	cacheSet(old, ttlMs)                       // [leitor A]   SET atrasado
	check(removed == 0 && peekPrice() == 21000 && dbGet().PriceCents == 22000,
		"a segunda remoção não achou nada, e o 21000 voltou ao cache com o banco em 22000")
	check(pttl() > ttlMs-1000, "esse valor velho só sai no TTL")

	must(rd.Del(ctx, key).Result())
	fmt.Printf("\nOK: %d conferências\n", checks)
}
