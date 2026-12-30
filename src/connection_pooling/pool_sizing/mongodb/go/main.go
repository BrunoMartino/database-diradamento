// Dimensionar o pool · MongoDB · Go (mongo.Client: SetMaxPoolSize)
//
// Três medições sobre o tamanho do pool (o limite do servidor está em
// ../01_server_limits.js):
//   1. Os padrões reais do driver instalado.
//   2. Fila é feature: com o pool saturado, quem chega espera no cliente e o
//      servidor nunca executa mais operações que o maxPoolSize. O driver Go
//      não tem waitQueueTimeoutMS: o limite é o prazo do context da operação,
//      que cobre a espera na fila e a execução. Por isso só as duas últimas
//      requisições levam prazo: estourado na fila, ele vira um erro tratável.
//   3. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
//      100. O pool grande não atende mais consultas por segundo, só troca a
//      espera na fila do pool por espera dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mongodb/go/main.go

package main

import (
	"context"
	"crypto/md5"
	"errors"
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/event"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
	"go.mongodb.org/mongo-driver/v2/x/mongo/driver/topology"
)

const (
	app     = "pool_sizing"
	workers = 100 // requisições simultâneas na carga
	rounds  = 10  // consultas que cada uma faz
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

func connect(clientOptions *options.ClientOptions) *mongo.Client {
	client, err := mongo.Connect(clientOptions)
	must(err)
	return client
}

// Uma consulta que o $where com sleep segura por alguns milissegundos no servidor.
func slow(ctx context.Context, client *mongo.Client, id, milliseconds int) error {
	filter := bson.M{"_id": id, "$where": fmt.Sprintf("sleep(%d) || true", milliseconds)}
	return client.Database("lab").Collection("pool_load").FindOne(ctx, filter).Err()
}

// Uma rodada da carga: cada requisição conta os documentos com um filtro sem índice (1.000 lidos, só CPU).
func load(client *mongo.Client, rounds int) {
	rows := client.Database("lab").Collection("pool_load")
	var group sync.WaitGroup
	for range workers {
		group.Add(1)
		go func() {
			defer group.Done()
			for range rounds {
				_, err := rows.CountDocuments(ctx, bson.M{"payload": bson.Regex{Pattern: "abc"}})
				must(err)
			}
		}()
	}
	group.Wait()
}

func milliseconds(total time.Duration, queries int64) string {
	return fmt.Sprintf("%.1f ms", float64(total.Microseconds())/1000/float64(queries))
}

func main() {
	url := env("MONGO_URL", "mongodb://localhost:57017/?directConnection=true")
	admin := connect(options.Client().ApplyURI(url))
	rows := admin.Database("lab").Collection("pool_load")
	must(rows.Drop(ctx))
	documents := make([]bson.M, 1000)
	for i := range documents {
		documents[i] = bson.M{"_id": i + 1, "payload": fmt.Sprintf("%x", md5.Sum(fmt.Append(nil, i+1)))}
	}
	_, err := rows.InsertMany(ctx, documents)
	must(err)

	fmt.Println("Dimensionar o pool · MongoDB · Go (mongo.Client: SetMaxPoolSize)")

	// -----------------------------------------------------------------------
	fmt.Println("\nPadrões do driver (lidos do evento ConnectionPoolCreated; maxConnecting medido com 20 consultas simultâneas)")
	// Um cliente sem opção nenhuma de pool. O driver publica as opções com que
	// criou o pool, e os eventos mostram quantas conexões ele abre ao mesmo tempo.
	var defaults event.MonitorPoolOptions
	var mutex sync.Mutex
	connecting, peak := 0, 0
	unset := options.Client().ApplyURI(url)
	client := connect(unset.SetPoolMonitor(&event.PoolMonitor{Event: func(pool *event.PoolEvent) {
		mutex.Lock()
		defer mutex.Unlock()
		switch pool.Type {
		case event.ConnectionPoolCreated:
			defaults = *pool.PoolOptions
		case event.ConnectionCreated:
			connecting++
			peak = max(peak, connecting)
		case event.ConnectionReady:
			connecting--
		}
	}}))
	var group sync.WaitGroup
	for i := range 20 {
		group.Add(1)
		go func() {
			defer group.Done()
			must(slow(ctx, client, i+1, 100))
		}()
	}
	group.Wait()
	must(client.Disconnect(ctx))
	fmt.Printf("    maxPoolSize          %d\n", defaults.MaxPoolSize)
	fmt.Printf("    minPoolSize          %d\n", defaults.MinPoolSize)
	idle := "não definido: conexão ociosa nunca é fechada"
	if unset.MaxConnIdleTime != nil {
		idle = unset.MaxConnIdleTime.String()
	}
	fmt.Printf("    maxConnIdleTime      %s\n", idle)
	fmt.Printf("    maxConnecting        %d\n", peak)
	check(
		defaults.MaxPoolSize == 100 && defaults.MinPoolSize == 0 && unset.MaxConnIdleTime == nil && peak == 2,
		"até 100 conexões, conexão ociosa nunca é fechada, 2 conexões abrindo por vez; a espera por uma livre é limitada pelo context, não pelo pool",
	)

	// -----------------------------------------------------------------------
	fmt.Println("\nFila é feature: 6 requisições de 300 ms num cliente com maxPoolSize 2; as 2 últimas com context de 400 ms")
	var asked atomic.Int64 // pedidos de conexão feitos ao pool
	client = connect(options.Client().ApplyURI(url).SetAppName(app).SetMaxPoolSize(2).
		SetPoolMonitor(&event.PoolMonitor{Event: func(pool *event.PoolEvent) {
			if pool.Type == event.ConnectionCheckOutStarted {
				asked.Add(1)
			}
		}}))
	outcomes := make(chan error, 6)
	for i := range 4 { // sem prazo: esperam o quanto for preciso
		go func() { outcomes <- slow(ctx, client, i+1, 300) }()
	}
	for asked.Load() < 4 {
		time.Sleep(time.Millisecond) // as 4 primeiras já estão na frente da fila
	}
	for i := range 2 {
		go func() {
			deadline, cancel := context.WithTimeout(ctx, 400*time.Millisecond) // vale para a fila e para a execução
			defer cancel()
			outcomes <- slow(deadline, client, i+5, 300)
		}()
	}
	seen := 0
	for range 10 { // durante a primeira leva, de 25 em 25 ms
		time.Sleep(25 * time.Millisecond)
		cursor, err := admin.Database("admin").Aggregate(ctx, mongo.Pipeline{
			{{Key: "$currentOp", Value: bson.M{"allUsers": true}}},
			{{Key: "$match", Value: bson.M{"appName": app, "active": true, "command.find": "pool_load"}}},
		})
		must(err)
		var running []bson.M
		must(cursor.All(ctx, &running))
		seen = max(seen, len(running))
	}
	served, refused, example := 0, 0, "nenhum erro"
	for range 6 {
		var inQueue topology.WaitQueueTimeoutError
		if err := <-outcomes; err == nil {
			served++
		} else if errors.As(err, &inQueue) {
			refused, example = refused+1, err.Error()
		} else {
			must(err)
		}
	}
	must(client.Disconnect(ctx))
	check(seen == 2, fmt.Sprintf("com 6 requisições em andamento, o servidor executa %d consultas desta aplicação: as outras esperam no cliente", seen))
	check(
		served == 4 && refused == 2,
		fmt.Sprintf("%d atendidas; %d desistiram depois de 400 ms na fila, com um erro que a aplicação trata: %s", served, refused, example),
	)

	// -----------------------------------------------------------------------
	fmt.Printf("\nMais conexão não é mais desempenho: %d requisições simultâneas, %d consultas por tamanho de pool\n", workers, workers*rounds)
	fmt.Println("    pool   consultas/s   espera média no pool   tempo médio no banco")

	var answered int64
	withinLimit := true
	for _, size := range []uint64{1, 2, 5, 10, 20, 50, 100} {
		// O driver informa quanto cada operação esperou por uma conexão e quanto o comando levou.
		var waited, inDatabase, commands, opened atomic.Int64
		client := connect(options.Client().ApplyURI(url).SetAppName(app).SetMaxPoolSize(size).
			SetPoolMonitor(&event.PoolMonitor{Event: func(pool *event.PoolEvent) {
				switch pool.Type {
				case event.ConnectionCheckedOut:
					waited.Add(int64(pool.Duration))
				case event.ConnectionCreated:
					opened.Add(1)
				}
			}}).
			SetMonitor(&event.CommandMonitor{Succeeded: func(_ context.Context, succeeded *event.CommandSucceededEvent) {
				inDatabase.Add(int64(succeeded.Duration))
				commands.Add(1)
			}}))
		load(client, 2) // aquecimento: abre as conexões, fora da medição
		waited.Store(0)
		inDatabase.Store(0)
		commands.Store(0)
		start := time.Now()
		load(client, rounds)
		seconds := time.Since(start).Seconds()
		queries := commands.Load()
		answered += queries
		withinLimit = withinLimit && opened.Load() <= int64(size)
		fmt.Printf("    %4d%14.0f%23s%22s\n", size, float64(queries)/seconds,
			milliseconds(time.Duration(waited.Load()), queries), milliseconds(time.Duration(inDatabase.Load()), queries))
		must(client.Disconnect(ctx))
	}
	check(answered == 7*workers*rounds && withinLimit, fmt.Sprintf("as %d consultas responderam e nenhum pool passou do seu maxPoolSize", answered))
	must(admin.Disconnect(ctx))
}
