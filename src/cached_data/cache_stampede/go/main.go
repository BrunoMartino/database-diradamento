// Cache stampede · Go (go-redis + gomemcache + pgx, goroutines)
//
// Uma chave quente expira e 50 requisições simultâneas dão miss ao mesmo tempo.
// O programa conta quantas consultas chegam ao PostgreSQL sem proteção e com
// cada mitigação: lock de recomputação (esperando ou servindo o valor velho),
// refresh antecipado, jitter no TTL e cache negativo. A contagem é feita no
// banco: a função cs_load_report avança a sequence cs_db_calls a cada chamada.
//
// Concorrência: uma goroutine por requisição, com um pool de 50 conexões ao
// PostgreSQL, largando juntas de uma barreira.
//
// Rodar: tools/run src/cached_data/cache_stampede/go/main.go
package main

import (
	"context"
	"errors"
	"fmt"
	"math/rand/v2"
	"os"
	"sort"
	"sync"
	"time"

	"github.com/bradfitz/gomemcache/memcache"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/redis/go-redis/v9"
)

const (
	n              = 50                      // requisições simultâneas
	querySeconds   = 0.4                     // quanto custa a consulta cara
	ttl            = 30 * time.Second        // TTL do valor no cache
	lockTTL        = 5 * time.Second         // expiração do lock: maior que o tempo de recalcular
	earlyTTL       = 5000 * time.Millisecond // seção 4: TTL da chave...
	refreshBelow   = 2000 * time.Millisecond // ...que é renovada quando faltar menos que isto
	almostExpired  = 1500 * time.Millisecond // ...e quanto falta para ela expirar quando as requisições chegam
	keys           = 200                     // seção 5: chaves gravadas no mesmo instante
	baseTTLMs      = 600
	jitterMs       = 300
	tickMs         = 50
	negativeTTL    = 1000 * time.Millisecond // seção 6: TTL curto do "não existe"
	key            = "cache_stampede:report:1"
	fresh          = key + ":fresh" // enquanto existir, o valor de key é considerado novo
	lock           = "cache_stampede:lock:report:1"
	missingKey     = "cache_stampede:report:999"
	mcLock         = "cache_stampede_lock"
	loadReportSQL  = "SELECT cs_load_report($1, $2)"
	loadReportsSQL = "SELECT count(cs_load_report(id, 0)) FROM unnest($1::int[]) AS id"
)

type result struct {
	source, value string
	ms            float64
}

