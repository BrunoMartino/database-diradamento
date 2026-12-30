// Cache distribuído · Go
//
// Três instâncias da aplicação (A, B e C, a que acabou de subir) leem e alteram
// preços de produtos. A fonte da verdade é o PostgreSQL. O mesmo roteiro roda
// com três caches:
//
//  1. local       um mapa na memória de cada instância
//  2. Redis       um servidor, compartilhado por todas
//  3. Memcached   idem
//
// Prova que, com cache local, a instância B continua servindo o preço velho
// depois que A o alterou, e que a instância nova começa com miss em tudo; com
// o cache distribuído, o que uma popula as outras aproveitam e a invalidação
// feita por uma vale para todas. No fim mede o preço disso: a leitura do cache
// deixou de ser um acesso à memória do processo e virou uma viagem de rede.
//
// Linhas com "~" trazem números que mudam a cada execução.
//
// Rodar: tools/run src/cached_data/distributed_cache/go/main.go
package main

import (
	"context"
	"fmt"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/bradfitz/gomemcache/memcache"
	"github.com/jackc/pgx/v5"
	"github.com/redis/go-redis/v9"
)

const (
	table  = "distributed_cache_products"
	prefix = "distributed_cache:"
	ttl    = 60 // segundos; toda chave do cache compartilhado expira sozinha
	reads  = 2000
	probes = 500
)

var (
	failed = false
	ctx    = context.Background()
	db     *pgx.Conn
)

func check(ok bool, message string) {
	mark := "✔"
	if !ok {
		mark, failed = "✘", true
	}
	fmt.Printf("    %s %s\n", mark, message)
}

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

