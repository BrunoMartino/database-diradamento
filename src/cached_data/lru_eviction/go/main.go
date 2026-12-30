// Expulsão por recência (LRU) · Go
//
// Prova, nesta ordem:
//  1. a política LRU em poucas linhas (capacidade 4): sai o item usado há
//     mais tempo, não o que entrou primeiro;
//  2. Redis com a política padrão (noeviction): memória cheia é erro OOM na
//     escrita, e nenhuma chave sai;
//  3. Redis com allkeys-lru: as chaves lidas por último sobrevivem e as frias
//     saem, mas a escolha é aproximada (por amostragem), não exata;
//  4. o mesmo com maxmemory-samples 10: a aproximação melhora;
//  5. allkeys-lru com tudo gravado e lido dentro do mesmo segundo: o Redis não
//     distingue quem foi usado por último;
//  6. allkeys-random: ter sido lida não protege ninguém;
//  7. volatile-lru sem nenhuma chave com TTL: volta o erro OOM.
//
// ATENÇÃO: o programa troca maxmemory, maxmemory-policy e maxmemory-samples do
// servidor inteiro e restaura os valores originais no fim, mesmo em erro. Rode
// só no Redis descartável do docker-compose: allkeys-lru expulsa chaves de
// qualquer prefixo, não só as deste exemplo.
//
// Linhas com "~" trazem números que mudam a cada execução.
//
// Rodar: tools/run src/cached_data/lru_eviction/go/main.go
package main

import (
	"container/list"
	"context"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/redis/go-redis/v9"
)

const (
	prefix = "lru_eviction:"
	hot    = 300
	old    = 600
	mid    = 600
	fresh  = 600                     // o grupo "new"
	pause  = 1200 * time.Millisecond // o relógio de recência do Redis conta em segundos
)

var (
	value  = strings.Repeat("x", 1024) // 1 KiB por chave
	failed = false
	ctx    = context.Background()
	rdb    *redis.Client
)

func check(ok bool, message string) {
	mark := "✔"
	if !ok {
		mark, failed = "✘", true
	}
	fmt.Printf("    %s %s\n", mark, message)
}

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

// LRUCache é um LRU em memória: a lista vai do mais recente (frente) ao
// menos recente (fim), e o mapa aponta cada chave para o seu nó.
type LRUCache struct {
	capacity int
	order    *list.List
	items    map[string]*list.Element
}

type entry struct{ key, value string }

func NewLRUCache(capacity int) *LRUCache {
	return &LRUCache{capacity: capacity, order: list.New(), items: map[string]*list.Element{}}
}

func (c *LRUCache) Get(key string) (string, bool) {
	node, ok := c.items[key]
	if !ok {
		return "", false
	}
	c.order.MoveToFront(node) // usar é virar o mais recente
	return node.Value.(entry).value, true
}

// Put guarda o item e devolve a chave expulsa, se houve.
func (c *LRUCache) Put(key, value string) string {
	evicted := ""
	if node, ok := c.items[key]; ok {
		c.order.Remove(node)
	} else if c.order.Len() >= c.capacity {
		last := c.order.Back() // sai o menos recente
		evicted = last.Value.(entry).key
		c.order.Remove(last)
		delete(c.items, evicted)
	}
	c.items[key] = c.order.PushFront(entry{key, value})
	return evicted
}

func (c *LRUCache) Order() string {
	keys := []string{}
	for node := c.order.Front(); node != nil; node = node.Next() {
		keys = append(keys, node.Value.(entry).key)
	}
	return strings.Join(keys, " ") // do mais recente ao menos recente
}

func inMemory() {
	fmt.Println("1. A política em memória: LRU com capacidade 4 (ordem: do mais recente ao menos recente)")
	cache := NewLRUCache(4)
	for _, key := range []string{"A", "B", "C", "D"} {
		cache.Put(key, strings.ToLower(key))
	}
	fmt.Printf("   put A, B, C, D    ordem: %s\n", cache.Order())
	for _, key := range []string{"C", "B", "A"} {
		cache.Get(key)
	}
	fmt.Printf("   get C, B, A       ordem: %s\n", cache.Order())
	first := cache.Put("E", "e")
	fmt.Printf("   put E             ordem: %s    expulso: %s\n", cache.Order(), first)
	cache.Get("B")
	second := cache.Put("F", "f")
	fmt.Printf("   get B; put F      ordem: %s    expulso: %s\n", cache.Order(), second)
	check(first == "D", "E entrou e D saiu: era o menos recente, embora tenha entrado depois de A, B e C")
	check(second == "C", "F entrou e C saiu: a leitura de B o salvou")
	check(cache.Order() == "F B E A", "ficaram F B E A")
	_, found := cache.Get("D")
	check(!found, "pedir D agora é miss")
}