var (
	ctx    = context.Background()
	pg     *pgxpool.Pool
	rd     *redis.Client
	mc     *memcache.Client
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

// ---- banco: a consulta cara, contada no próprio banco ----------------------

// Devolve o corpo do relatório, ou falso quando o id não existe.
func loadReport(id int, seconds float64) (string, bool) {
	var body *string
	must(0, pg.QueryRow(ctx, loadReportSQL, id, seconds).Scan(&body))
	if body == nil {
		return "", false
	}
	return *body, true
}

// Quantas consultas chegaram ao banco desde a última contagem.
func dbCalls() int {
	var count int
	must(0, pg.QueryRow(ctx, "SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM cs_db_calls").Scan(&count))
	must(pg.Exec(ctx, "SELECT setval('cs_db_calls', 1, false)"))
	return count
}

// O valor no cache, ou falso quando a chave não existe (go-redis devolve redis.Nil).
func cached(k string) (string, bool) {
	value, err := rd.Get(ctx, k).Result()
	if errors.Is(err, redis.Nil) {
		return "", false
	}
	must(0, err)
	return value, true
}

// ---- as estratégias: cada uma devolve (de onde veio, valor) ----------------

func unprotected() (string, string) {
	if value, found := cached(key); found {
		return "cache", value
	}
	value, _ := loadReport(1, querySeconds)
	must(rd.Set(ctx, key, value, ttl).Result())
	return "banco", value
}

// Lock de recomputação: SET NX com expiração. Devolve o token de quem ganhou.
func acquire() (string, bool) {
	token := fmt.Sprintf("%016x", rand.Uint64())
	return token, must(rd.SetNX(ctx, lock, token, lockTTL).Result())
}

// Só apaga o lock se ele ainda for de quem pede (o token confere).
var release = redis.NewScript(`
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
`)

// Só quem tem o lock chega aqui: consulta o banco, grava no cache e libera.
func recompute(token string, valueTTL, freshTTL time.Duration) string {
	value, _ := loadReport(1, querySeconds)
	must(rd.Set(ctx, key, value, valueTTL).Result())
	if freshTTL > 0 {
		must(rd.Set(ctx, fresh, 1, freshTTL).Result())
	}
	must(release.Run(ctx, rd, []string{lock}, token).Result())
	return value
}

func lockAndWait() (string, string) {
	if value, found := cached(key); found {
		return "cache", value
	}
	if token, won := acquire(); won {
		return "banco", recompute(token, ttl, 0)
	}
	for deadline := time.Now().Add(lockTTL); time.Now().Before(deadline); { // perdeu o lock: espera o valor aparecer
		time.Sleep(20 * time.Millisecond)
		if value, found := cached(key); found {
			return "espera", value
		}
	}
	value, _ := loadReport(1, querySeconds) // o dono do lock sumiu: vai ao banco
	return "banco", value
}

func lockAndServeStale() (string, string) {
	values := must(rd.MGet(ctx, key, fresh).Result())
	value, hasValue := values[0].(string)
	if hasValue && values[1] != nil {
		return "cache", value
	}
	if token, won := acquire(); won {
		return "banco", recompute(token, ttl, ttl/2)
	}
	if hasValue {
		return "velho", value // perdeu o lock: responde com o que tem
	}
	return lockAndWait()
}

func earlyRefresh() (string, string) {
	pipe := rd.Pipeline()
	get, pttl := pipe.Get(ctx, key), pipe.PTTL(ctx, key)
	_, err := pipe.Exec(ctx)
	if errors.Is(err, redis.Nil) {
		return lockAndWait()
	}
	must(0, err)
	if pttl.Val() < refreshBelow {
		if token, won := acquire(); won { // um só renova, antes de a chave expirar
			return "banco", recompute(token, earlyTTL, 0)
		}
	}
	return "cache", get.Val()
}

// Busca por id; com negative=true, o "não existe" também vai para o cache.
func find(id int, negative bool) (string, bool) {
	k := fmt.Sprintf("cache_stampede:report:%d", id)
	if value, found := cached(k); found {
		return value, value != "" // string vazia é o "não existe" cacheado
	}
	value, exists := loadReport(id, 0)
	if exists {
		must(rd.Set(ctx, k, value, ttl).Result())
	} else if negative {
		must(rd.Set(ctx, k, "", negativeTTL).Result())
	}
	return value, exists
}

// add só grava se a chave não existir; quem perde recebe ErrNotStored.
func memcachedLock() (string, string) {
	err := mc.Add(&memcache.Item{Key: mcLock, Value: []byte("token"), Expiration: 5})
	if errors.Is(err, memcache.ErrNotStored) {
		return "já existe", ""
	}
	must(0, err)
	return "ganhou", ""
}

// ---- concorrência ----------------------------------------------------------

// N requisições ao mesmo tempo. Devolve (de onde veio, valor, milissegundos) de cada uma.
func simultaneous(request func() (string, string)) []result {
	results := make([]result, n)
	barrier := make(chan struct{})
	var wg sync.WaitGroup
	for i := range results {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-barrier
			started := time.Now()
			source, value := request()
			results[i] = result{source, value, float64(time.Since(started).Microseconds()) / 1000}
		}()
	}
	close(barrier)
	wg.Wait()
	return results
}

func count(results []result, source string) int {
	total := 0
	for _, r := range results {
		if r.source == source {
			total++
		}
	}
	return total
}

