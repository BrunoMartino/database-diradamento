// Pool × conexão nova · PostgreSQL · Go (pgx.Connect × pgxpool)
//
// Reproduz o experimento do tema: 1.000 consultas triviais abrindo e fechando
// uma conexão a cada uma (pgx.Connect), e as mesmas 1.000 num pool criado uma
// vez só (pgxpool). O pg_backend_pid() de cada resposta diz qual processo do
// servidor atendeu: conta-se quantas conexões diferentes cada jeito usou. No
// fim, 50 consultas simultâneas num pool de 5 mostram o pool como porteiro: as
// 50 respondem e o servidor não vê mais que 5 conexões.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/postgresql/go/main.go

package main

import (
	"context"
	"fmt"
	"os"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

const (
	queries = 1000
	query   = "SELECT name, pg_backend_pid() AS backend FROM pool_employees WHERE id = $1"
)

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

func row(label, mean, connections string) {
	fmt.Printf("    %-32s%18s%22s\n", label, mean, connections)
}

func mean(start time.Time) string {
	return fmt.Sprintf("%.2f ms", float64(time.Since(start).Microseconds())/1000/queries)
}

// Pool com no máximo maxConns conexões.
func newPool(ctx context.Context, url string, maxConns int32) *pgxpool.Pool {
	config, err := pgxpool.ParseConfig(url)
	must(err)
	config.MaxConns = maxConns
	pool, err := pgxpool.NewWithConfig(ctx, config)
	must(err)
	return pool
}

func main() {
	ctx := context.Background()
	// sslmode=disable: o servidor do laboratório não tem TLS. Sem isso o pgx tenta
	// TLS, é recusado e conecta de novo em texto puro, a cada conexão.
	url := fmt.Sprintf("postgres://lab:lab@%s:%s/lab?sslmode=disable", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))

	setup, err := pgx.Connect(ctx, url)
	must(err)
	for _, sql := range []string{
		"DROP TABLE IF EXISTS pool_employees",
		"CREATE TABLE pool_employees (id int PRIMARY KEY, name text NOT NULL)",
		"INSERT INTO pool_employees SELECT g, 'employee ' || g FROM generate_series(1, 1000) g",
	} {
		_, err = setup.Exec(ctx, sql)
		must(err)
	}
	must(setup.Close(ctx))

	fmt.Println("Pool × conexão nova · PostgreSQL · Go (pgx.Connect × pgxpool)")
	fmt.Printf("\n%d consultas, uma depois da outra\n", queries)
	row("jeito", "média por consulta", "conexões no servidor")

	var name string
	var backend int

	// Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
	oldBackends := map[int]bool{}
	start := time.Now()
	for i := 1; i <= queries; i++ {
		conn, err := pgx.Connect(ctx, url)
		must(err)
		must(conn.QueryRow(ctx, query, i).Scan(&name, &backend))
		oldBackends[backend] = true
		must(conn.Close(ctx))
	}
	row("abrir e fechar a cada consulta", mean(start), fmt.Sprint(len(oldBackends)))

	// Jeito com pool: UM pool, criado na subida da aplicação, nunca por requisição.
	pool := newPool(ctx, url, 10)
	poolBackends := map[int]bool{}
	start = time.Now()
	for i := 1; i <= queries; i++ {
		must(pool.QueryRow(ctx, query, i).Scan(&name, &backend)) // pega uma conexão livre, executa e devolve
		poolBackends[backend] = true
	}
	row("pool (MaxConns 10)", mean(start), fmt.Sprint(len(poolBackends)))
	pool.Close()

	check(len(oldBackends) == queries, fmt.Sprintf("abrir e fechar: cada consulta foi atendida por uma conexão diferente (%d)", len(oldBackends)))
	check(len(poolBackends) <= 10, fmt.Sprintf("pool: as %d consultas reusaram conexões (%d, limite 10)", queries, len(poolBackends)))

	// O pool como porteiro: mais requisições simultâneas do que conexões. Cada
	// consulta roda numa goroutine; as que não acham conexão livre esperam.
	fmt.Println("\n50 consultas simultâneas num pool de 5")
	small := newPool(ctx, url, 5)
	burstBackends := map[int]bool{}
	var mutex sync.Mutex
	var group sync.WaitGroup
	for i := 1; i <= 50; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			var name string
			var backend int
			must(small.QueryRow(ctx, "SELECT name, pg_backend_pid() AS backend, pg_sleep(0.01) FROM pool_employees WHERE id = $1", i).Scan(&name, &backend, nil))
			mutex.Lock()
			burstBackends[backend] = true
			mutex.Unlock()
		}()
	}
	group.Wait()
	small.Close()
	check(len(burstBackends) <= 5, fmt.Sprintf("as 50 responderam e o servidor atendeu com no máximo 5 conexões (%d)", len(burstBackends)))
}
