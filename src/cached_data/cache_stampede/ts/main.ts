// Cache stampede · TypeScript (node-redis + memjs + pg, Promise.all)
//
// Uma chave quente expira e 50 requisições simultâneas dão miss ao mesmo tempo.
// O programa conta quantas consultas chegam ao PostgreSQL sem proteção e com
// cada mitigação: lock de recomputação (esperando ou servindo o valor velho),
// refresh antecipado, jitter no TTL e cache negativo. A contagem é feita no
// banco: a função cs_load_report avança a sequence cs_db_calls a cada chamada.
//
// Concorrência: 50 promises em voo ao mesmo tempo (Promise.all), com um pool
// de 50 conexões ao PostgreSQL.
//
// Rodar: tools/run src/cached_data/cache_stampede/ts/main.ts
import { randomUUID } from "node:crypto";
import memjs from "memjs";
import pg from "pg";
import { createClient } from "redis";

const N = 50; // requisições simultâneas
const QUERY_S = 0.4; // quanto custa a consulta cara
const TTL_MS = 30_000; // TTL do valor no cache
const LOCK_TTL_MS = 5_000; // expiração do lock: maior que o tempo de recalcular
const EARLY_TTL_MS = 5_000; // seção 4: TTL da chave...
const REFRESH_BELOW_MS = 2_000; // ...que é renovada quando faltar menos que isto
const ALMOST_EXPIRED_MS = 1_500; // ...e quanto falta para ela expirar quando as requisições chegam
const KEYS = 200; // seção 5: chaves gravadas no mesmo instante
const [BASE_TTL_MS, JITTER_MS, TICK_MS] = [600, 300, 50];
const NEGATIVE_TTL_MS = 1_000; // seção 6: TTL curto do "não existe"

const KEY = "cache_stampede:report:1";
const FRESH = `${KEY}:fresh`; // enquanto existir, o valor de KEY é considerado novo
const LOCK = "cache_stampede:lock:report:1";
const MISSING_KEY = "cache_stampede:report:999";
const MC_LOCK = "cache_stampede_lock";

type Answer = [source: string, value: string];
type Result = { source: string; value: string; ms: number };

const db = new pg.Pool({
  host: process.env.PG_HOST ?? "localhost",
  port: Number(process.env.PG_PORT ?? 55432),
  user: "lab",
  password: "lab",
  database: "lab",
  max: N,
});
const rd = createClient({
  socket: { host: process.env.REDIS_HOST ?? "localhost", port: Number(process.env.REDIS_PORT ?? 56379) },
});
await rd.connect();
const mc = memjs.Client.create(
  `${process.env.MEMCACHED_HOST ?? "localhost"}:${process.env.MEMCACHED_PORT ?? 51211}`,
);