func medianMs(results []result, source string) float64 {
	var values []float64
	for _, r := range results {
		if r.source == source {
			values = append(values, r.ms)
		}
	}
	sort.Float64s(values)
	return values[len(values)/2]
}

func expireHotKey() {
	must(rd.Set(ctx, key, "report v1", 100*time.Millisecond).Result())
	must(rd.Del(ctx, fresh, lock).Result())
	time.Sleep(150 * time.Millisecond)
	dbCalls()
}

// Grava as chaves no mesmo instante e lê todas a cada tickMs; cada miss é uma consulta.
//
// Devolve quantas chaves expiram no intervalo mais cheio (pelo PEXPIRETIME de cada uma), o
// maior número de consultas numa leitura, quantas leituras tiveram miss e o total de consultas.
func expiryPeak(jitter bool) (fullest, peak, reads, total int) {
	names := make([]string, keys)
	for i := range names {
		names[i] = fmt.Sprintf("cache_stampede:jitter:%d", i+1)
	}
	nowMs := must(rd.Time(ctx).Result()).UnixMilli()
	pipe := rd.Pipeline()
	for _, name := range names {
		ttlMs := baseTTLMs
		if jitter {
			ttlMs += rand.IntN(2*jitterMs+1) - jitterMs
		}
		pipe.Do(ctx, "SET", name, "v", "PXAT", nowMs+int64(ttlMs)) // expiração absoluta: mesmo TTL, mesmo milissegundo
	}
	must(pipe.Exec(ctx))
	pipe = rd.Pipeline()
	expirations := make([]*redis.Cmd, keys)
	for i, name := range names {
		expirations[i] = pipe.Do(ctx, "PEXPIRETIME", name)
	}
	must(pipe.Exec(ctx))
	slots := map[int64]int{}
	for _, expiresAt := range expirations {
		slot := (must(expiresAt.Int64()) - nowMs) / tickMs
		slots[slot]++
		fullest = max(fullest, slots[slot])
	}
	started := time.Now()
	for tick := 1; tick < (baseTTLMs+jitterMs)/tickMs+4; tick++ {
		time.Sleep(time.Until(started.Add(time.Duration(tick*tickMs) * time.Millisecond)))
		var missing []int32
		for i, value := range must(rd.MGet(ctx, names...).Result()) {
			if value == nil {
				missing = append(missing, int32(i+1))
			}
		}
		if len(missing) == 0 {
			continue
		}
		must(pg.Exec(ctx, loadReportsSQL, missing))
		pipe := rd.Pipeline()
		for _, id := range missing {
			pipe.Set(ctx, names[id-1], "v", ttl)
		}
		must(pipe.Exec(ctx))
		peak = max(peak, len(missing))
		reads++
	}
	must(rd.Del(ctx, names...).Result())
	return fullest, peak, reads, dbCalls()
}

