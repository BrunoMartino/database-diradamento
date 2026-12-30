// Pool × conexão nova · MongoDB · Go (um mongo.Client por consulta × um mongo.Client)
//
// No MongoDB o pool é o próprio mongo.Client. O "jeito antigo" é criar um
// cliente a cada requisição. Reproduz o experimento do tema: 1.000 consultas
// triviais criando e fechando um cliente a cada uma, e as mesmas 1.000 num
// cliente criado uma vez só. Cada comando informa o número da conexão do
// servidor que o atendeu (ServerConnectionID, o connectionId que o servidor
// devolve no hello): conta-se quantas conexões diferentes cada jeito usou. No
// fim, 50 consultas simultâneas num cliente com maxPoolSize 5.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mongodb/go/main.go

package main

import (
	"context"
	"fmt"
	"os"
	"sync"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/event"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
)

const queries = 1000

type employee struct {
	ID   int    `bson:"_id"`
	Name string `bson:"name"`
}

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

// Conexões do servidor que atenderam os find de um ou mais clientes.
type connections struct {
	mutex sync.Mutex
	seen  map[int64]bool
}

func (c *connections) count() int {
	c.mutex.Lock()
	defer c.mutex.Unlock()
	return len(c.seen)
}

// Cliente que anota em seen a conexão do servidor que atendeu cada find.
func connect(url string, seen *connections, maxPoolSize uint64) *mongo.Client {
	monitor := &event.CommandMonitor{Started: func(_ context.Context, started *event.CommandStartedEvent) {
		if started.CommandName == "find" && started.ServerConnectionID != nil {
			seen.mutex.Lock()
			seen.seen[*started.ServerConnectionID] = true
			seen.mutex.Unlock()
		}
	}}
	clientOptions := options.Client().ApplyURI(url).SetMonitor(monitor)
	if maxPoolSize > 0 {
		clientOptions.SetMaxPoolSize(maxPoolSize)
	}
	client, err := mongo.Connect(clientOptions)
	must(err)
	return client
}

func main() {
	ctx := context.Background()
	url := env("MONGO_URL", "mongodb://localhost:57017/?directConnection=true")

	admin, err := mongo.Connect(options.Client().ApplyURI(url))
	must(err)
	totalCreated := func() int64 {
		var status struct {
			Connections struct {
				TotalCreated int64 `bson:"totalCreated"`
			} `bson:"connections"`
		}
		must(admin.Database("admin").RunCommand(ctx, bson.D{{Key: "serverStatus", Value: 1}}).Decode(&status))
		return status.Connections.TotalCreated
	}
	employees := admin.Database("lab").Collection("pool_employees")
	must(employees.Drop(ctx))
	documents := make([]employee, 1000)
	for i := range documents {
		documents[i] = employee{ID: i + 1, Name: fmt.Sprintf("employee %d", i+1)}
	}
	_, err = employees.InsertMany(ctx, documents)
	must(err)

	fmt.Println("Pool × conexão nova · MongoDB · Go (um mongo.Client por consulta × um mongo.Client)")
	fmt.Printf("\n%d consultas, uma depois da outra\n", queries)
	row("jeito", "média por consulta", "conexões no servidor")

	var found employee

	// Jeito antigo: um cliente (um pool inteiro, com monitoramento) por consulta.
	oldConnections := &connections{seen: map[int64]bool{}}
	createdBefore := totalCreated()
	start := time.Now()
	for i := 1; i <= queries; i++ {
		client := connect(url, oldConnections, 0)
		must(client.Database("lab").Collection("pool_employees").FindOne(ctx, bson.M{"_id": i}).Decode(&found))
		must(client.Disconnect(ctx))
	}
	row("um cliente por consulta", mean(start), fmt.Sprint(oldConnections.count()))
	created := totalCreated() - createdBefore

	// Jeito com pool: UM mongo.Client, criado na subida da aplicação.
	poolConnections := &connections{seen: map[int64]bool{}}
	client := connect(url, poolConnections, 10)
	shared := client.Database("lab").Collection("pool_employees")
	start = time.Now()
	for i := 1; i <= queries; i++ {
		must(shared.FindOne(ctx, bson.M{"_id": i}).Decode(&found)) // pega uma conexão livre, executa e devolve
	}
	row("um cliente (maxPoolSize 10)", mean(start), fmt.Sprint(poolConnections.count()))
	must(client.Disconnect(ctx))

	check(oldConnections.count() == queries, fmt.Sprintf("um cliente por consulta: cada consulta foi atendida por uma conexão diferente (%d)", oldConnections.count()))
	check(created >= queries, fmt.Sprintf("um cliente por consulta: com as de monitoramento, o servidor aceitou %d conexões (connections.totalCreated)", created))
	check(poolConnections.count() <= 10, fmt.Sprintf("um cliente: as %d consultas reusaram conexões (%d, limite 10)", queries, poolConnections.count()))

	// O pool como porteiro: mais requisições simultâneas do que conexões. Cada
	// consulta roda numa goroutine; as que não acham conexão livre esperam.
	fmt.Println("\n50 consultas simultâneas num cliente com maxPoolSize 5")
	burstConnections := &connections{seen: map[int64]bool{}}
	small := connect(url, burstConnections, 5)
	var group sync.WaitGroup
	for i := 1; i <= 50; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			var found employee
			// $where com sleep segura cada consulta por 10 ms no servidor
			must(small.Database("lab").Collection("pool_employees").FindOne(ctx, bson.M{"_id": i, "$where": "sleep(10) || true"}).Decode(&found))
		}()
	}
	group.Wait()
	must(small.Disconnect(ctx))
	check(burstConnections.count() <= 5, fmt.Sprintf("as 50 responderam e o servidor atendeu com no máximo 5 conexões (%d)", burstConnections.count()))
	must(admin.Disconnect(ctx))
}
