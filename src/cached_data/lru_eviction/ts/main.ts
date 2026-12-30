/**
 * Expulsão por recência (LRU) · TypeScript
 *
 * Prova, nesta ordem:
 *   1. a política LRU em poucas linhas (capacidade 4): sai o item usado há
 *      mais tempo, não o que entrou primeiro;
 *   2. Redis com a política padrão (noeviction): memória cheia é erro OOM na
 *      escrita, e nenhuma chave sai;
 *   3. Redis com allkeys-lru: as chaves lidas por último sobrevivem e as frias
 *      saem, mas a escolha é aproximada (por amostragem), não exata;
 *   4. o mesmo com maxmemory-samples 10: a aproximação melhora;
 *   5. allkeys-lru com tudo gravado e lido dentro do mesmo segundo: o Redis não
 *      distingue quem foi usado por último;
 *   6. allkeys-random: ter sido lida não protege ninguém;
 *   7. volatile-lru sem nenhuma chave com TTL: volta o erro OOM.
 *
 * ATENÇÃO: o programa troca maxmemory, maxmemory-policy e maxmemory-samples do
 * servidor inteiro e restaura os valores originais no fim, mesmo em erro. Rode
 * só no Redis descartável do docker-compose: allkeys-lru expulsa chaves de
 * qualquer prefixo, não só as deste exemplo.
 *
 * Linhas com "~" trazem números que mudam a cada execução.
 *
 * Rodar: tools/run src/cached_data/lru_eviction/ts/main.ts
 */
import { createClient, ErrorReply } from "redis";

const PREFIX = "lru_eviction:";
const VALUE = "x".repeat(1024); // 1 KiB por chave
const HOT = 300, OLD = 600, MID = 600, NEW = 600;
const PAUSE_MS = 1200; // o relógio de recência do Redis conta em segundos

let failed = false;
function check(ok: boolean, message: string): void {
  failed = failed || !ok;
  console.log(`    ${ok ? "✔" : "✘"} ${message}`);
}

/** LRU em memória. O Map guarda a ordem de inserção: do menos recente ao mais recente. */
class LRUCache {
  private items = new Map<string, string>();
  constructor(private capacity: number) {}

  get(key: string): string | undefined {
    const value = this.items.get(key);
    if (value === undefined) return undefined;
    this.items.delete(key); // usar é virar o mais recente:
    this.items.set(key, value); // sai do lugar e volta para o fim
    return value;
  }

  /** Guarda o item e devolve a chave expulsa, se houve. */
  put(key: string, value: string): string | undefined {
    let evicted: string | undefined;
    if (this.items.has(key)) {
      this.items.delete(key);
    } else if (this.items.size >= this.capacity) {
      evicted = this.items.keys().next().value as string; // sai o menos recente
      this.items.delete(evicted);
    }
    this.items.set(key, value);
    return evicted;
  }

  order(): string {
    return [...this.items.keys()].reverse().join(" "); // do mais recente ao menos recente
  }
}

function inMemory(): void {
  console.log("1. A política em memória: LRU com capacidade 4 (ordem: do mais recente ao menos recente)");
  const cache = new LRUCache(4);
  for (const key of ["A", "B", "C", "D"]) cache.put(key, key.toLowerCase());
  console.log(`   put A, B, C, D    ordem: ${cache.order()}`);
  for (const key of ["C", "B", "A"]) cache.get(key);
  console.log(`   get C, B, A       ordem: ${cache.order()}`);
  const first = cache.put("E", "e");
  console.log(`   put E             ordem: ${cache.order()}    expulso: ${first}`);
  cache.get("B");
  const second = cache.put("F", "f");
  console.log(`   get B; put F      ordem: ${cache.order()}    expulso: ${second}`);
  check(first === "D", "E entrou e D saiu: era o menos recente, embora tenha entrado depois de A, B e C");
  check(second === "C", "F entrou e C saiu: a leitura de B o salvou");
  check(cache.order() === "F B E A", "ficaram F B E A");
  check(cache.get("D") === undefined, "pedir D agora é miss");
}

const redis = createClient({
  socket: { host: process.env.REDIS_HOST ?? "localhost", port: Number(process.env.REDIS_PORT ?? 56379) },
});

const key = (group: string, i: number): string => `${PREFIX}${group}:${i}`;
const keysOf = (group: string, total: number): string[] => Array.from({ length: total }, (_, i) => key(group, i));
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