func main() {
	pgURL := fmt.Sprintf("postgres://lab:lab@%s:%s/lab?pool_max_conns=%d",
		env("PG_HOST", "localhost"), env("PG_PORT", "55432"), n+1)
	pg = must(pgxpool.New(ctx, pgURL))
	defer pg.Close()
	rd = redis.NewClient(&redis.Options{Addr: env("REDIS_HOST", "localhost") + ":" + env("REDIS_PORT", "56379")})
	defer rd.Close()
	mc = memcache.New(env("MEMCACHED_HOST", "localhost") + ":" + env("MEMCACHED_PORT", "51211"))

	// ---- preparação --------------------------------------------------------
	must(pg.Exec(ctx, "DROP TABLE IF EXISTS cs_reports"))
	must(pg.Exec(ctx, "DROP SEQUENCE IF EXISTS cs_db_calls"))
	must(pg.Exec(ctx, "CREATE TABLE cs_reports (id int PRIMARY KEY, body text NOT NULL)"))
	must(pg.Exec(ctx, "INSERT INTO cs_reports SELECT g, 'report v1' FROM generate_series(1, $1) g", keys))
	must(pg.Exec(ctx, "CREATE SEQUENCE cs_db_calls")) // contador: não bloqueia e não espera commit
	must(pg.Exec(ctx, `
CREATE OR REPLACE FUNCTION cs_load_report(p_id int, p_seconds float) RETURNS text AS $$
DECLARE
    v_body text;
BEGIN
    PERFORM nextval('cs_db_calls');  -- conta a consulta
    PERFORM pg_sleep(p_seconds);     -- a parte cara
    SELECT body INTO v_body FROM cs_reports WHERE id = p_id;
    RETURN v_body;                   -- NULL quando o id não existe
END;
$$ LANGUAGE plpgsql`))
	must(rd.Del(ctx, key, fresh, lock, missingKey).Result())
	mc.Delete(mcLock)

	fmt.Println("Cache stampede · Redis + Memcached + PostgreSQL")

	fmt.Println("\n== 1. Sem proteção: a chave quente expira e todos vão ao banco ==")
	fmt.Printf("    %d requisições simultâneas; a consulta leva %.0f ms\n", n, querySeconds*1000)
	expireHotKey()
	results := simultaneous(unprotected)
	check(count(results, "banco") == n && dbCalls() == n,
		fmt.Sprintf("as %d deram miss e as %d foram ao banco: %d consultas para o mesmo valor", n, n, n))

	fmt.Println("\n== 2. Lock de recomputação: um recalcula, os outros esperam ==")
	expireHotKey()
	results = simultaneous(lockAndWait)
	check(count(results, "banco") == 1 && count(results, "espera")+count(results, "cache") == n-1,
		fmt.Sprintf("1 requisição ganhou o lock (SET NX PX) e foi ao banco; as outras %d esperaram e leram do cache", n-1))
	check(dbCalls() == 1, fmt.Sprintf("1 consulta ao banco em vez de %d", n))
	fmt.Printf("    ~ quem esperou respondeu em %.0f ms (mediana)\n", medianMs(results, "espera"))
	must(rd.SetNX(ctx, lock, "dono que morreu", 400*time.Millisecond).Result())
	_, won := acquire()
	blocked := !won
	time.Sleep(500 * time.Millisecond)
	token, won := acquire()
	check(blocked && won,
		"o lock expira: quem ganhou morreu sem liberar e, passados os 400 ms da expiração, outro consegue o lock")
	refused := must(release.Run(ctx, rd, []string{lock}, "dono que morreu").Int()) == 0
	owner, _ := cached(lock)
	check(refused && owner == token, "o dono antigo tenta liberar com o token dele: o script não apaga o lock do novo dono")
	must(release.Run(ctx, rd, []string{lock}, token).Result())

	fmt.Println("\n== 3. Lock de recomputação: os outros servem o valor velho ==")
	must(pg.Exec(ctx, "UPDATE cs_reports SET body = 'report v2' WHERE id = 1"))
	must(rd.Set(ctx, key, "report v1", ttl).Result()) // o valor continua no cache, mas fresh já expirou
	must(rd.Del(ctx, fresh).Result())
	dbCalls()
	results = simultaneous(lockAndServeStale)
	check(count(results, "banco") == 1 && count(results, "velho")+count(results, "cache") == n-1,
		fmt.Sprintf("1 requisição recalculou; as outras %d responderam sem esperar", n-1))
	current, _ := cached(key)
	check(dbCalls() == 1 && current == "report v2", "1 consulta ao banco, e o cache ficou com o valor novo")
	stale, allOld := count(results, "velho"), true
	for _, r := range results {
		allOld = allOld && (r.source != "velho" || r.value == "report v1")
	}
	check(stale > 0 && allOld, "quem não esperou recebeu 'report v1', o valor velho")
	fmt.Printf("    ~ %d receberam o valor velho em %.0f ms (mediana); quem recalculou levou %.0f ms\n",
		stale, medianMs(results, "velho"), medianMs(results, "banco"))

	fmt.Println("\n== 4. Refresh antecipado: renovar antes de expirar ==")
	fmt.Printf("    TTL de %d ms; quem lê com menos de %d ms restantes tenta renovar\n",
		earlyTTL.Milliseconds(), refreshBelow.Milliseconds())
	must(rd.Set(ctx, key, "report v2", almostExpired).Result())
	fmt.Printf("    a chave está a %d ms de expirar\n", almostExpired.Milliseconds())
	dbCalls()
	results = simultaneous(earlyRefresh)
	check(count(results, "banco") == 1 && count(results, "cache") == n-1 && dbCalls() == 1,
		fmt.Sprintf("1 requisição renovou a chave (1 consulta); as outras %d foram hit e nenhuma deu miss", n-1))
	results = simultaneous(earlyRefresh)
	check(must(rd.PTTL(ctx, key).Result()) > refreshBelow && count(results, "cache") == n && dbCalls() == 0,
		fmt.Sprintf("a chave voltou a ter mais de %d ms: outras %d requisições, %d hits e 0 consultas",
			refreshBelow.Milliseconds(), n, n))

	fmt.Println("\n== 5. Jitter no TTL: expirações espalhadas ==")
	fmt.Printf("    %d chaves gravadas no mesmo instante e lidas a cada %d ms; cada miss é uma consulta\n", keys, tickMs)
	fullest, peak, reads, total := expiryPeak(false)
	check(fullest == keys && peak == keys && reads == 1 && total == keys,
		fmt.Sprintf("TTL de %d ms para todas: as %d expiram no mesmo intervalo e viram %d consultas numa leitura só",
			baseTTLMs, keys, keys))
	fullest, peak, reads, total = expiryPeak(true)
	fmt.Printf("    ~ TTL de %d ± %d ms: no máximo %d chaves expiram no mesmo intervalo; "+
		"pico de %d consultas numa leitura, em %d leituras com miss\n", baseTTLMs, jitterMs, fullest, peak, reads)
	check(fullest <= keys/2 && total == keys,
		fmt.Sprintf("com jitter, menos da metade das chaves expira no mesmo intervalo; o total continua %d consultas", keys))

	fmt.Println("\n== 6. Cache negativo: cachear o \"não existe\" ==")
	notFound := 0
	for i := 0; i < 20; i++ {
		if _, exists := find(999, false); !exists {
			notFound++
		}
	}
	check(notFound == 20 && dbCalls() == 20,
		"sem cache negativo: 20 buscas por um id que não existe, 20 consultas ao banco")
	notFound = 0
	for i := 0; i < 20; i++ {
		if _, exists := find(999, true); !exists {
			notFound++
		}
	}
	check(notFound == 20 && dbCalls() == 1,
		fmt.Sprintf("com cache negativo (TTL de %d ms): 20 buscas, 1 consulta", negativeTTL.Milliseconds()))
	must(pg.Exec(ctx, "INSERT INTO cs_reports VALUES (999, 'report 999')"))
	_, exists := find(999, true)
	check(!exists && dbCalls() == 0, "a linha é criada no banco e o cache continua respondendo \"não existe\"")
	time.Sleep(negativeTTL + 100*time.Millisecond)
	body, _ := find(999, true)
	check(body == "report 999", "passado o TTL curto, a busca encontra a linha")

	fmt.Println("\n== 7. Memcached: add como lock de recomputação ==")
	results = simultaneous(memcachedLock)
	check(count(results, "ganhou") == 1 && count(results, "já existe") == n-1,
		fmt.Sprintf("%d tentativas simultâneas de add na mesma chave: 1 ganhou, %d receberam \"já existe\"", n, n-1))

	must(rd.Del(ctx, key, fresh, lock, missingKey).Result())
	mc.Delete(mcLock)
	fmt.Printf("\nOK: %d conferências\n", checks)
}