func env(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

// Cache é o que a instância precisa de um cache; o segundo valor de Get diz
// se a chave estava lá.
type Cache interface {
	Get(key string) (string, bool)
	Set(key, value string)
	Delete(key string)
}

// LocalCache vive na memória do processo: cada instância tem o seu.
type LocalCache struct{ data map[string]string }

func NewLocalCache() Cache { return &LocalCache{data: map[string]string{}} }

func (c *LocalCache) Get(key string) (string, bool) { value, ok := c.data[key]; return value, ok }
func (c *LocalCache) Set(key, value string)         { c.data[key] = value }
func (c *LocalCache) Delete(key string)             { delete(c.data, key) }

// RedisCache: cada instância abre a sua conexão, mas o servidor é o mesmo.
type RedisCache struct{ client *redis.Client }

func NewRedisCache() Cache {
	return &RedisCache{redis.NewClient(&redis.Options{Addr: env("REDIS_HOST", "localhost") + ":" + env("REDIS_PORT", "56379")})}
}

func (c *RedisCache) Get(key string) (string, bool) {
	value, err := c.client.Get(ctx, prefix+key).Result()
	if err == redis.Nil { // no go-redis o miss chega como o erro redis.Nil
		return "", false
	}
	if err != nil {
		panic(err)
	}
	return value, true
}

func (c *RedisCache) Set(key, value string) {
	must(c.client.Set(ctx, prefix+key, value, ttl*time.Second).Result())
}

func (c *RedisCache) Delete(key string) { must(c.client.Del(ctx, prefix+key).Result()) }

type MemcachedCache struct{ client *memcache.Client }

func NewMemcachedCache() Cache {
	return &MemcachedCache{memcache.New(env("MEMCACHED_HOST", "localhost") + ":" + env("MEMCACHED_PORT", "51211"))}
}

func (c *MemcachedCache) Get(key string) (string, bool) {
	item, err := c.client.Get(prefix + key)
	if err == memcache.ErrCacheMiss { // no gomemcache o miss chega como o erro ErrCacheMiss
		return "", false
	}
	if err != nil {
		panic(err)
	}
	return string(item.Value), true
}

func (c *MemcachedCache) Set(key, value string) {
	if err := c.client.Set(&memcache.Item{Key: prefix + key, Value: []byte(value), Expiration: ttl}); err != nil {
		panic(err)
	}
}

func (c *MemcachedCache) Delete(key string) {
	// apagar uma chave que não existe também devolve ErrCacheMiss
	if err := c.client.Delete(prefix + key); err != nil && err != memcache.ErrCacheMiss {
		panic(err)
	}
}

// Instance é uma instância da aplicação: lê pelo cache e, no miss, vai ao banco.
type Instance struct {
	name         string
	cache        Cache
	hits, misses int
}

func (i *Instance) Price(product int) int {
	key := fmt.Sprintf("price:%d", product)
	if cached, ok := i.cache.Get(key); ok {
		i.hits++
		return must(strconv.Atoi(cached))
	}
	i.misses++ // miss: uma ida ao banco, e o resultado fica guardado
	var price int
	if err := db.QueryRow(ctx, "SELECT price_cents FROM "+table+" WHERE id = $1", product).Scan(&price); err != nil {
		panic(err)
	}
	i.cache.Set(key, strconv.Itoa(price))
	return price
}

func (i *Instance) ChangePrice(product, price int) {
	must(db.Exec(ctx, "UPDATE "+table+" SET price_cents = $1 WHERE id = $2", price, product))
	i.cache.Delete(fmt.Sprintf("price:%d", product)) // invalida no cache que esta instância enxerga
}

func (i *Instance) Read(text string, products ...int) []int {
	hits, misses := i.hits, i.misses
	prices, shown := []int{}, []string{}
	for _, product := range products {
		price := i.Price(product)
		prices, shown = append(prices, price), append(shown, strconv.Itoa(price))
	}
	fmt.Printf("   %s %s  (hits %d, misses %d)\n", text, strings.Join(shown, ", "), i.hits-hits, i.misses-misses)
	return prices
}

func scenario(makeCache func() Cache) (stale []int, a, b, c *Instance) {
	must(db.Exec(ctx, "UPDATE "+table+" SET price_cents = 10000 WHERE id = 1"))
	cleaner := makeCache()
	for product := 1; product <= 3; product++ {
		cleaner.Delete(fmt.Sprintf("price:%d", product))
	}
	a, b = &Instance{name: "A", cache: makeCache()}, &Instance{name: "B", cache: makeCache()}
	a.Read("A lê os produtos 1, 2 e 3      →", 1, 2, 3)
	b.Read("B lê o produto 1               →", 1)
	a.ChangePrice(1, 12000)
	fmt.Println("   A muda o preço do produto 1 para 12000: UPDATE no banco e DELETE da chave no cache")
	stale = b.Read("B lê o produto 1               →", 1)
	a.Read("A lê o produto 1               →", 1)
	c = &Instance{name: "C", cache: makeCache()}
	c.Read("C, recém-iniciada, lê 1, 2 e 3 →", 1, 2, 3)
	fmt.Printf("   idas ao banco: A %d, B %d, C %d; %d no total, para 9 leituras\n", a.misses, b.misses, c.misses, a.misses+b.misses+c.misses)
	return
}

// staleReads repete `probes` vezes: A guarda e apaga uma chave; B, por outra
// conexão, lê logo em seguida.
func staleReads(a, b Cache) int {
	stale := 0
	for i := 0; i < probes; i++ {
		a.Set("probe", "old")
		a.Delete("probe")
		if _, found := b.Get("probe"); found {
			stale++
		}
	}
	return stale
}

func shared(name string, makeCache func() Cache) {
	stale, a, b, c := scenario(makeCache)
	probe := staleReads(a.cache, b.cache)
	fmt.Printf("   A guarda e apaga uma chave, B lê em seguida, %d vezes: B achou a chave apagada %d vezes\n", probes, probe)
	check(stale[0] == 12000 && b.misses == 1, "B leu 12000: a invalidação feita por A valeu para B, que foi ao banco buscar o preço novo")
	check(b.hits == 1 && a.hits == 1, "o que uma instância popula a outra aproveita: B achou no "+name+" o que A guardou, e A o que B guardou")
	check(c.hits == 3 && c.misses == 0, "a instância nova já começa com hit: 3 leituras, nenhuma ida ao banco")
	check(a.misses+b.misses+c.misses == 4, "4 idas ao banco, contra 8 com cache local")
	check(probe == 0, "quando o DELETE de uma instância retorna, nenhuma outra lê mais o valor apagado")
}

// perReadUs devolve a mediana de 3 rodadas de `reads` chamadas de read(), em
// microssegundos por leitura.
func perReadUs(read func()) float64 {
	rounds := []float64{}
	for round := 0; round < 3; round++ {
		started := time.Now()
		for i := 0; i < reads; i++ {
			read()
		}
		rounds = append(rounds, time.Since(started).Seconds()/reads*1e6)
	}
	sort.Float64s(rounds)
	return rounds[1]
}

func demo() {
	defer func() { // roda também quando algo abaixo entra em pânico
		for _, cache := range []Cache{NewRedisCache(), NewMemcachedCache()} {
			for product := 1; product <= 3; product++ {
				cache.Delete(fmt.Sprintf("price:%d", product))
			}
		}
		must(db.Exec(ctx, "DROP TABLE IF EXISTS "+table))
	}()
	fmt.Println("Cache distribuído: local em cada instância ou compartilhado pela rede")

	fmt.Println("\n1. Cache local: cada instância com o seu, na memória do processo")
	stale, a, b, c := scenario(NewLocalCache)
	check(stale[0] == 10000 && b.hits == 1, "B serviu 10000 com o banco já em 12000: a invalidação de A não chegou ao cache de B")
	check(c.misses == 3, "a instância nova começou fria: 3 leituras, 3 misses")
	check(a.misses+b.misses+c.misses == 8, "8 idas ao banco: cada instância paga o próprio miss para o mesmo dado")

	fmt.Println("\n2. Cache distribuído no Redis: uma cópia, vista por todas as instâncias")
	shared("Redis", NewRedisCache)

	fmt.Println("\n3. Cache distribuído no Memcached")
	shared("Memcached", NewMemcachedCache)

	fmt.Printf("\n4. O custo: ler do cache virou uma viagem de rede (%d leituras da mesma chave, mediana de 3 rodadas)\n", reads)
	perCache := []float64{}
	for _, cache := range []Cache{NewLocalCache(), NewRedisCache(), NewMemcachedCache()} {
		cache.Set("price:1", "12000")
		perCache = append(perCache, perReadUs(func() { cache.Get("price:1") }))
	}
	local, inRedis, inMemcached := perCache[0], perCache[1], perCache[2]
	inDB := perReadUs(func() {
		var price int
		if err := db.QueryRow(ctx, "SELECT price_cents FROM "+table+" WHERE id = $1", 1).Scan(&price); err != nil {
			panic(err)
		}
	})
	fmt.Printf("   ~ por leitura: local %.3f µs, Redis %.1f µs, Memcached %.1f µs\n", local, inRedis, inMemcached)
	fmt.Printf("   ~ em relação ao local: Redis %.0fx, Memcached %.0fx\n", inRedis/local, inMemcached/local)
	fmt.Printf("   ~ a mesma leitura direto no PostgreSQL, por chave primária: %.1f µs, %.1fx o Redis\n", inDB, inDB/inRedis)
	check(inRedis > local && inMemcached > local, "a leitura remota custa mais que a leitura na memória do processo")
}

func main() {
	db = must(pgx.Connect(ctx, fmt.Sprintf("postgres://lab:lab@%s:%s/lab", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))))
	defer db.Close(ctx)
	must(db.Exec(ctx, "DROP TABLE IF EXISTS "+table))
	must(db.Exec(ctx, "CREATE TABLE "+table+" (id int PRIMARY KEY, name text NOT NULL, price_cents int NOT NULL)"))
	must(db.Exec(ctx, "INSERT INTO "+table+" VALUES (1, 'keyboard', 10000), (2, 'mouse', 5000), (3, 'monitor', 80000)"))
	demo()
	if failed {
		os.Exit(1)
	}
}