func key(group string, i int) string { return fmt.Sprintf("%s%s:%d", prefix, group, i) }

func keysOf(group string, total int) []string {
	keys := make([]string, total)
	for i := range keys {
		keys[i] = key(group, i)
	}
	return keys
}

// ownKeys percorre o SCAN inteiro e devolve as chaves deste exemplo.
func ownKeys() []string {
	keys := []string{}
	iter := rdb.Scan(ctx, 0, prefix+"*", 1000).Iterator()
	for iter.Next(ctx) {
		keys = append(keys, iter.Val())
	}
	if err := iter.Err(); err != nil {
		panic(err)
	}
	return keys
}

func clear() {
	for _, name := range ownKeys() {
		must(rdb.Unlink(ctx, name).Result())
	}
}

func setting(name string) string { return must(rdb.ConfigGet(ctx, name).Result())[name] }

func configure(name string, v any) { must(rdb.ConfigSet(ctx, name, fmt.Sprint(v)).Result()) }

// info lê um campo numérico do INFO, que chega como texto "campo:valor".
func info(section, field string) int {
	for _, line := range strings.Split(must(rdb.Info(ctx, section).Result()), "\r\n") {
		if rest, ok := strings.CutPrefix(line, field+":"); ok {
			return must(strconv.Atoi(rest))
		}
	}
	panic("campo ausente no INFO: " + field)
}

func usedMemory() int  { return info("memory", "used_memory") }
func evictedKeys() int { return info("stats", "evicted_keys") }

func alive(group string, total int) int {
	return int(must(rdb.Exists(ctx, keysOf(group, total)...).Result()))
}

func start(policy string, samples int) {
	clear()
	configure("maxmemory", 0) // sem limite enquanto os dados são carregados
	configure("maxmemory-policy", policy)
	configure("maxmemory-samples", samples)
}

// fillUntilError põe o limite 1 MiB acima do uso atual e grava chaves sem
// TTL até o servidor recusar.
func fillUntilError(policy string) {
	start(policy, 5)
	before := evictedKeys()
	configure("maxmemory", usedMemory()+1024*1024)
	written, message := 0, ""
	for written < 5000 && message == "" {
		if err := rdb.Set(ctx, key("k", written), value, 0).Err(); err != nil {
			message = err.Error() // o go-redis devolve o texto da resposta de erro inteiro
		} else {
			written++
		}
	}
	fmt.Println("   maxmemory = memória em uso + 1 MiB; SET de 1 KiB, sem TTL, até falhar")
	fmt.Printf("   ~ escritas aceitas antes do erro: %d\n", written)
	fmt.Printf("   erro: %s\n", message)
	check(message == "OOM command not allowed when used memory > 'maxmemory'.", "a escrita foi recusada com o erro OOM")
	check(evictedKeys() == before && alive("k", written) == written, "nenhuma chave foi expulsa: todas as aceitas continuam lá")
	check(must(rdb.Get(ctx, key("k", 0)).Result()) == value, "a leitura continua funcionando com a memória cheia")
}

// load grava hot e old, depois mid, depois lê as hot. Devolve há quantos
// segundos cada grupo está sem uso.
func load(policy string, samples int, wait time.Duration) map[string]int {
	start(policy, samples)
	for i := 0; i < hot; i++ {
		must(rdb.Set(ctx, key("hot", i), value, 0).Result())
	}
	for i := 0; i < old; i++ {
		must(rdb.Set(ctx, key("old", i), value, 0).Result())
	}
	time.Sleep(wait)
	for i := 0; i < mid; i++ {
		must(rdb.Set(ctx, key("mid", i), value, 0).Result())
	}
	time.Sleep(wait)
	for i := 0; i < hot; i++ {
		must(rdb.Get(ctx, key("hot", i)).Result())
	}
	idle := map[string]int{}
	for _, group := range []string{"old", "mid", "hot"} {
		idle[group] = int(must(rdb.ObjectIdleTime(ctx, key(group, 0)).Result()).Seconds())
	}
	return idle
}

