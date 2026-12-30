// Write-back · Go (go-redis + gomemcache + pgx)
//
// A escrita é confirmada assim que entra no Redis. A chave fica marcada como
// dirty e vai para o PostgreSQL depois, em lote (flush). O programa conta os
// UPDATEs que chegam ao banco (100 escritas na mesma chave viram 1), mostra o
// que o flush precisa cuidar (escrita no meio do flush, falha do lote) e a
// perda: a escrita confirmada some se o cache morrer antes do flush.
//
// A morte do cache é simulada apagando as chaves write_back:*, para não derrubar
// o Redis dos outros exemplos. A morte de verdade está em ../_real_crash.sh.
//
// Rodar: tools/run src/cached_data/write_back/go/main.go
package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sort"
	"strconv"
	"time"

	"github.com/bradfitz/gomemcache/memcache"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/redis/go-redis/v9"
)

const (
	ttl      = 30 * time.Second      // TTL das chaves limpas (cópia do que já está no banco)
	dirty    = "write_back:dirty"    // ids alterados no cache e ainda não gravados no banco
	flushing = "write_back:flushing" // lote que o flush pegou e ainda não confirmou
	mcDirty  = "write_back_dirty"
)

type row struct{ views, updates int }

type entry struct{ id, views int }

var (
	ctx    = context.Background()
	pg     *pgx.Conn
	rd     *redis.Client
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

func key(id int) string { return "write_back:article:" + strconv.Itoa(id) }

// ---- banco: views é o dado; updates conta quantos UPDATEs a linha recebeu ----

func dbRow(id int) row {
	var r row
	must(0, pg.QueryRow(ctx, "SELECT views, updates FROM wb_articles WHERE id = $1", id).Scan(&r.views, &r.updates))
	return r
}

const updateSQL = "UPDATE wb_articles SET views = $1, updates = updates + 1 WHERE id = $2"

func dbUpdate(id, views int) { must(pg.Exec(ctx, updateSQL, views, id)) }

// ---- write-back ------------------------------------------------------------

// Confirma só com o cache: grava o valor (sem TTL) e marca a chave como dirty.
func write(id, views int) {
	must(rd.TxPipelined(ctx, func(pipe redis.Pipeliner) error {
		pipe.Set(ctx, key(id), views, 0)
		pipe.SAdd(ctx, dirty, id)
		return nil
	}))
}

// O valor no cache, ou falso quando a chave não existe (go-redis devolve redis.Nil).
func cached(id int) (int, bool) {
	raw, err := rd.Get(ctx, key(id)).Result()
	if errors.Is(err, redis.Nil) {
		return 0, false
	}
	must(0, err)
	return must(strconv.Atoi(raw)), true
}

func read(id int) int {
	if views, found := cached(id); found {
		return views
	}
	views := dbRow(id).views
	must(rd.Set(ctx, key(id), views, ttl).Result())
	return views
}

// Flush, passo 1: troca atômica dirty → flushing e leitura dos valores do lote.
func takeDirty() []entry {
	must(rd.TxPipelined(ctx, func(pipe redis.Pipeliner) error {
		pipe.SUnionStore(ctx, flushing, flushing, dirty) // junta o que sobrou de um flush que falhou
		pipe.Del(ctx, dirty)
		return nil
	}))
	var batch []entry
	for _, member := range must(rd.SMembers(ctx, flushing).Result()) {
		id := must(strconv.Atoi(member))
		if views, found := cached(id); found {
			batch = append(batch, entry{id, views})
		}
	}
	sort.Slice(batch, func(i, j int) bool { return batch[i].id < batch[j].id })
	return batch
}

// Flush, passo 2: uma transação, um UPDATE por chave dirty.
func writeBatch(batch []entry) error {
	return pgx.BeginFunc(ctx, pg, func(tx pgx.Tx) error {
		for _, e := range batch {
			if _, err := tx.Exec(ctx, updateSQL, e.views, e.id); err != nil {
				return err
			}
		}
		return nil
	})
}

// A chave limpa volta a ter TTL, a não ser que tenha sido escrita de novo.
var expireIfClean = redis.NewScript(`
if redis.call('SISMEMBER', KEYS[2], ARGV[1]) == 0 then
  return redis.call('PEXPIRE', KEYS[1], ARGV[2])
end
return 0
`)

// Flush, passo 3: só depois do COMMIT o lote é esquecido.
func finish(batch []entry) {
	for _, e := range batch {
		must(expireIfClean.Run(ctx, rd, []string{key(e.id), dirty}, e.id, ttl.Milliseconds()).Result())
	}
	must(rd.Del(ctx, flushing).Result())
}

func flush() (int, error) {
	batch := takeDirty()
	if err := writeBatch(batch); err != nil {
		return 0, err
	}
	finish(batch)
	return len(batch), nil
}

func flushed() int { return must(flush()) }

// PTTL em milissegundos; -1 quando a chave não tem TTL (go-redis devolve -1ns).
func pttl(id int) int64 {
	d := must(rd.PTTL(ctx, key(id)).Result())
	if d < 0 {
		return int64(d)
	}
	return d.Milliseconds()
}

func isDirty(id int) bool { return must(rd.SIsMember(ctx, dirty, id).Result()) }

func cachedViews(id int) int {
	views, _ := cached(id)
	return views
}

func main() {
	pgURL := fmt.Sprintf("postgres://lab:lab@%s:%s/lab", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))
	pg = must(pgx.Connect(ctx, pgURL))
	defer pg.Close(ctx)
	rd = redis.NewClient(&redis.Options{Addr: env("REDIS_HOST", "localhost") + ":" + env("REDIS_PORT", "56379")})
	defer rd.Close()
	mc := memcache.New(env("MEMCACHED_HOST", "localhost") + ":" + env("MEMCACHED_PORT", "51211"))
	allKeys := []string{key(1), key(2), key(3), dirty, flushing}

	// ---- preparação --------------------------------------------------------
	must(pg.Exec(ctx, "DROP TABLE IF EXISTS wb_articles"))
	must(pg.Exec(ctx, "CREATE TABLE wb_articles (id int PRIMARY KEY, title text NOT NULL, "+
		"views int NOT NULL CHECK (views >= 0), updates int NOT NULL DEFAULT 0)"))
	must(pg.Exec(ctx, "INSERT INTO wb_articles (id, title, views) VALUES "+
		"(1, 'caching', 100), (2, 'indexing', 200), (3, 'locking', 300), (4, 'pooling', 0)"))
	must(rd.Del(ctx, allKeys...).Result())

	fmt.Println("Write-back · Redis + PostgreSQL")

	fmt.Println("\n== 1. A escrita é confirmada só com o cache ==")
	write(1, 101)
	check(cachedViews(1) == 101 && dbRow(1) == row{100, 0},
		"write(1, 101) retornou: cache em 101, banco ainda em 100 e nenhum UPDATE")
	check(isDirty(1) && pttl(1) == -1,
		"a chave está no conjunto dirty e não tem TTL: é a única cópia do valor novo")
	check(read(1) == 101 && dbRow(1).views == 100, "quem lê pelo cache vê 101; quem consulta o banco vê 100")

	fmt.Println("\n== 2. Flush: as chaves dirty vão para o banco em lote ==")
	write(2, 201)
	write(3, 301)
	check(flushed() == 3 && dbRow(1) == row{101, 1} && dbRow(2) == row{201, 1} && dbRow(3) == row{301, 1},
		"o flush gravou as 3 chaves dirty numa transação: 1 UPDATE por linha")
	withTTL := true
	for id := 1; id <= 3; id++ {
		withTTL = withTTL && pttl(id) > 0 && pttl(id) <= ttl.Milliseconds()
	}
	check(must(rd.SCard(ctx, dirty).Result()) == 0 && must(rd.Exists(ctx, flushing).Result()) == 0 && withTTL,
		"o conjunto dirty esvaziou e as chaves, agora cópias do banco, ganharam TTL")

	fmt.Println("\n== 3. Escritas repetidas na mesma chave viram um UPDATE só ==")
	started := time.Now()
	for views := 102; views <= 201; views++ {
		write(1, views)
	}
	cacheMs := time.Since(started).Milliseconds()
	started = time.Now()
	count := flushed()
	flushMs := time.Since(started).Milliseconds()
	check(count == 1 && dbRow(1) == row{201, 2}, "write-back: 100 escritas confirmadas, 1 UPDATE no banco (views = 201)")
	started = time.Now()
	for views := 1; views <= 100; views++ {
		dbUpdate(4, views)
	}
	directMs := time.Since(started).Milliseconds()
	check(dbRow(4) == row{100, 100}, "direto no banco: as mesmas 100 escritas são 100 UPDATEs")
	fmt.Printf("    ~ 100 escritas no cache: %d ms, mais %d ms do flush; direto no banco: %d ms\n", cacheMs, flushMs, directMs)

	fmt.Println("\n== 4. Escrita que chega no meio do flush ==")
	fmt.Println("    flush ingênuo: lê o conjunto, grava no banco e só então apaga o conjunto")
	write(1, 300)
	var naive []entry
	for _, member := range must(rd.SMembers(ctx, dirty).Result()) { // [flush]   SMEMBERS + GET: leu 300
		id := must(strconv.Atoi(member))
		naive = append(naive, entry{id, cachedViews(id)})
	}
	write(1, 301)                     // [cliente] nova escrita, confirmada
	must(0, writeBatch(naive))        // [flush]   UPDATE com o 300 que tinha lido
	must(rd.Del(ctx, dirty).Result()) // [flush]   apaga o conjunto, e a marca do 301 vai junto
	check(cachedViews(1) == 301 && dbRow(1).views == 300 && flushed() == 0,
		"cache em 301, banco em 300 e nada marcado: o 301 confirmado não chega mais ao banco")
	fmt.Println("    flush com troca atômica: o lote sai do conjunto antes de ser lido")
	write(1, 400)
	batch := takeDirty()       // [flush]   move dirty → flushing e lê 400
	write(1, 401)              // [cliente] nova escrita: entra num conjunto dirty novo
	must(0, writeBatch(batch)) // [flush]   UPDATE com 400
	finish(batch)
	check(dbRow(1).views == 400 && isDirty(1) && pttl(1) == -1,
		"banco em 400 e a chave continua dirty, sem TTL, por causa do 401")
	check(flushed() == 1 && dbRow(1).views == 401, "o flush seguinte leva o 401 ao banco")

	fmt.Println("\n== 5. Falha de flush: o banco só opina depois da confirmação ==")
	write(2, -5)
	write(3, 77)
	fmt.Println("    write(2, -5) e write(3, 77) confirmadas; a tabela tem CHECK (views >= 0)")
	_, err := flush()
	var pgErr *pgconn.PgError
	flushFailed := errors.As(err, &pgErr) && pgErr.Code == "23514" // check_violation
	check(flushFailed && dbRow(2).views == 201 && dbRow(3).views == 301,
		"o flush falha no CHECK e desfaz o lote: nem o 77, que era válido, chegou ao banco")
	left := must(rd.SMembers(ctx, flushing).Result())
	sort.Strings(left)
	check(len(left) == 2 && left[0] == "2" && left[1] == "3", "as duas chaves continuam no lote para a próxima tentativa")
	write(2, 5)
	check(flushed() == 2 && dbRow(2).views == 5 && dbRow(3).views == 77,
		"corrigido o valor, o flush seguinte grava as duas")

	fmt.Println("\n== 6. A perda: o cache morre antes do flush ==")
	write(1, 500)
	check(read(1) == 500 && dbRow(1).views == 401, "write(1, 500) confirmada: cache em 500, banco em 401")
	must(rd.Del(ctx, allKeys...).Result())
	fmt.Println("    (simulação: as chaves write_back:* foram apagadas, como num Redis que reiniciou vazio)")
	check(flushed() == 0 && dbRow(1).views == 401 && read(1) == 401,
		"o flush não tem o que gravar e o banco continua em 401: a escrita confirmada sumiu")
	must(rd.TxPipelined(ctx, func(pipe redis.Pipeliner) error {
		pipe.Set(ctx, key(1), 600, 200*time.Millisecond) // o erro: chave dirty com TTL
		pipe.SAdd(ctx, dirty, 1)
		return nil
	}))
	time.Sleep(300 * time.Millisecond)
	check(flushed() == 0 && dbRow(1).views == 401,
		"chave dirty com TTL dá no mesmo: expirou antes do flush e o 600 confirmado sumiu")

	fmt.Println("\n== 7. Memcached: o conjunto dirty não tem onde morar ==")
	fmt.Println("    sem conjunto nem transação, a lista de ids vira uma string montada com append")
	must(0, mc.Set(&memcache.Item{Key: mcDirty, Value: []byte("")}))
	must(0, mc.Append(&memcache.Item{Key: mcDirty, Value: []byte("1,")}))
	must(0, mc.Append(&memcache.Item{Key: mcDirty, Value: []byte("2,")}))
	taken := string(must(mc.Get(mcDirty)).Value)                          // [flush]   get: leu "1,2,"
	must(0, mc.Append(&memcache.Item{Key: mcDirty, Value: []byte("3,")})) // [cliente] marca a chave 3
	must(0, mc.Delete(mcDirty))                                           // [flush]   delete: a marca da chave 3 vai junto
	_, err = mc.Get(mcDirty)
	check(taken == "1,2," && errors.Is(err, memcache.ErrCacheMiss),
		`ler e apagar são dois comandos: o flush levou "1,2," e a marca da chave 3 se perdeu`)

	must(rd.Del(ctx, allKeys...).Result())
	fmt.Printf("\nOK: %d conferências\n", checks)
}
