// Transação no pool · MongoDB · Go (mongo.Client + mongo.Session)
//
// No MongoDB a transação não é amarrada a uma conexão do pool, e sim a uma
// sessão. No driver Go a sessão viaja no context: toda operação que faz parte
// da transação precisa receber o context da sessão. Prova três coisas:
//   1. Operação enviada com o context comum roda fora da transação: o abort
//      não a desfaz.
//   2. A forma certa: o context da sessão em todas as operações, e a sessão
//      encerrada no defer. As operações de uma transação podem até passar por
//      conexões diferentes do pool.
//   3. Sessão esquecida com transação aberta não seca o pool, mas deixa a
//      transação aberta no servidor, prendendo os documentos que ela tocou.
//
// Rodar: tools/run src/connection_pooling/pooled_transactions/mongodb/go/main.go

package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/event"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
)

type account struct {
	ID      int `bson:"_id"`
	Balance int `bson:"balance"`
}

var (
	ctx       = context.Background()
	committed *mongo.Collection // cliente de conferência, separado do cliente da aplicação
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
	cursor, err := committed.Find(ctx, bson.M{}, options.Find().SetSort(bson.M{"_id": 1}))
	must(err)
	var accounts []account
	must(cursor.All(ctx, &accounts))
	all := make([]string, len(accounts))
	for i, account := range accounts {
		all[i] = fmt.Sprint(account.Balance)
	}
	return strings.Join(all, ", ")
}

func openTransactions() int64 {
	var status struct {
		Transactions struct {
			CurrentOpen int64 `bson:"currentOpen"`
		} `bson:"transactions"`
	}
	must(committed.Database().Client().Database("admin").RunCommand(ctx, bson.D{{Key: "serverStatus", Value: 1}}).Decode(&status))
	return status.Transactions.CurrentOpen
}

func reset() {
	must(committed.Drop(ctx))
	_, err := committed.InsertMany(ctx, []account{{1, 100}, {2, 100}, {3, 100}})
	must(err)
}

func inc(amount int) bson.M {
	return bson.M{"$inc": bson.M{"balance": amount}}
}

// O que a aplicação enxerga de um erro: o prazo do context estourado, ou o
// "CodeName (código)" que o servidor devolveu.
func describe(err error) string {
	var command mongo.CommandError
	switch {
	case err == nil:
		return "gravou"
	case errors.Is(err, context.DeadlineExceeded):
		// Com prazo no context o driver também manda maxTimeMS ao servidor: chega
		// primeiro ou o MaxTimeMSExpired (50) dele ou o estouro do lado do cliente.
		return context.DeadlineExceeded.Error()
	case errors.As(err, &command):
		return fmt.Sprintf("%s (%d)", command.Name, command.Code)
	}
	return err.Error()
}

func transfer(accounts *mongo.Collection, from, to, amount int) error {
	session, err := accounts.Database().Client().StartSession()
	if err != nil {
		return err
	}
	defer session.EndSession(ctx) // sem isto, a sessão e a transação ficam abertas no servidor

	// WithTransaction confirma no fim, aborta se a função devolver erro e repete em erro transitório
	_, err = session.WithTransaction(ctx, func(ctx context.Context) (any, error) {
		if _, err := accounts.UpdateOne(ctx, bson.M{"_id": from}, inc(-amount)); err != nil {
			return nil, err
		}
		credit, err := accounts.UpdateOne(ctx, bson.M{"_id": to}, inc(amount))
		if err != nil {
			return nil, err
		}
		if credit.MatchedCount != 1 {
			return nil, fmt.Errorf("conta %d não existe", to)
		}
		return nil, nil
	})
	return err
}

