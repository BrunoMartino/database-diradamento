// Localidade espacial · Go
//
// Num miss, a aplicação já pagou a viagem ao banco. Este exemplo compara três
// formas de aproveitá-la, com o PostgreSQL como fonte e o Redis como cache:
//
//	só o pedido            traz a linha pedida e mais nada
//	pedido ± 2 vizinhos    pediu o 100, traz 98 a 102
//	pedido + 4 seguintes   pediu o 100, traz 100 a 104
//
// e dois padrões de acesso, com 100 leituras cada:
//
//	sequencial   ids 1000 a 1099 em ordem: a aposta nos vizinhos paga
//	aleatório    100 ids sorteados entre 1 e 10000: a aposta falha
//
// O resultado sai em contadores, não em tempo: idas ao banco, linhas trazidas,
// hits, chaves que ficaram no cache e quantas delas ninguém leu.
//
// Rodar: tools/run src/cached_data/spatial_locality/go/main.go
package main

import (
	"context"
	"fmt"
	"os"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/redis/go-redis/v9"
)

const (
	table  = "spatial_locality_items"
	prefix = "spatial_locality:"
	ttl    = 60 * time.Second
	rows   = 10_000
	reads  = 100
)

var (
	failed = false
	ctx    = context.Background()
	db     *pgx.Conn
	cache  *redis.Client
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

func key(id int) string { return fmt.Sprintf("%s%d", prefix, id) }

func cachedKeys() []string {
	keys := []string{}
	iter := cache.Scan(ctx, 0, prefix+"*", 1000).Iterator()
	for iter.Next(ctx) {
		keys = append(keys, iter.Val())
	}
	if err := iter.Err(); err != nil {
		panic(err)
	}
	return keys
}

func clear() {
	for _, name := range cachedKeys() {
		must(cache.Unlink(ctx, name).Result())
	}
}

// randomIDs usa um gerador congruente linear (MINSTD) com semente fixa: a
// mesma sequência nas quatro linguagens.
func randomIDs() []int {
	ids, state := []int{}, 42
	for i := 0; i < reads; i++ {
		state = state * 48271 % 2147483647
		ids = append(ids, state%rows+1)
	}
	return ids
}

type stats struct{ trips, rows, hits, cached, unread int }

// run lê os ids pelo cache; em cada miss traz do banco o intervalo
// [id - before, id + after].
func run(ids []int, before, after int) stats {
	clear()
	s := stats{}
	distinct := map[int]bool{}
	for _, item := range ids {
		distinct[item] = true
		_, err := cache.Get(ctx, key(item)).Result()
		if err == nil {
			s.hits++
			continue
		}
		if err != redis.Nil { // redis.Nil é o miss; qualquer outro erro é falha de verdade
			panic(err)
		}
		found := must(db.Query(ctx, "SELECT id, payload FROM "+table+" WHERE id BETWEEN $1 AND $2", item-before, item+after))
		s.trips++
		pipe := cache.Pipeline() // todas as linhas numa viagem só ao cache
		for found.Next() {
			var id int
			var payload string
			if err := found.Scan(&id, &payload); err != nil {
				panic(err)
			}
			pipe.Set(ctx, key(id), payload, ttl)
			s.rows++
		}
		if err := found.Err(); err != nil {
			panic(err)
		}
		must(pipe.Exec(ctx))
	}
	s.cached = len(cachedKeys())
	s.unread = s.cached - len(distinct) // no cache, mas ninguém pediu
	return s
}

func line(label string, s stats) {
	fmt.Printf("   %s  idas ao banco %3d · linhas trazidas %3d · hits %3d · chaves no cache %3d · nunca lidas %3d\n",
		label, s.trips, s.rows, s.hits, s.cached, s.unread)
}

func scenario(ids []int) (exact, around, ahead stats) {
	exact, around, ahead = run(ids, 0, 0), run(ids, 2, 2), run(ids, 0, 4)
	line("só o pedido          ", exact)
	line("pedido ± 2 vizinhos  ", around)
	line("pedido + 4 seguintes ", ahead)
	return
}

func demo() {
	defer func() { // roda também quando algo abaixo entra em pânico
		clear()
		must(db.Exec(ctx, "DROP TABLE IF EXISTS "+table))
	}()
	fmt.Println("Localidade espacial: o que trazer junto num miss")
	fmt.Println()
	fmt.Printf("Fonte: %s, %d linhas no PostgreSQL. Cache: Redis. %d leituras por cenário.\n\n", table, rows, reads)

	fmt.Println("1. Acesso sequencial: ids 1000 a 1099, em ordem")
	sequential := []int{}
	for id := 1000; id < 1000+reads; id++ {
		sequential = append(sequential, id)
	}
	exact, around, ahead := scenario(sequential)
	check(exact.trips == 100 && exact.hits == 0, "só o pedido: toda leitura é miss, 100 idas ao banco")
	check(around.trips == 34 && around.hits == 66, "± 2 vizinhos: 34 idas, 1 a cada 3 leituras; as outras 66 viraram hit")
	check(around.rows == 170 && around.cached == 104, "mas dos 5 trazidos por ida só 3 eram novos: 170 linhas para 104 chaves")
	check(ahead.trips == 20 && ahead.rows == 100 && ahead.unread == 0, "+ 4 seguintes: 20 idas, 100 linhas, nenhuma sobra; a janela olha para onde a leitura vai")

	fmt.Println("\n2. Acesso aleatório: 100 ids sorteados entre 1 e 10000 (semente fixa)")
	exact, around, ahead = scenario(randomIDs())
	check(exact.trips == 100 && exact.cached == 100, "só o pedido: 100 idas, 100 chaves, todas lidas")
	check(around.trips == 96 && around.hits == 4, "± 2 vizinhos: 96 idas; em 100 leituras, só 4 acharam um vizinho já trazido")
	check(around.rows == 480 && around.unread == 376, "para poupar 4 idas vieram 480 linhas: 376 das 476 chaves no cache nunca foram lidas")
	check(ahead.trips == 98 && ahead.unread == 379, "+ 4 seguintes: 98 idas e 379 chaves nunca lidas; sem padrão, nenhuma janela acerta")
}

func main() {
	db = must(pgx.Connect(ctx, fmt.Sprintf("postgres://lab:lab@%s:%s/lab", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))))
	defer db.Close(ctx)
	cache = redis.NewClient(&redis.Options{Addr: env("REDIS_HOST", "localhost") + ":" + env("REDIS_PORT", "56379")})
	defer cache.Close()

	must(db.Exec(ctx, "DROP TABLE IF EXISTS "+table))
	must(db.Exec(ctx, "CREATE TABLE "+table+" (id int PRIMARY KEY, payload text NOT NULL)"))
	must(db.Exec(ctx, fmt.Sprintf("INSERT INTO %s SELECT i, 'item ' || i FROM generate_series(1, %d) AS i", table, rows)))
	demo()

	fmt.Println("\n3. Limpeza")
	check(len(cachedKeys()) == 0, "nenhuma chave "+prefix+"* ficou no Redis")
	if failed {
		os.Exit(1)
	}
}