let checks = 0;

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ não confere: ${msg}`);
    process.exit(1);
  }
  checks++;
  console.log(`    ✔ ${msg}`);
}

const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

// ---- banco: a consulta cara, contada no próprio banco ----------------------

async function loadReport(id = 1, seconds = QUERY_S): Promise<string | null> {
  const { rows } = await db.query("SELECT cs_load_report($1, $2) AS body", [id, seconds]);
  return rows[0].body;
}

// Quantas consultas chegaram ao banco desde a última contagem.
async function dbCalls(): Promise<number> {
  const { rows } = await db.query("SELECT CASE WHEN is_called THEN last_value ELSE 0 END AS calls FROM cs_db_calls");
  await db.query("SELECT setval('cs_db_calls', 1, false)");
  return Number(rows[0].calls);
}

// ---- as estratégias: cada uma devolve [de onde veio, valor] ----------------

async function unprotected(): Promise<Answer> {
  const cached = await rd.get(KEY);
  if (cached !== null) return ["cache", cached];
  const value = (await loadReport())!;
  await rd.set(KEY, value, { PX: TTL_MS });
  return ["banco", value];
}

// Lock de recomputação: SET NX com expiração. Devolve o token de quem ganhou.
async function acquire(): Promise<string | null> {
  const token = randomUUID();
  return (await rd.set(LOCK, token, { NX: true, PX: LOCK_TTL_MS })) === "OK" ? token : null;
}

// Só apaga o lock se ele ainda for de quem pede (o token confere).
const RELEASE = `
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
`;
const release = (token: string) => rd.eval(RELEASE, { keys: [LOCK], arguments: [token] });

// Só quem tem o lock chega aqui: consulta o banco, grava no cache e libera.
async function recompute(token: string, ttlMs = TTL_MS, freshMs = 0): Promise<string> {
  const value = (await loadReport())!;
  await rd.set(KEY, value, { PX: ttlMs });
  if (freshMs > 0) await rd.set(FRESH, "1", { PX: freshMs });
  await release(token);
  return value;
}

async function lockAndWait(): Promise<Answer> {
  const cached = await rd.get(KEY);
  if (cached !== null) return ["cache", cached];
  const token = await acquire();
  if (token !== null) return ["banco", await recompute(token)];
  const deadline = performance.now() + LOCK_TTL_MS;
  while (performance.now() < deadline) { // perdeu o lock: espera o valor aparecer
    await sleep(20);
    const value = await rd.get(KEY);
    if (value !== null) return ["espera", value];
  }
  return ["banco", (await loadReport())!]; // o dono do lock sumiu: vai ao banco
}

async function lockAndServeStale(): Promise<Answer> {
  const [value, fresh] = await rd.mGet([KEY, FRESH]);
  if (value !== null && fresh !== null) return ["cache", value];
  const token = await acquire();
  if (token !== null) return ["banco", await recompute(token, TTL_MS, TTL_MS / 2)];
  if (value !== null) return ["velho", value]; // perdeu o lock: responde com o que tem
  return lockAndWait();
}

async function earlyRefresh(): Promise<Answer> {
  const [value, remaining] = await Promise.all([rd.get(KEY), rd.pTTL(KEY)]); // vão na mesma viagem
  if (value === null) return lockAndWait();
  if (remaining < REFRESH_BELOW_MS) {
    const token = await acquire();
    if (token !== null) return ["banco", await recompute(token, EARLY_TTL_MS)]; // um só renova, antes de a chave expirar
  }
  return ["cache", value];
}

// Busca por id; com negative=true, o "não existe" também vai para o cache.
async function find(id: number, negative: boolean): Promise<string | null> {
  const key = `cache_stampede:report:${id}`;
  const cached = await rd.get(key);
  if (cached !== null) return cached || null; // string vazia é o "não existe" cacheado
  const value = await loadReport(id, 0);
  if (value !== null) await rd.set(key, value, { PX: TTL_MS });
  else if (negative) await rd.set(key, "", { PX: NEGATIVE_TTL_MS });
  return value;
}

// add só grava se a chave não existir; o memjs devolve false para quem perde.
async function memcachedLock(): Promise<Answer> {
  return [(await mc.add(MC_LOCK, "token", { expires: 5 })) ? "ganhou" : "já existe", ""];
}

// ---- concorrência ----------------------------------------------------------

// N requisições ao mesmo tempo. Devolve de onde veio, o valor e os milissegundos de cada uma.
function simultaneous(request: () => Promise<Answer>): Promise<Result[]> {
  return Promise.all(
    Array.from({ length: N }, async () => {
      const started = performance.now();
      const [source, value] = await request();
      return { source, value, ms: performance.now() - started };
    }),
  );
}

const count = (results: Result[], source: string): number => results.filter((r) => r.source === source).length;

function medianMs(results: Result[], source: string): number {
  const values = results.filter((r) => r.source === source).map((r) => r.ms).sort((a, b) => a - b);
  return values[Math.floor(values.length / 2)];
}

async function expireHotKey(): Promise<void> {
  await rd.set(KEY, "report v1", { PX: 100 });
  await rd.del([FRESH, LOCK]);
  await sleep(150);
  await dbCalls();
}

// Grava KEYS chaves no mesmo instante e lê todas a cada TICK_MS; cada miss é uma consulta.
//
// Devolve quantas chaves expiram no intervalo mais cheio (pelo PEXPIRETIME de cada uma), o
// maior número de consultas numa leitura, quantas leituras tiveram miss e o total de consultas.
async function expiryPeak(
  jitter: boolean,
): Promise<[fullest: number, peak: number, reads: number, total: number]> {
  const keys = Array.from({ length: KEYS }, (_, i) => `cache_stampede:jitter:${i + 1}`);
  const nowMs = (await rd.time()).getTime();
  await Promise.all(
    keys.map((key) => {
      const ttlMs = BASE_TTL_MS + (jitter ? Math.floor(Math.random() * (2 * JITTER_MS + 1)) - JITTER_MS : 0);
      return rd.set(key, "v", { PXAT: nowMs + ttlMs }); // expiração absoluta: mesmo TTL, mesmo milissegundo
    }),
  );
  const slots = new Map<number, number>();
  for (const expiresAt of await Promise.all(keys.map((key) => rd.pExpireTime(key)))) {
    const slot = Math.floor((expiresAt - nowMs) / TICK_MS);
    slots.set(slot, (slots.get(slot) ?? 0) + 1);
  }
  const perTick: number[] = [];
  const started = performance.now();
  for (let tick = 1; tick < (BASE_TTL_MS + JITTER_MS) / TICK_MS + 4; tick++) {
    await sleep(Math.max(0, started + tick * TICK_MS - performance.now()));
    const values = await rd.mGet(keys);
    const missing = values.flatMap((value, i) => (value === null ? [i + 1] : []));
    if (missing.length === 0) continue;
    await db.query("SELECT count(cs_load_report(id, 0)) FROM unnest($1::int[]) AS id", [missing]);
    await Promise.all(missing.map((id) => rd.set(keys[id - 1], "v", { PX: TTL_MS })));
    perTick.push(missing.length);
  }
  await rd.del(keys);
  return [Math.max(...slots.values()), Math.max(...perTick), perTick.length, await dbCalls()];
}

// ---- preparação ------------------------------------------------------------

await db.query("DROP TABLE IF EXISTS cs_reports");
await db.query("DROP SEQUENCE IF EXISTS cs_db_calls");
await db.query("CREATE TABLE cs_reports (id int PRIMARY KEY, body text NOT NULL)");
await db.query(`INSERT INTO cs_reports SELECT g, 'report v1' FROM generate_series(1, ${KEYS}) g`);
await db.query("CREATE SEQUENCE cs_db_calls"); // contador: não bloqueia e não espera commit
await db.query(`
CREATE OR REPLACE FUNCTION cs_load_report(p_id int, p_seconds float) RETURNS text AS $$
DECLARE
    v_body text;