// survival carrega os três grupos, enche a memória e devolve quem sobrou
// (em %) e a ociosidade antes da pressão.
func survival(policy string, samples int, wait time.Duration) (pct, idle map[string]int) {
	idle = load(policy, samples, wait)
	// sem pausa, a carga tem de caber num segundo do relógio do Redis: repete até caber
	for try := 0; try < 20 && wait == 0 && idle["old"] != 0; try++ {
		idle = load(policy, samples, wait)
	}
	before := evictedKeys()
	configure("maxmemory", usedMemory()) // cheio: cada chave nova obriga outra a sair
	for i := 0; i < fresh; i++ {
		must(rdb.Set(ctx, key("new", i), value, 0).Result())
	}
	evicted := evictedKeys() - before
	left := map[string]int{"hot": alive("hot", hot), "mid": alive("mid", mid), "old": alive("old", old), "new": alive("new", fresh)}
	pct = map[string]int{"hot": left["hot"] * 100 / hot, "mid": left["mid"] * 100 / mid, "old": left["old"] * 100 / old, "new": left["new"] * 100 / fresh}
	rest := ""
	if wait > 0 {
		rest = "pausa; "
	}
	fmt.Printf("   grava %d hot e %d old; %sgrava %d mid; %slê as %d hot\n", hot, old, rest, mid, rest, hot)
	fmt.Printf("   ~ segundos sem uso (OBJECT IDLETIME): old %d, mid %d, hot %d\n", idle["old"], idle["mid"], idle["hot"])
	fmt.Printf("   maxmemory = memória em uso; entram %d chaves novas\n", fresh)
	fmt.Printf("   ~ expulsas pelo Redis: %d\n", evicted)
	fmt.Printf("   ~ sobreviveram: hot %d/%d (%d%%), mid %d/%d (%d%%), old %d/%d (%d%%), new %d/%d (%d%%)\n",
		left["hot"], hot, pct["hot"], left["mid"], mid, pct["mid"], left["old"], old, pct["old"], left["new"], fresh, pct["new"])
	return pct, idle
}

func lru(samples int) map[string]int {
	pct, idle := survival("allkeys-lru", samples, pause)
	check(idle["old"] > idle["mid"] && idle["mid"] > idle["hot"], "antes da pressão: old está há mais tempo sem uso que mid, e mid que hot")
	check(pct["hot"] >= 95 && pct["new"] >= 95, "as lidas por último (hot) e as recém-gravadas (new) sobrevivem: 95% ou mais")
	check(pct["mid"]-pct["old"] >= 20, "entre as nunca lidas, as mais antigas (old) saem bem mais que as mid")
	check(0 < pct["old"] && pct["mid"] < 100, "é aproximado: um LRU exato teria tirado todas as old antes da primeira mid")
	return pct
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

func redisPart(original map[string]string) {
	defer func() { // restaura mesmo se algo abaixo entrar em pânico
		for name, v := range original {
			configure(name, v)
		}
		clear()
	}()

	fmt.Println("\n2. Redis sem expulsão: maxmemory-policy noeviction")
	fmt.Printf("   configuração encontrada: maxmemory %s, maxmemory-policy %s, maxmemory-samples %s\n",
		original["maxmemory"], original["maxmemory-policy"], original["maxmemory-samples"])
	fillUntilError("noeviction")

	fmt.Println("\n3. Redis com maxmemory-policy allkeys-lru (maxmemory-samples 5)")
	five := lru(5)

	fmt.Println("\n4. allkeys-lru com maxmemory-samples 10")
	ten := lru(10)
	check(ten["old"] < five["old"], "com 10 amostras sobram menos old do que com 5: mais perto do LRU exato")

	fmt.Println("\n5. allkeys-lru sem as pausas: tudo gravado e lido dentro do mesmo segundo")
	same, idle := survival("allkeys-lru", 5, 0)
	check(idle["old"] == 0, "os três grupos foram gravados e lidos no mesmo segundo do relógio do Redis")
	check(same["hot"] <= 90 && abs(same["hot"]-same["old"]) <= 15, "dentro do mesmo segundo a recência não conta: hot sai na mesma proporção que old")

	fmt.Println("\n6. Redis com maxmemory-policy allkeys-random")
	rnd, _ := survival("allkeys-random", 5, pause)
	check(rnd["hot"] <= 90 && abs(rnd["hot"]-rnd["old"]) <= 15, "ter sido lida não protege: hot e old sobrevivem na mesma proporção")

	fmt.Println("\n7. Redis com maxmemory-policy volatile-lru e nenhuma chave com TTL")
	fillUntilError("volatile-lru")
}

func env(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

func main() {
	rdb = redis.NewClient(&redis.Options{Addr: env("REDIS_HOST", "localhost") + ":" + env("REDIS_PORT", "56379")})
	defer rdb.Close()

	fmt.Println("Expulsão por recência (LRU)")
	fmt.Println()
	inMemory()

	original := map[string]string{}
	for _, name := range []string{"maxmemory", "maxmemory-policy", "maxmemory-samples"} {
		original[name] = setting(name)
	}
	redisPart(original)

	fmt.Println("\n8. Limpeza")
	restored := true
	for name, v := range original {
		restored = restored && setting(name) == v
	}
	check(restored, "configuração original do Redis restaurada")
	check(len(ownKeys()) == 0, "nenhuma chave "+prefix+"* ficou no servidor")
	if failed {
		os.Exit(1)
	}
}
