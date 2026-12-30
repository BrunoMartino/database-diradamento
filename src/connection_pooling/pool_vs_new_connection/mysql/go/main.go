// Pool × conexão nova · MySQL · Go (sql.Open por consulta × um sql.DB)
//
// Em Go, o *sql.DB do database/sql já é um pool: não existe "conexão sem
// pool" na API. O jeito antigo aparece quando o código chama sql.Open e
// db.Close() a cada requisição, criando e destruindo um pool inteiro para
// uma consulta. Reproduz o experimento do tema: 1.000 consultas triviais
// desse jeito, e as mesmas 1.000 num sql.DB criado uma vez só. O
// CONNECTION_ID() de cada resposta diz qual conexão do servidor atendeu:
// conta-se quantas conexões diferentes cada jeito usou. No fim, 50 consultas
// simultâneas num pool de 5 mostram o pool como porteiro: as 50 respondem e o
// servidor não vê mais que 5 conexões.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mysql/go/main.go

package main

import (
	"database/sql"
	"fmt"
	"os"
	"sync"
	"time"

	_ "github.com/go-sql-driver/mysql"
)

const (
	queries = 1000
	query   = "SELECT name, CONNECTION_ID() AS backend FROM pool_employees WHERE id = ?"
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

// sql.Open não conecta: só prepara o pool. As conexões abrem sob demanda.
func open(dsn string) *sql.DB {
	db, err := sql.Open("mysql", dsn)
	must(err)
	return db
}

func main() {
	// interpolateParams: o driver monta o SQL no cliente, uma ida ao servidor
	// por consulta, em vez de preparar, executar e fechar um statement.
	dsn := fmt.Sprintf("root:lab@tcp(%s:%s)/lab?interpolateParams=true", env("MYSQL_HOST", "127.0.0.1"), env("MYSQL_PORT", "53306"))

	setup := open(dsn)
	for _, statement := range []string{
		"DROP TABLE IF EXISTS pool_employees",
		"CREATE TABLE pool_employees (id int PRIMARY KEY, name varchar(40) NOT NULL)",
		`INSERT INTO pool_employees
		   WITH RECURSIVE g (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM g WHERE n < 1000)
		 SELECT n, CONCAT('employee ', n) FROM g`,
	} {
		_, err := setup.Exec(statement)
		must(err)
	}
	must(setup.Close())

	fmt.Println("Pool × conexão nova · MySQL · Go (sql.Open por consulta × um sql.DB)")
	fmt.Printf("\n%d consultas, uma depois da outra\n", queries)
	row("jeito", "média por consulta", "conexões no servidor")

	var name string
	var backend int

	// Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
	oldBackends := map[int]bool{}
	start := time.Now()
	for i := 1; i <= queries; i++ {
		db := open(dsn)
		must(db.QueryRow(query, i).Scan(&name, &backend))
		oldBackends[backend] = true
		must(db.Close())
	}
	row("abrir e fechar a cada consulta", mean(start), fmt.Sprint(len(oldBackends)))

	// Jeito com pool: UM sql.DB, criado na subida da aplicação, nunca por requisição.
	pool := open(dsn)
	pool.SetMaxOpenConns(10) // sem isto o database/sql não tem limite de conexões
	poolBackends := map[int]bool{}
	start = time.Now()
	for i := 1; i <= queries; i++ {
		must(pool.QueryRow(query, i).Scan(&name, &backend)) // pega uma conexão livre, executa e devolve
		poolBackends[backend] = true
	}
	row("pool (SetMaxOpenConns 10)", mean(start), fmt.Sprint(len(poolBackends)))
	must(pool.Close())

	check(len(oldBackends) == queries, fmt.Sprintf("abrir e fechar: cada consulta foi atendida por uma conexão diferente (%d)", len(oldBackends)))
	check(len(poolBackends) <= 10, fmt.Sprintf("pool: as %d consultas reusaram conexões (%d, limite 10)", queries, len(poolBackends)))

	// O pool como porteiro: mais requisições simultâneas do que conexões. Cada
	// consulta roda numa goroutine; as que não acham conexão livre esperam.
	fmt.Println("\n50 consultas simultâneas num pool de 5")
	small := open(dsn)
	small.SetMaxOpenConns(5)
	burstBackends := map[int]bool{}
	var mutex sync.Mutex
	var group sync.WaitGroup
	for i := 1; i <= 50; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			var name string
			var backend, slept int
			must(small.QueryRow("SELECT name, CONNECTION_ID() AS backend, SLEEP(0.01) FROM pool_employees WHERE id = ?", i).Scan(&name, &backend, &slept))
			mutex.Lock()
			burstBackends[backend] = true
			mutex.Unlock()
		}()
	}
	group.Wait()
	must(small.Close())
	check(len(burstBackends) <= 5, fmt.Sprintf("as 50 responderam e o servidor atendeu com no máximo 5 conexões (%d)", len(burstBackends)))
}
