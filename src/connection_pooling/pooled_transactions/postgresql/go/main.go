// Transação no pool · PostgreSQL · Go (pgxpool)
//
// Consulta avulsa (pool.Exec, pool.QueryRow) roda em qualquer conexão do pool.
// Transação precisa da mesma conexão do início ao fim. Prova três coisas:
//   1. BEGIN, UPDATE e ROLLBACK enviados como consultas avulsas caem em
//      conexões diferentes: o UPDATE fica fora da transação e o ROLLBACK não
//      o desfaz. O pgxpool fecha a conexão que volta com transação aberta, de
//      modo que nem a conexão do BEGIN sobrevive.
//   2. A forma certa: pool.Begin entrega uma transação presa a uma conexão, e
//      o defer tx.Rollback faz o papel do finally.
//   3. O vazamento: conexão que não é devolvida seca o pool. O pgxpool não tem
//      tempo de espera próprio: quem limita é o context. Com prazo, o próximo
//      pedido falha; sem prazo, fica esperando.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/postgresql/go/main.go

package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

const app = "pooled_transactions"

var (
	ctx   = context.Background()
	admin *pgx.Conn // conexão de conferência, fora do pool: enxerga só o que foi confirmado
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
	must(admin.QueryRow(ctx, "SELECT string_agg(balance::text, ', ' ORDER BY id) FROM pool_accounts").Scan(&all))
	return all
}

// Conexões desta aplicação paradas com uma transação aberta.
func openTransactions() (n int) {
	must(admin.QueryRow(ctx, "SELECT count(*) FROM pg_stat_activity WHERE application_name = $1 AND state = 'idle in transaction'", app).Scan(&n))
	return n
}

// O servidor ainda tem a conexão com esse pid?
func alive(backend uint32) (found bool) {
	must(admin.QueryRow(ctx, "SELECT EXISTS (SELECT FROM pg_stat_activity WHERE pid = $1)", backend).Scan(&found))
	return found
}

func reset() {
	for _, sql := range []string{
		"DROP TABLE IF EXISTS pool_accounts",
		"CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL)",
		"INSERT INTO pool_accounts VALUES (1, 100), (2, 100), (3, 100)",
	} {
		_, err := admin.Exec(ctx, sql)
		must(err)
	}
}

// Pool de 2 conexões. Se handed não for nil, anota nele a conexão do servidor
// que o pool entregou a cada pedido, na ordem.
func newPool(url string, handed *[]uint32) *pgxpool.Pool {
	config, err := pgxpool.ParseConfig(url)
	must(err)
	config.MaxConns = 2
	config.ConnConfig.RuntimeParams["application_name"] = app
	var mutex sync.Mutex
	config.PrepareConn = func(_ context.Context, conn *pgx.Conn) (bool, error) {
		if handed != nil {
			mutex.Lock()
			*handed = append(*handed, conn.PgConn().PID())
			mutex.Unlock()
		}
		return true, nil
	}
	pool, err := pgxpool.NewWithConfig(ctx, config)
	must(err)
	return pool
}

// Transfere e devolve as conexões do servidor que executaram cada comando.
func transfer(pool *pgxpool.Pool, from, to, amount int) ([]int, error) {
	tx, err := pool.Begin(ctx) // pega uma conexão só para esta transação
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx) // sem isto, o pool seca; depois do Commit não faz nada

	var debit, credit int
	if err := tx.QueryRow(ctx, "UPDATE pool_accounts SET balance = balance - $1 WHERE id = $2 RETURNING pg_backend_pid()", amount, from).Scan(&debit); err != nil {
		return nil, err
	}
	err = tx.QueryRow(ctx, "UPDATE pool_accounts SET balance = balance + $1 WHERE id = $2 RETURNING pg_backend_pid()", amount, to).Scan(&credit)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, fmt.Errorf("conta %d não existe", to)
	} else if err != nil {
		return nil, err
	}
	return []int{debit, credit}, tx.Commit(ctx)
}