BEGIN
    PERFORM nextval('cs_db_calls');  -- conta a consulta
    PERFORM pg_sleep(p_seconds);     -- a parte cara
    SELECT body INTO v_body FROM cs_reports WHERE id = p_id;
    RETURN v_body;                   -- NULL quando o id não existe
END;
$$ LANGUAGE plpgsql`);
await rd.del([KEY, FRESH, LOCK, MISSING_KEY]);
await mc.delete(MC_LOCK);

console.log("Cache stampede · Redis + Memcached + PostgreSQL");

console.log("\n== 1. Sem proteção: a chave quente expira e todos vão ao banco ==");
console.log(`    ${N} requisições simultâneas; a consulta leva ${QUERY_S * 1000} ms`);
await expireHotKey();
let results = await simultaneous(unprotected);
check(
  count(results, "banco") === N && (await dbCalls()) === N,
  `as ${N} deram miss e as ${N} foram ao banco: ${N} consultas para o mesmo valor`,
);

console.log("\n== 2. Lock de recomputação: um recalcula, os outros esperam ==");
await expireHotKey();
results = await simultaneous(lockAndWait);
check(
  count(results, "banco") === 1 && count(results, "espera") + count(results, "cache") === N - 1,
  `1 requisição ganhou o lock (SET NX PX) e foi ao banco; as outras ${N - 1} esperaram e leram do cache`,
);
check((await dbCalls()) === 1, `1 consulta ao banco em vez de ${N}`);
console.log(`    ~ quem esperou respondeu em ${medianMs(results, "espera").toFixed(0)} ms (mediana)`);
await rd.set(LOCK, "dono que morreu", { NX: true, PX: 400 });
const blocked = (await acquire()) === null;
await sleep(500);
const token = await acquire();
check(
  blocked && token !== null,
  "o lock expira: quem ganhou morreu sem liberar e, passados os 400 ms da expiração, outro consegue o lock",
);
check(
  (await release("dono que morreu")) === 0 && (await rd.get(LOCK)) === token,
  "o dono antigo tenta liberar com o token dele: o script não apaga o lock do novo dono",
);
await release(token!);

console.log("\n== 3. Lock de recomputação: os outros servem o valor velho ==");
await db.query("UPDATE cs_reports SET body = 'report v2' WHERE id = 1");
await rd.set(KEY, "report v1", { PX: TTL_MS }); // o valor continua no cache, mas FRESH já expirou
await rd.del(FRESH);
await dbCalls();
results = await simultaneous(lockAndServeStale);
check(
  count(results, "banco") === 1 && count(results, "velho") + count(results, "cache") === N - 1,
  `1 requisição recalculou; as outras ${N - 1} responderam sem esperar`,
);
check(
  (await dbCalls()) === 1 && (await rd.get(KEY)) === "report v2",
  "1 consulta ao banco, e o cache ficou com o valor novo",
);
const stale = results.filter((r) => r.source === "velho");
check(
  stale.length > 0 && stale.every((r) => r.value === "report v1"),
  "quem não esperou recebeu 'report v1', o valor velho",
);
console.log(
  `    ~ ${stale.length} receberam o valor velho em ${medianMs(results, "velho").toFixed(0)} ms (mediana); ` +
    `quem recalculou levou ${medianMs(results, "banco").toFixed(0)} ms`,
);

console.log("\n== 4. Refresh antecipado: renovar antes de expirar ==");
console.log(`    TTL de ${EARLY_TTL_MS} ms; quem lê com menos de ${REFRESH_BELOW_MS} ms restantes tenta renovar`);
await rd.set(KEY, "report v2", { PX: ALMOST_EXPIRED_MS });
console.log(`    a chave está a ${ALMOST_EXPIRED_MS} ms de expirar`);
await dbCalls();
results = await simultaneous(earlyRefresh);
check(
  count(results, "banco") === 1 && count(results, "cache") === N - 1 && (await dbCalls()) === 1,
  `1 requisição renovou a chave (1 consulta); as outras ${N - 1} foram hit e nenhuma deu miss`,
);
results = await simultaneous(earlyRefresh);
check(
  (await rd.pTTL(KEY)) > REFRESH_BELOW_MS && count(results, "cache") === N && (await dbCalls()) === 0,
  `a chave voltou a ter mais de ${REFRESH_BELOW_MS} ms: outras ${N} requisições, ${N} hits e 0 consultas`,
);

console.log("\n== 5. Jitter no TTL: expirações espalhadas ==");
console.log(`    ${KEYS} chaves gravadas no mesmo instante e lidas a cada ${TICK_MS} ms; cada miss é uma consulta`);
let [fullest, peak, reads, total] = await expiryPeak(false);
check(
  fullest === KEYS && peak === KEYS && reads === 1 && total === KEYS,
  `TTL de ${BASE_TTL_MS} ms para todas: as ${KEYS} expiram no mesmo intervalo e viram ${KEYS} consultas numa leitura só`,
);
[fullest, peak, reads, total] = await expiryPeak(true);
console.log(
  `    ~ TTL de ${BASE_TTL_MS} ± ${JITTER_MS} ms: no máximo ${fullest} chaves expiram no mesmo intervalo; ` +
    `pico de ${peak} consultas numa leitura, em ${reads} leituras com miss`,
);
check(
  fullest <= KEYS / 2 && total === KEYS,
  `com jitter, menos da metade das chaves expira no mesmo intervalo; o total continua ${KEYS} consultas`,
);

console.log('\n== 6. Cache negativo: cachear o "não existe" ==');
let notFound = 0;
for (let i = 0; i < 20; i++) if ((await find(999, false)) === null) notFound++;
check(
  notFound === 20 && (await dbCalls()) === 20,
  "sem cache negativo: 20 buscas por um id que não existe, 20 consultas ao banco",
);
notFound = 0;
for (let i = 0; i < 20; i++) if ((await find(999, true)) === null) notFound++;
check(
  notFound === 20 && (await dbCalls()) === 1,
  `com cache negativo (TTL de ${NEGATIVE_TTL_MS} ms): 20 buscas, 1 consulta`,
);
await db.query("INSERT INTO cs_reports VALUES (999, 'report 999')");
check(
  (await find(999, true)) === null && (await dbCalls()) === 0,
  'a linha é criada no banco e o cache continua respondendo "não existe"',
);
await sleep(NEGATIVE_TTL_MS + 100);
check((await find(999, true)) === "report 999", "passado o TTL curto, a busca encontra a linha");

console.log("\n== 7. Memcached: add como lock de recomputação ==");
results = await simultaneous(memcachedLock);
check(
  count(results, "ganhou") === 1 && count(results, "já existe") === N - 1,
  `${N} tentativas simultâneas de add na mesma chave: 1 ganhou, ${N - 1} receberam "já existe"`,
);

await rd.del([KEY, FRESH, LOCK, MISSING_KEY]);
await mc.delete(MC_LOCK);
console.log(`\nOK: ${checks} conferências`);
mc.close();
await rd.quit();
await db.end();