func main() {
	url := env("MONGO_URL", "mongodb://localhost:57017/?directConnection=true")
	admin, err := mongo.Connect(options.Client().ApplyURI(url))
	must(err)
	committed = admin.Database("lab").Collection("pool_accounts")

	// A aplicação: um cliente com pool de 2, que anota a conexão do servidor de
	// cada update e avisa quando um find começa.
	var mutex sync.Mutex
	var updateConnections []int64
	findStarted := make(chan bool, 1)
	monitor := &event.CommandMonitor{Started: func(_ context.Context, started *event.CommandStartedEvent) {
		switch started.CommandName {
		case "update":
			mutex.Lock()
			updateConnections = append(updateConnections, *started.ServerConnectionID)
			mutex.Unlock()
		case "find":
			select {
			case findStarted <- true:
			default:
			}
		}
	}}
	client, err := mongo.Connect(options.Client().ApplyURI(url).SetMaxPoolSize(2).SetMonitor(monitor))
	must(err)
	accounts := client.Database("lab").Collection("pool_accounts")

	fmt.Println("Transação no pool · MongoDB · Go (mongo.Client + mongo.Session)")

	// -----------------------------------------------------------------------
	fmt.Println("\nErrado: uma operação sem a sessão no meio da transação")
	reset()
	func() {
		session, err := client.StartSession()
		must(err)
		defer session.EndSession(ctx)
		inSession := mongo.NewSessionContext(ctx, session)
		must(session.StartTransaction())
		_, err = accounts.UpdateOne(ctx, bson.M{"_id": 1}, inc(-100)) // context comum, sem a sessão: roda fora da transação
		must(err)
		_, err = accounts.UpdateOne(inSession, bson.M{"_id": 2}, inc(100))
		must(err)
		must(session.AbortTransaction(ctx)) // a aplicação desiste da transferência
	}()
	check(
		balances() == "0, 100, 100",
		fmt.Sprintf("depois do abort a conta 1 ficou com saldo 0, não 100: o débito sem a sessão não foi desfeito (saldos: %s)", balances()),
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nCerto: a mesma sessão em todas as operações, encerrada no defer")
	reset()

	err = transfer(accounts, 1, 999, 100)
	check(
		err != nil && err.Error() == "conta 999 não existe" && balances() == "100, 100, 100",
		fmt.Sprintf("transferência que falha no meio (%v): o abort desfez o débito (saldos: %s)", err, balances()),
	)
	must(transfer(accounts, 1, 2, 100))
	check(balances() == "0, 200, 100", fmt.Sprintf("transferência que dá certo: saldos %s", balances()))

	// A transação pertence à sessão, não à conexão: entre os dois updates, outra
	// requisição ocupa a conexão que atendeu o primeiro.
	reset()
	updateConnections = nil
	func() {
		session, err := client.StartSession()
		must(err)
		defer session.EndSession(ctx)
		inSession := mongo.NewSessionContext(ctx, session)
		must(session.StartTransaction())
		_, err = accounts.UpdateOne(inSession, bson.M{"_id": 1}, inc(-100))
		must(err)
		other := make(chan error, 1)
		select {
		case <-findStarted: // descarta avisos de consultas anteriores
		default:
		}
		go func() { // segura a conexão por 300 ms
			other <- accounts.FindOne(ctx, bson.M{"_id": 3, "$where": "sleep(300) || true"}).Err()
		}()
		<-findStarted // a outra requisição já está com a conexão
		_, err = accounts.UpdateOne(inSession, bson.M{"_id": 2}, inc(100))
		must(err)
		must(session.CommitTransaction(ctx))
		must(<-other)
	}()
	debit, credit := updateConnections[0], updateConnections[len(updateConnections)-1]
	check(
		len(updateConnections) == 2 && debit != credit && balances() == "0, 200, 100",
		fmt.Sprintf("os dois updates da transação passaram por conexões diferentes (%d e %d) e ela valeu inteira (saldos: %s)", debit, credit, balances()),
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nSessão esquecida: 3 transações abertas e nunca encerradas, num cliente com maxPoolSize 2")
	reset()
	openBefore := openTransactions()
	var forgotten []*mongo.Session
	for _, id := range []int{1, 2, 3} {
		session, err := client.StartSession() // faltou o EndSession()
		must(err)
		must(session.StartTransaction())
		_, err = accounts.UpdateOne(mongo.NewSessionContext(ctx, session), bson.M{"_id": id}, inc(-1))
		must(err)
		forgotten = append(forgotten, session)
	}
	var first account
	must(accounts.FindOne(ctx, bson.M{"_id": 1}).Decode(&first))
	check(first.Balance == 100, "o pool não secou: uma consulta nova responde, porque sessão não segura conexão")
	open := openTransactions() - openBefore
	check(open == 3, fmt.Sprintf("o servidor ficou com 3 transações abertas (transactions.currentOpen: +%d)", open))

	deadline, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	_, err = accounts.UpdateOne(deadline, bson.M{"_id": 1}, inc(1))
	cancel()
	check(
		errors.Is(err, context.DeadlineExceeded),
		fmt.Sprintf("uma escrita comum num documento preso por elas fica esperando; com um context de 300 ms desiste: %s", describe(err)),
	)

	session, err := client.StartSession()
	must(err)
	must(session.StartTransaction())
	_, err = accounts.UpdateOne(mongo.NewSessionContext(ctx, session), bson.M{"_id": 1}, inc(1))
	session.EndSession(ctx)
	check(describe(err) == "WriteConflict (112)", fmt.Sprintf("outra transação no mesmo documento falha na hora: %s", describe(err)))

	for _, session := range forgotten {
		session.EndSession(ctx) // o que o defer teria feito: aborta a transação aberta
	}
	open = openTransactions() - openBefore
	check(
		open == 0 && balances() == "100, 100, 100",
		fmt.Sprintf("encerradas as sessões, o servidor volta a 0 transações abertas e nada do que elas fizeram vale (saldos: %s)", balances()),
	)
	must(client.Disconnect(ctx))
	must(admin.Disconnect(ctx))
}