func main() {
	// sslmode=disable: o servidor do laboratório não tem TLS.
	url := fmt.Sprintf("postgres://lab:lab@%s:%s/lab?sslmode=disable", env("PG_HOST", "localhost"), env("PG_PORT", "55432"))
	var err error
	admin, err = pgx.Connect(ctx, url)
	must(err)

	fmt.Println("Transação no pool · PostgreSQL · Go (pgxpool)")

	// -----------------------------------------------------------------------
	fmt.Println("\nErrado: BEGIN, UPDATE e ROLLBACK como consultas avulsas ao pool")
	reset()
	var handed []uint32
	pool := newPool(url, &handed)

	_, err = pool.Exec(ctx, "BEGIN") // vai para uma conexão do pool, que é devolvida com a transação aberta
	must(err)
	beginBackend := handed[0]
	for i := 0; i < 100 && alive(beginBackend); i++ {
		time.Sleep(20 * time.Millisecond) // o pgxpool fecha a conexão em segundo plano
	}
	fmt.Printf("    BEGIN avulso: rodou na conexão %d, que o pgxpool fechou ao recebê-la de volta com a transação aberta\n", beginBackend)

	var updateBackend uint32
	must(pool.QueryRow(ctx, "UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1 RETURNING pg_backend_pid()").Scan(&updateBackend))
	_, err = pool.Exec(ctx, "ROLLBACK") // "desfaz" numa conexão que não tem transação aberta
	must(err)
	fmt.Printf("    UPDATE avulso: rodou na conexão %d, aberta para ele porque a %d não existe mais\n", updateBackend, beginBackend)

	check(updateBackend != beginBackend, fmt.Sprintf("o UPDATE rodou fora da transação, em outra conexão (%d ≠ %d)", updateBackend, beginBackend))
	check(balances() == "0, 100, 100", fmt.Sprintf("depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: %s)", balances()))
	check(
		!alive(beginBackend) && openTransactions() == 0,
		fmt.Sprintf("a conexão do BEGIN não voltou ao pool: o servidor não a mostra mais e não há transação pendurada (idle in transaction: %d)", openTransactions()),
	)

	// Sem transação pendurada, as escritas avulsas seguintes não têm onde se perder.
	var group sync.WaitGroup
	for _, id := range []int{2, 3} {
		group.Add(1)
		go func() {
			defer group.Done()
			_, err := pool.Exec(ctx, "UPDATE pool_accounts SET balance = balance + 1 WHERE id = $1 RETURNING pg_sleep(0.05)", id)
			must(err)
		}()
	}
	group.Wait()
	pool.Close()
	check(balances() == "0, 101, 101", fmt.Sprintf("duas escritas avulsas seguintes foram confirmadas, nenhuma se perdeu (saldos: %s)", balances()))

	// -----------------------------------------------------------------------
	fmt.Println("\nCerto: uma transação presa a uma conexão do início ao fim, devolvida no defer")
	reset()
	pool = newPool(url, nil)

	_, err = transfer(pool, 1, 999, 100)
	check(
		err != nil && err.Error() == "conta 999 não existe" && balances() == "100, 100, 100",
		fmt.Sprintf("transferência que falha no meio (%v): o ROLLBACK desfez o débito (saldos: %s)", err, balances()),
	)
	backends, err := transfer(pool, 1, 2, 100)
	must(err)
	check(
		backends[0] == backends[1] && balances() == "0, 200, 100",
		fmt.Sprintf("transferência que dá certo: os dois UPDATE na mesma conexão (%d) e saldos %s", backends[0], balances()),
	)
	check(pool.Stat().AcquiredConns() == 0, fmt.Sprintf("nos dois casos a conexão voltou ao pool (em uso: %d)", pool.Stat().AcquiredConns()))
	pool.Close()

	// -----------------------------------------------------------------------
	fmt.Println("\nVazamento: pool de 2, duas conexões pegas e nunca devolvidas")
	pool = newPool(url, nil)
	var leaked [2]*pgxpool.Conn
	for i := range leaked {
		leaked[i], err = pool.Acquire(ctx) // faltou o Release()
		must(err)
	}
	deadline, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	_, err = pool.Exec(deadline, "SELECT 1")
	cancel()
	check(err != nil, fmt.Sprintf("com um context de 300 ms, o pedido seguinte falha depois de 300 ms: %v", err))

	// Sem prazo no context, o pedido espera para sempre.
	answered := make(chan string, 1)
	go func() {
		var answer string
		must(pool.QueryRow(ctx, "SELECT 'atendido'").Scan(&answer))
		answered <- answer
	}()
	state := "na fila"
	select {
	case <-answered:
		state = "respondeu"
	case <-time.After(500 * time.Millisecond):
	}
	stat := pool.Stat()
	check(
		state == "na fila" && stat.AcquiredConns() == stat.MaxConns(),
		fmt.Sprintf("sem prazo no context, o pedido seguinte continua na fila depois de 500 ms (em uso: %d de %d)", stat.AcquiredConns(), stat.MaxConns()),
	)
	leaked[0].Release()
	check(<-answered == "atendido", "devolvida uma conexão, o pedido que estava na fila é atendido")
	leaked[1].Release()
	pool.Close()
	must(admin.Close(ctx))
}
