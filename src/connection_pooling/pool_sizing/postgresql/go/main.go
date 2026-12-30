// Dimensionar o pool · PostgreSQL · Go (pgxpool)
//
// Quatro medições sobre o tamanho do pool:
//   1. Os padrões reais da biblioteca instalada.
//   2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
//      tempo de espera finito, a espera longa vira um erro tratável e o
//      servidor nunca vê mais conexões que o MaxConns. O pgxpool não tem
//      tempo de espera próprio: o limite é o prazo do context passado ao
//      Acquire.
//   3. O limite do servidor: a conexão além de max_connections é recusada.
//   4. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
//      100. O pool grande não atende mais consultas por segundo, só troca a
//      espera na fila do pool por espera dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/postgresql/go/main.go

package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"runtime"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

const (
	app     = "pool_sizing"
	workers = 100                                                         // requisições simultâneas na carga
	rounds  = 10                                                          // consultas que cada uma faz
	work    = "SELECT count(*) FROM pool_load WHERE payload LIKE '%abc%'" // varre 5.000 linhas: só CPU
)

var ctx = context.Background()

func env(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}

func check(ok bool, msg string) {
	if !ok {
		fmt.Printf("    ✘ %s\n", msg)
		os.Exit(1)
	}
	fmt.Printf("    ✔ %s\n", msg)
}

func must(err error) {
	if err != nil {
		check(false, err.Error())
	}
}

func connect(url string) *pgx.Conn {
	conn, err := pgx.Connect(ctx, url)
	must(err)
	return conn
}

// Conexões desta aplicação que o servidor enxerga.
func appConnections(admin *pgx.Conn) int {
	var n int
	must(admin.QueryRow(ctx, "SELECT count(*) FROM pg_stat_activity WHERE application_name = $1", app).Scan(&n))
	return n
}

func newPool(url string, maxConns int32) *pgxpool.Pool {
	config, err := pgxpool.ParseConfig(url)
	must(err)
	config.MaxConns = maxConns
	config.ConnConfig.RuntimeParams["application_name"] = app
	pool, err := pgxpool.NewWithConfig(ctx, config)
	must(err)
	return pool
}

// Uma rodada da carga: cada requisição pede uma conexão, consulta e devolve.
func load(pool *pgxpool.Pool, rounds int) (waited, inDatabase time.Duration) {
	var waitedNanos, inDatabaseNanos atomic.Int64
	var group sync.WaitGroup
	for range workers {
		group.Add(1)
		go func() {
			defer group.Done()
			for range rounds {
				asked := time.Now()
				conn, err := pool.Acquire(ctx)
				must(err)
				got := time.Now()
				var matches int
				err = conn.QueryRow(ctx, work).Scan(&matches)
				conn.Release()
				must(err)
				waitedNanos.Add(int64(got.Sub(asked)))
				inDatabaseNanos.Add(int64(time.Since(got)))
			}
		}()
	}
	group.Wait()
	return time.Duration(waitedNanos.Load()), time.Duration(inDatabaseNanos.Load())
}

func milliseconds(total time.Duration, queries int) string {
	return fmt.Sprintf("%.1f ms", float64(total.Microseconds())/1000/float64(queries))
}

