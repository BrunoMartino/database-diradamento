// Dimensionar o pool · MySQL · Go (database/sql)
//
// Quatro medições sobre o tamanho do pool:
//   1. Os padrões reais do database/sql: sem SetMaxOpenConns o pool não tem
//      limite, e só duas conexões ociosas são guardadas.
//   2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
//      tempo de espera finito, a espera longa vira um erro tratável e o
//      servidor nunca executa mais consultas que o limite. O database/sql não
//      tem tempo de espera próprio: o limite é o prazo do context passado ao
//      db.Conn.
//   3. O limite do servidor: a conexão além de max_connections é recusada.
//   4. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
//      100. O pool grande não atende mais consultas por segundo, só troca a
//      espera na fila do pool por espera dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mysql/go/main.go

package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"github.com/go-sql-driver/mysql"
)

const (
	workers = 100                                                         // requisições simultâneas na carga
	rounds  = 10                                                          // consultas que cada uma faz
	work    = "SELECT COUNT(*) FROM pool_load WHERE payload LIKE '%abc%'" // varre 5.000 linhas: só CPU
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

func open(dsn string) *sql.DB {
	db, err := sql.Open("mysql", dsn)
	must(err)
	return db
}

// Uma rodada da carga: cada requisição pede uma conexão, consulta e devolve.
func load(db *sql.DB, rounds int) (waited, inDatabase time.Duration) {
	var waitedNanos, inDatabaseNanos atomic.Int64
	var group sync.WaitGroup
	for range workers {
		group.Add(1)
		go func() {
			defer group.Done()
			for range rounds {
				asked := time.Now()
				conn, err := db.Conn(ctx)
				must(err)
				got := time.Now()
				var matches int
				err = conn.QueryRowContext(ctx, work).Scan(&matches)
				must(conn.Close()) // devolve ao pool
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
	dsn := fmt.Sprintf("root:lab@tcp(%s:%s)/lab?interpolateParams=true", env("MYSQL_HOST", "127.0.0.1"), env("MYSQL_PORT", "53306"))
	adminPool := open(dsn)
	admin, err := adminPool.Conn(ctx) // uma conexão de conferência, sempre a mesma
	must(err)
	for _, statement := range []string{
		"DROP TABLE IF EXISTS pool_load",
		"CREATE TABLE pool_load (id int PRIMARY KEY, payload varchar(32) NOT NULL)",
		"SET SESSION cte_max_recursion_depth = 5000",
		"INSERT INTO pool_load (id, payload) WITH RECURSIVE g (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM g WHERE n < 5000) SELECT n, MD5(n) FROM g",
	} {
		_, err := admin.ExecContext(ctx, statement)
		must(err)
	}
	// Conexões abertas no servidor, contando a de conferência.
	connected := func() (total int) {
		var name string
		must(admin.QueryRowContext(ctx, "SHOW STATUS LIKE 'Threads_connected'").Scan(&name, &total))
		return total
	}
	// Conexões que estão executando a consulta de 300 ms da demonstração da fila.
	running := func() (n int) {
		must(admin.QueryRowContext(ctx, "SELECT COUNT(*) FROM performance_schema.processlist WHERE info LIKE 'SELECT SLEEP(0.3)%'").Scan(&n))
		return n
	}

	fmt.Println("Dimensionar o pool · MySQL · Go (database/sql)")

	// -----------------------------------------------------------------------
	fmt.Println("\nPadrões da biblioteca (lidos de db.Stats() antes e depois de 20 consultas simultâneas de 200 ms)")
	db := open(dsn)
	limit := db.Stats().MaxOpenConnections
	var group sync.WaitGroup
	for range 20 {
		group.Add(1)
		go func() {
			defer group.Done()
			var slept int
			must(db.QueryRow("SELECT SLEEP(0.2)").Scan(&slept))
		}()
	}
	group.Wait()
	stats := db.Stats()
	opened := int64(stats.OpenConnections) + stats.MaxIdleClosed
	must(db.Close())
	fmt.Printf("    MaxOpenConnections   %d: sem limite (as 20 consultas abriram %d conexões)\n", limit, opened)
	fmt.Printf("    MaxIdleConns         %d (terminadas as consultas, o pool guardou %d conexões ociosas e fechou %d)\n", stats.Idle, stats.Idle, stats.MaxIdleClosed)
	check(
		limit == 0 && opened == 20 && stats.Idle == 2 && stats.MaxIdleClosed == 18,
		"sem SetMaxOpenConns o pool abre quantas conexões forem pedidas e só guarda 2 ociosas; a espera por uma livre é limitada pelo context, não pelo pool",
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nFila é feature: 6 requisições de 300 ms num pool de 2, com espera máxima de 500 ms")
	db = open(dsn)
	db.SetMaxOpenConns(2)
	outcomes := make(chan string, 6)
	for range 6 {
		go func() {
			patience, cancel := context.WithTimeout(ctx, 500*time.Millisecond) // só para esperar a conexão
			conn, err := db.Conn(patience)
			cancel()
			if err != nil {
				outcomes <- err.Error()
				return
			}
			defer conn.Close()
			_, err = conn.ExecContext(ctx, "SELECT SLEEP(0.3)")
			must(err)
			outcomes <- "atendida"
		}()
	}
	seen := 0
	for range 10 { // durante a primeira leva, de 25 em 25 ms
		time.Sleep(25 * time.Millisecond)
		seen = max(seen, running())
	}
	served, refused, example := 0, 0, "nenhum erro"
	for range 6 {
		if outcome := <-outcomes; outcome == "atendida" {
			served++
		} else {
			refused, example = refused+1, outcome
		}
	}
	must(db.Close())
	check(seen == 2, fmt.Sprintf("com 6 requisições em andamento, o servidor executa %d consultas desta aplicação: as outras esperam no cliente", seen))
	check(
		served >= 2 && refused >= 2 && served+refused == 6,
		fmt.Sprintf("%d atendidas; %d desistiram depois de 500 ms na fila, com um erro que a aplicação trata: %s", served, refused, example),
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nLimite do servidor: abrir conexões até o banco recusar")
	var name string
	var maxConnections int
	must(admin.QueryRowContext(ctx, "SHOW VARIABLES LIKE 'max_connections'").Scan(&name, &maxConnections))
	db = open(dsn) // sem SetMaxOpenConns: o pool não segura ninguém
	var held []*sql.Conn
	refusal := "nenhuma recusa"
	for range maxConnections + 1 {
		conn, err := db.Conn(ctx) // cada db.Conn não devolvido é uma conexão aberta
		if err != nil {
			var refused *mysql.MySQLError
			if errors.As(err, &refused) {
				refusal = fmt.Sprintf("%d %s", refused.Number, refused.Message)
			}
			break
		}
		held = append(held, conn)
	}
	total := connected()
	for _, conn := range held {
		must(conn.Close())
	}
	must(db.Close())
	check(
		refusal == "1040 Too many connections" && total == maxConnections+1,
		fmt.Sprintf("max_connections = %d: com %d conexões abertas (o root tem direito a uma além do limite), a seguinte é recusada com %s", maxConnections, total, refusal),
	)

	// -----------------------------------------------------------------------
	fmt.Printf("\nMais conexão não é mais desempenho: %d requisições simultâneas, %d consultas por tamanho de pool\n", workers, workers*rounds)
	fmt.Println("    pool   consultas/s   espera média no pool   tempo médio no banco")

	answered, withinLimit := 0, true
	for _, size := range []int{1, 2, 5, 10, 20, 50, 100} {
		// Espera o servidor encerrar as conexões do pool anterior: 50 que ainda
		// fecham mais 100 novas chegariam perto demais de max_connections.
		for connected() > 5 {
			time.Sleep(20 * time.Millisecond)
		}
		db := open(dsn)
		db.SetMaxOpenConns(size)
		db.SetMaxIdleConns(size) // sem isto só 2 ficariam abertas entre uma consulta e outra, e a carga mediria conexões novas
		load(db, 2)              // aquecimento: abre as conexões, fora da medição
		start := time.Now()
		waited, inDatabase := load(db, rounds)
		seconds := time.Since(start).Seconds()
		queries := workers * rounds
		answered += queries
		withinLimit = withinLimit && db.Stats().OpenConnections <= size
		fmt.Printf("    %4d%14.0f%23s%22s\n", size, float64(queries)/seconds, milliseconds(waited, queries), milliseconds(inDatabase, queries))
		must(db.Close())
	}
	check(answered == 7*workers*rounds && withinLimit, fmt.Sprintf("as %d consultas responderam e nenhum pool passou do seu SetMaxOpenConns", answered))
	must(admin.Close())
	must(adminPool.Close())
}