async function ownKeys(): Promise<string[]> {
  const keys: string[] = [];
  for await (const name of redis.scanIterator({ MATCH: PREFIX + "*", COUNT: 1000 })) keys.push(name);
  return keys;
}

async function clear(): Promise<void> {
  for (const name of await ownKeys()) await redis.unlink(name);
}

const setting = async (name: string): Promise<string> => (await redis.configGet(name))[name];
const configure = (name: string, value: string | number) => redis.configSet(name, String(value));

/** Lê um campo numérico do INFO, que chega como texto "campo:valor". */
async function info(section: string, field: string): Promise<number> {
  const line = (await redis.info(section)).split("\r\n").find((l) => l.startsWith(field + ":"));
  if (!line) throw new Error("campo ausente no INFO: " + field);
  return Number(line.slice(field.length + 1));
}

const usedMemory = () => info("memory", "used_memory");
const evictedKeys = () => info("stats", "evicted_keys");
const alive = (group: string, total: number) => redis.exists(keysOf(group, total));

async function start(policy: string, samples: number): Promise<void> {
  await clear();
  await configure("maxmemory", 0); // sem limite enquanto os dados são carregados
  await configure("maxmemory-policy", policy);
  await configure("maxmemory-samples", samples);
}

/** Limite 1 MiB acima do uso atual; grava chaves sem TTL até o servidor recusar. */
async function fillUntilError(policy: string): Promise<void> {
  await start(policy, 5);
  const before = await evictedKeys();
  await configure("maxmemory", (await usedMemory()) + 1024 * 1024);
  let written = 0;
  let error = "";
  while (written < 5000 && error === "") {
    try {
      await redis.set(key("k", written), VALUE);
      written++;
    } catch (e) {
      if (!(e instanceof ErrorReply)) throw e;
      error = e.message; // o node-redis devolve o texto da resposta de erro inteiro
    }
  }
  console.log("   maxmemory = memória em uso + 1 MiB; SET de 1 KiB, sem TTL, até falhar");
  console.log(`   ~ escritas aceitas antes do erro: ${written}`);
  console.log(`   erro: ${error}`);
  check(error === "OOM command not allowed when used memory > 'maxmemory'.", "a escrita foi recusada com o erro OOM");
  check((await evictedKeys()) === before && (await alive("k", written)) === written, "nenhuma chave foi expulsa: todas as aceitas continuam lá");
  check((await redis.get(key("k", 0))) === VALUE, "a leitura continua funcionando com a memória cheia");
}

type Pct = { hot: number; mid: number; old: number; new: number };
type Idle = { old: number; mid: number; hot: number };

/** Grava hot e old, depois mid, depois lê as hot. Devolve há quantos segundos cada grupo está sem uso. */
async function load(policy: string, samples: number, pauseMs: number): Promise<Idle> {
  await start(policy, samples);
  for (let i = 0; i < HOT; i++) await redis.set(key("hot", i), VALUE);
  for (let i = 0; i < OLD; i++) await redis.set(key("old", i), VALUE);
  await sleep(pauseMs);
  for (let i = 0; i < MID; i++) await redis.set(key("mid", i), VALUE);
  await sleep(pauseMs);
  for (let i = 0; i < HOT; i++) await redis.get(key("hot", i));
  const idleOf = async (group: string) => (await redis.objectIdleTime(key(group, 0))) ?? -1; // null se a chave sumiu
  return { old: await idleOf("old"), mid: await idleOf("mid"), hot: await idleOf("hot") };
}

