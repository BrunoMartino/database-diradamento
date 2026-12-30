// Transação no pool · MySQL · Go (database/sql)
//
// Consulta avulsa (db.Exec, db.QueryRow) roda em qualquer conexão do pool que
// o *sql.DB é. Transação precisa da mesma conexão do início ao fim. Prova três
// coisas:
//   1. BEGIN, UPDATE e ROLLBACK enviados como consultas avulsas caem em
//      conexões diferentes: o UPDATE fica fora da transação e o ROLLBACK não
//      o desfaz.
//   2. A forma certa: db.BeginTx entrega uma transação presa a uma conexão, e
//      o defer tx.Rollback faz o papel do finally.
//   3. O vazamento: conexão que não é devolvida seca o pool. O database/sql
//      não tem tempo de espera próprio: quem limita é o context. Com prazo, o
//      próximo pedido falha; sem prazo, fica na fila.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/mysql/go/main.go

package main

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"slices"
	"sync"
	"time"

	_ "github.com/go-sql-driver/mysql"
)

var (
	ctx   = context.Background()
	admin *sql.DB // conexão de conferência, fora do pool: enxerga só o que foi confirmado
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

func balances() string {
	var all string
	must(admin.QueryRow("SELECT GROUP_CONCAT(balance ORDER BY id SEPARATOR ', ') FROM pool_accounts").Scan(&all))
	return all
}

// A conexão que executou a última escrita em cada conta fica gravada na linha.
func touchedBy(id int) int {
	var backend int
	must(admin.QueryRow("SELECT touched_by FROM pool_accounts WHERE id = ?", id).Scan(&backend))
	return backend
}

// Conexões (fora a de conferência) com uma transação aberta, segundo o servidor.
func openTransactions() []int {
	rows, err := admin.Query(`SELECT t.PROCESSLIST_ID FROM performance_schema.events_transactions_current e
	                            JOIN performance_schema.threads t USING (THREAD_ID)
	                           WHERE e.STATE = 'ACTIVE' AND t.PROCESSLIST_ID <> CONNECTION_ID()`)
	must(err)
	defer rows.Close()
	var backends []int
	for rows.Next() {
		var backend int
		must(rows.Scan(&backend))
		backends = append(backends, backend)
	}
	return backends
}

func reset() {
	for _, statement := range []string{
		"DROP TABLE IF EXISTS pool_accounts",
		"CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL, touched_by bigint)",
		"INSERT INTO pool_accounts (id, balance) VALUES (1, 100), (2, 100), (3, 100)",
	} {
		_, err := admin.Exec(statement)
		must(err)
	}
}

// Pool de no máximo maxOpen conexões.
func open(dsn string, maxOpen int) *sql.DB {
	db, err := sql.Open("mysql", dsn)
	must(err)
	db.SetMaxOpenConns(maxOpen)
	return db
}

func transfer(db *sql.DB, from, to, amount int) error {
	tx, err := db.BeginTx(ctx, nil) // pega uma conexão só para esta transação
	if err != nil {
		return err
	}
	defer tx.Rollback() // sem isto, o pool seca; depois do Commit não faz nada

	if _, err := tx.Exec("UPDATE pool_accounts SET balance = balance - ?, touched_by = CONNECTION_ID() WHERE id = ?", amount, from); err != nil {
		return err
	}
	credit, err := tx.Exec("UPDATE pool_accounts SET balance = balance + ?, touched_by = CONNECTION_ID() WHERE id = ?", amount, to)
	if err != nil {
		return err
	}
	if affected, _ := credit.RowsAffected(); affected != 1 {
		return fmt.Errorf("conta %d não existe", to)
	}
	return tx.Commit()
}

func main() {
	dsn := fmt.Sprintf("root:lab@tcp(%s:%s)/lab?interpolateParams=true", env("MYSQL_HOST", "127.0.0.1"), env("MYSQL_PORT", "53306"))
	admin = open(dsn, 1)

	fmt.Println("Transação no pool · MySQL · Go (database/sql)")

	// -----------------------------------------------------------------------
	fmt.Println("\nErrado: BEGIN, UPDATE e ROLLBACK como consultas avulsas ao pool")
	reset()
	db := open(dsn, 2)

	_, err := db.Exec("BEGIN") // vai para a única conexão do pool, que volta a ele com a transação aberta
	must(err)
	beginBackend := openTransactions()[0]
	fmt.Printf("    BEGIN avulso: o servidor mostra a transação aberta na conexão %d\n", beginBackend)

	// Outra requisição da aplicação chega e ocupa essa conexão por 300 ms.
	other := make(chan int, 1)
	go func() {
		var backend, slept int
		must(db.QueryRow("SELECT CONNECTION_ID() AS backend, SLEEP(0.3)").Scan(&backend, &slept))
		other <- backend
	}()
	for db.Stats().InUse == 0 {
		time.Sleep(time.Millisecond) // espera a outra requisição pegar a conexão
	}
	_, err = db.Exec("UPDATE pool_accounts SET balance = balance - 100, touched_by = CONNECTION_ID() WHERE id = 1")
	must(err)
	_, err = db.Exec("ROLLBACK") // "desfaz" na conexão que estiver livre: a do UPDATE, que não tem transação
	must(err)
	updateBackend := touchedBy(1)
	fmt.Printf("    UPDATE avulso: rodou na conexão %d, porque a %d estava ocupada com outra requisição\n", updateBackend, <-other)

	check(updateBackend != beginBackend, fmt.Sprintf("o UPDATE rodou fora da transação, em outra conexão (%d ≠ %d)", updateBackend, beginBackend))
	check(balances() == "0, 100, 100", fmt.Sprintf("depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: %s)", balances()))
	check(
		slices.Contains(openTransactions(), beginBackend),
		fmt.Sprintf("a transação do BEGIN continua aberta numa conexão ociosa do pool (%d)", beginBackend),
	)

	// Quem pegar essa conexão herda a transação: duas escritas avulsas simultâneas
	// ocupam as duas conexões do pool, e a que cai na conexão suja nunca é confirmada.
	var group sync.WaitGroup
	for _, id := range []int{2, 3} {
		group.Add(1)
		go func() {
			defer group.Done()
			_, err := db.Exec("UPDATE pool_accounts SET balance = balance + 1 WHERE id = ? AND SLEEP(0.2) = 0", id)
			must(err)
		}()
	}
	group.Wait()
	must(db.Close()) // fecha as conexões: o servidor desfaz o que estava na transação pendurada
	after := balances()
	check(
		after == "0, 101, 100" || after == "0, 100, 101",
		fmt.Sprintf("de duas escritas avulsas seguintes, uma caiu na transação pendurada e se perdeu (saldos: %s)", after),
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nCerto: uma transação presa a uma conexão do início ao fim, devolvida no defer")
	reset()
	db = open(dsn, 2)

	err = transfer(db, 1, 999, 100)
	check(
		err != nil && err.Error() == "conta 999 não existe" && balances() == "100, 100, 100",
		fmt.Sprintf("transferência que falha no meio (%v): o ROLLBACK desfez o débito (saldos: %s)", err, balances()),
	)
	must(transfer(db, 1, 2, 100))
	check(
		touchedBy(1) == touchedBy(2) && balances() == "0, 200, 100",
		fmt.Sprintf("transferência que dá certo: os dois UPDATE na mesma conexão (%d) e saldos %s", touchedBy(1), balances()),
	)
	check(db.Stats().InUse == 0, fmt.Sprintf("nos dois casos a conexão voltou ao pool (em uso: %d)", db.Stats().InUse))
	must(db.Close())

	// -----------------------------------------------------------------------
	fmt.Println("\nVazamento: pool de 2, duas conexões pegas e nunca devolvidas")
	db = open(dsn, 2)
	var leaked [2]*sql.Conn
	for i := range leaked {
		leaked[i], err = db.Conn(ctx) // faltou o Close(), que é quem devolve
		must(err)
	}
	deadline, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	_, err = db.ExecContext(deadline, "SELECT 1")
	cancel()
	check(err != nil, fmt.Sprintf("com um context de 300 ms, o pedido seguinte falha depois de 300 ms: %v", err))
	for _, conn := range leaked {
		must(conn.Close())
	}
	must(db.Close())

	db = open(dsn, 2)
	for i := range leaked {
		leaked[i], err = db.Conn(ctx)
		must(err)
	}
	// Sem prazo no context, o pedido espera para sempre.
	answered := make(chan string, 1)
	go func() {
		var answer string
		must(db.QueryRow("SELECT 'atendido'").Scan(&answer))
		answered <- answer
	}()
	state := "na fila"
	select {
	case <-answered:
		state = "respondeu"
	case <-time.After(500 * time.Millisecond):
	}
	check(
		state == "na fila" && db.Stats().WaitCount == 1,
		fmt.Sprintf("sem prazo no context, o pedido seguinte continua na fila depois de 500 ms (na fila: %d)", db.Stats().WaitCount),
	)
	must(leaked[0].Close())
	check(<-answered == "atendido", "devolvida uma conexão, o pedido que estava na fila é atendido")
	must(leaked[1].Close())
	must(db.Close())
	must(admin.Close())
}