func main() {
	// sslmode=disable: o servidor do laboratório não tem TLS.
	url := fmt.Sprintf("postgres://lab:lab@%s:%s/lab?sslmode=disable", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))
	admin := connect(url)
	for _, sql := range []string{
		"DROP TABLE IF EXISTS pool_load",
		"CREATE TABLE pool_load (id int PRIMARY KEY, payload text NOT NULL)",
		"INSERT INTO pool_load SELECT g, md5(g::text) FROM generate_series(1, 5000) g",
		"ANALYZE pool_load",
	} {
		_, err := admin.Exec(ctx, sql)
		must(err)
	}

	fmt.Println("Dimensionar o pool · PostgreSQL · Go (pgxpool)")

	// -----------------------------------------------------------------------
	fmt.Println("\nPadrões da biblioteca (lidos de pgxpool.ParseConfig)")
	defaults, err := pgxpool.ParseConfig(url)
	must(err)
	fmt.Printf("    MaxConns           %d (o maior entre 4 e o número de CPUs, que aqui é %d)\n", defaults.MaxConns, runtime.NumCPU())
	fmt.Printf("    MinConns           %d\n", defaults.MinConns)
	fmt.Printf("    MaxConnIdleTime    %v\n", defaults.MaxConnIdleTime)
	fmt.Printf("    MaxConnLifetime    %v\n", defaults.MaxConnLifetime)
	fmt.Printf("    HealthCheckPeriod  %v\n", defaults.HealthCheckPeriod)
	check(
		defaults.MaxConns == int32(max(4, runtime.NumCPU())) && defaults.MinConns == 0 &&
			defaults.MaxConnIdleTime == 30*time.Minute && defaults.MaxConnLifetime == time.Hour && defaults.HealthCheckPeriod == time.Minute,
		"até max(4, CPUs) conexões, conexão ociosa fechada depois de 30 min e qualquer uma depois de 1 h, conferidas a cada minuto; a espera por uma livre é limitada pelo context, não pelo pool",
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nFila é feature: 6 requisições de 300 ms num pool de 2, com espera máxima de 500 ms")
	pool := newPool(url, 2)
	outcomes := make(chan string, 6)
	for range 6 {
		go func() {
			patience, cancel := context.WithTimeout(ctx, 500*time.Millisecond) // só para esperar a conexão
			conn, err := pool.Acquire(patience)
			cancel()
			if err != nil {
				outcomes <- err.Error()
				return
			}
			defer conn.Release()
			_, err = conn.Exec(ctx, "SELECT pg_sleep(0.3)")
			must(err)
			outcomes <- "atendida"
		}()
	}
	seen := 0
	for range 10 { // durante a primeira leva, de 25 em 25 ms
		time.Sleep(25 * time.Millisecond)
		seen = max(seen, appConnections(admin))
	}
	served, refused, example := 0, 0, "nenhum erro"
	for range 6 {
		if outcome := <-outcomes; outcome == "atendida" {
			served++
		} else {
			refused, example = refused+1, outcome
		}
	}
	pool.Close()
	check(seen == 2, fmt.Sprintf("com 6 requisições em andamento, o servidor vê %d conexões desta aplicação: as outras esperam no cliente", seen))
	check(
		served >= 2 && refused >= 2 && served+refused == 6,
		fmt.Sprintf("%d atendidas; %d desistiram depois de 500 ms na fila, com um erro que a aplicação trata: %s", served, refused, example),
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nLimite do servidor: abrir conexões até o banco recusar")
	var setting string
	must(admin.QueryRow(ctx, "SHOW max_connections").Scan(&setting))
	maxConnections, err := strconv.Atoi(setting)
	must(err)
	var open []*pgx.Conn
	refusal := "nenhuma recusa"
	for range maxConnections + 1 {
		conn, err := pgx.Connect(ctx, url)
		if err != nil {
			var refused *pgconn.PgError
			if errors.As(err, &refused) {
				refusal = refused.Code + " " + refused.Message
			}
			break
		}
		open = append(open, conn)
	}
	var total int
	must(admin.QueryRow(ctx, "SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend'").Scan(&total))
	for _, conn := range open {
		must(conn.Close(ctx))
	}
	check(
		refusal == "53300 sorry, too many clients already" && total == maxConnections,
		fmt.Sprintf("max_connections = %d: com %d conexões abertas, a seguinte é recusada com %s", maxConnections, total, refusal),
	)

	// -----------------------------------------------------------------------
	fmt.Printf("\nMais conexão não é mais desempenho: %d requisições simultâneas, %d consultas por tamanho de pool\n", workers, workers*rounds)
	fmt.Println("    pool   consultas/s   espera média no pool   tempo médio no banco")

	must(admin.Close(ctx)) // a conexão de conferência também ocupa vaga no servidor
	answered, withinLimit := 0, true
	for _, size := range []int32{1, 2, 5, 10, 20, 50, 100} {
		pool := newPool(url, size)
		// Espera o servidor soltar as conexões do pool anterior: o de 100 usa todas as vagas.
		// Quem pergunta é a primeira conexão do pool novo, para não ocupar uma vaga a mais.
		for others := 1; others > 0; time.Sleep(20 * time.Millisecond) {
			must(pool.QueryRow(ctx, "SELECT count(*) FROM pg_stat_activity WHERE application_name = $1 AND pid <> pg_backend_pid()", app).Scan(&others))
		}
		load(pool, 2) // aquecimento: abre as conexões, fora da medição
		start := time.Now()
		waited, inDatabase := load(pool, rounds)
		seconds := time.Since(start).Seconds()
		queries := workers * rounds
		answered += queries
		withinLimit = withinLimit && pool.Stat().NewConnsCount() <= int64(size)
		fmt.Printf("    %4d%14.0f%23s%22s\n", size, float64(queries)/seconds, milliseconds(waited, queries), milliseconds(inDatabase, queries))
		pool.Close()
	}
	check(answered == 7*workers*rounds && withinLimit, fmt.Sprintf("as %d consultas responderam e nenhum pool passou do seu MaxConns", answered))
}