/** Carrega os três grupos, enche a memória e devolve quem sobrou (em %) e a ociosidade antes da pressão. */
async function survival(policy: string, samples: number, pauseMs = PAUSE_MS): Promise<{ pct: Pct; idle: Idle }> {
  let idle = await load(policy, samples, pauseMs);
  // sem pausa, a carga tem de caber num segundo do relógio do Redis: repete até caber
  for (let attempt = 0; attempt < 20 && pauseMs === 0 && idle.old !== 0; attempt++) {
    idle = await load(policy, samples, pauseMs);
  }
  const before = await evictedKeys();
  await configure("maxmemory", await usedMemory()); // cheio: cada chave nova obriga outra a sair
  for (let i = 0; i < NEW; i++) await redis.set(key("new", i), VALUE);
  const evicted = (await evictedKeys()) - before;
  const left = { hot: await alive("hot", HOT), mid: await alive("mid", MID), old: await alive("old", OLD), new: await alive("new", NEW) };
  const pct: Pct = {
    hot: Math.floor((left.hot * 100) / HOT),
    mid: Math.floor((left.mid * 100) / MID),
    old: Math.floor((left.old * 100) / OLD),
    new: Math.floor((left.new * 100) / NEW),
  };
  const wait = pauseMs > 0 ? "pausa; " : "";
  console.log(`   grava ${HOT} hot e ${OLD} old; ${wait}grava ${MID} mid; ${wait}lê as ${HOT} hot`);
  console.log(`   ~ segundos sem uso (OBJECT IDLETIME): old ${idle.old}, mid ${idle.mid}, hot ${idle.hot}`);
  console.log(`   maxmemory = memória em uso; entram ${NEW} chaves novas`);
  console.log(`   ~ expulsas pelo Redis: ${evicted}`);
  console.log(
    `   ~ sobreviveram: hot ${left.hot}/${HOT} (${pct.hot}%), mid ${left.mid}/${MID} (${pct.mid}%), ` +
      `old ${left.old}/${OLD} (${pct.old}%), new ${left.new}/${NEW} (${pct.new}%)`,
  );
  return { pct, idle };
}

async function lru(samples: number): Promise<Pct> {
  const { pct, idle } = await survival("allkeys-lru", samples);
  check(idle.old > idle.mid && idle.mid > idle.hot, "antes da pressão: old está há mais tempo sem uso que mid, e mid que hot");
  check(pct.hot >= 95 && pct.new >= 95, "as lidas por último (hot) e as recém-gravadas (new) sobrevivem: 95% ou mais");
  check(pct.mid - pct.old >= 20, "entre as nunca lidas, as mais antigas (old) saem bem mais que as mid");
  check(0 < pct.old && pct.mid < 100, "é aproximado: um LRU exato teria tirado todas as old antes da primeira mid");
  return pct;
}

async function main(): Promise<void> {
  console.log("Expulsão por recência (LRU)\n");
  inMemory();

  await redis.connect();
  const names = ["maxmemory", "maxmemory-policy", "maxmemory-samples"];
  const original: Record<string, string> = {};
  for (const name of names) original[name] = await setting(name);
  try {
    console.log("\n2. Redis sem expulsão: maxmemory-policy noeviction");
    console.log(
      `   configuração encontrada: maxmemory ${original["maxmemory"]}, ` +
        `maxmemory-policy ${original["maxmemory-policy"]}, maxmemory-samples ${original["maxmemory-samples"]}`,
    );
    await fillUntilError("noeviction");

    console.log("\n3. Redis com maxmemory-policy allkeys-lru (maxmemory-samples 5)");
    const five = await lru(5);

    console.log("\n4. allkeys-lru com maxmemory-samples 10");
    const ten = await lru(10);
    check(ten.old < five.old, "com 10 amostras sobram menos old do que com 5: mais perto do LRU exato");

    console.log("\n5. allkeys-lru sem as pausas: tudo gravado e lido dentro do mesmo segundo");
    const same = await survival("allkeys-lru", 5, 0);
    check(same.idle.old === 0, "os três grupos foram gravados e lidos no mesmo segundo do relógio do Redis");
    check(same.pct.hot <= 90 && Math.abs(same.pct.hot - same.pct.old) <= 15, "dentro do mesmo segundo a recência não conta: hot sai na mesma proporção que old");

    console.log("\n6. Redis com maxmemory-policy allkeys-random");
    const rnd = (await survival("allkeys-random", 5)).pct;
    check(rnd.hot <= 90 && Math.abs(rnd.hot - rnd.old) <= 15, "ter sido lida não protege: hot e old sobrevivem na mesma proporção");

    console.log("\n7. Redis com maxmemory-policy volatile-lru e nenhuma chave com TTL");
    await fillUntilError("volatile-lru");
  } finally {
    for (const name of names) await configure(name, original[name]);
    await clear();
  }

  console.log("\n8. Limpeza");
  let restored = true;
  for (const name of names) restored = restored && (await setting(name)) === original[name];
  check(restored, "configuração original do Redis restaurada");
  check((await ownKeys()).length === 0, `nenhuma chave ${PREFIX}* ficou no servidor`);
  await redis.quit();
  process.exit(failed ? 1 : 0);
}

await main();
