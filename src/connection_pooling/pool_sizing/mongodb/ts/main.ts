// Dimensionar o pool · MongoDB · TypeScript (MongoClient: maxPoolSize)
//
// Três medições sobre o tamanho do pool (o limite do servidor está em
// ../01_server_limits.js):
//   1. Os padrões reais do driver instalado.
//   2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
//      waitQueueTimeoutMS finito, a espera longa vira um erro tratável e o
//      servidor nunca executa mais operações que o maxPoolSize.
//   3. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
//      100. O pool grande não atende mais consultas por segundo, só troca a
//      espera na fila do pool por espera dentro do banco.
//
// Rodar: tools/run src/connection_pooling/pool_sizing/mongodb/ts/main.ts
import { createHash } from "node:crypto";
import { MongoClient } from "mongodb";

const APP = "pool_sizing";
const url = process.env.MONGO_URL ?? "mongodb://localhost:57017/?directConnection=true";
const WORKERS = 100; // requisições simultâneas na carga
const ROUNDS = 10; // consultas que cada uma faz
type Row = { _id: number; payload: string };

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

const admin = new MongoClient(url);
const rows = admin.db("lab").collection<Row>("pool_load");
await rows.drop();
await rows.insertMany(Array.from({ length: 1000 }, (_, i) => ({ _id: i + 1, payload: createHash("md5").update(String(i + 1)).digest("hex") })));

console.log("Dimensionar o pool · MongoDB · TypeScript (MongoClient: maxPoolSize)");

// ---------------------------------------------------------------------------
console.log("\nPadrões do driver (lidos de new MongoClient(url).options)");
const defaults = new MongoClient(url).options;
console.log(`    maxPoolSize          ${defaults.maxPoolSize}`);
console.log(`    minPoolSize          ${defaults.minPoolSize}`);
console.log(`    waitQueueTimeoutMS   ${defaults.waitQueueTimeoutMS}`);
console.log(`    maxIdleTimeMS        ${defaults.maxIdleTimeMS}`);
console.log(`    maxConnecting        ${defaults.maxConnecting}`);
check(
  defaults.maxPoolSize === 100 && defaults.minPoolSize === 0 && defaults.waitQueueTimeoutMS === 0 && defaults.maxIdleTimeMS === 0 && defaults.maxConnecting === 2,
  "até 100 conexões, espera sem limite por uma livre (0), conexão ociosa nunca é fechada (0), 2 conexões abrindo por vez",
);

// ---------------------------------------------------------------------------
console.log("\nFila é feature: 6 requisições de 300 ms num cliente com maxPoolSize 2 e waitQueueTimeoutMS 500");
let client = new MongoClient(url, { appName: APP, maxPoolSize: 2, waitQueueTimeoutMS: 500 });
const requests = Array.from({ length: 6 }, (_, i) =>
  // $where com sleep segura cada consulta por 300 ms no servidor
  client
    .db("lab")
    .collection<Row>("pool_load")
    .findOne({ _id: i + 1, $where: "sleep(300) || true" })
    .then(
      () => "atendida",
      (error: Error) => `${error.name}: ${error.message}`,
    ),
);
await sleep(150); // no meio da primeira leva
const running = await admin
  .db("admin")
  .aggregate([{ $currentOp: { allUsers: true } }, { $match: { appName: APP, active: true, "command.find": "pool_load" } }])
  .toArray();
const outcomes = await Promise.all(requests);
const served = outcomes.filter((outcome) => outcome === "atendida").length;
const refused = outcomes.filter((outcome) => outcome !== "atendida");
await client.close();
check(running.length === 2, `com 6 requisições em andamento, o servidor executa ${running.length} consultas desta aplicação: as outras esperam no cliente`);
check(
  served >= 2 && refused.length >= 2 && served + refused.length === 6,
  `${served} atendidas; ${refused.length} desistiram depois de 500 ms na fila, com um erro que a aplicação trata: ${refused[0]}`,
);

// ---------------------------------------------------------------------------
console.log(`\nMais conexão não é mais desempenho: ${WORKERS} requisições simultâneas, ${WORKERS * ROUNDS} consultas por tamanho de pool`);
console.log("    pool   consultas/s   espera média no pool   tempo médio no banco");

// Uma rodada da carga: cada requisição conta os documentos com um filtro sem índice (1.000 lidos, só CPU).
async function load(client: MongoClient, rounds: number): Promise<void> {
  const rows = client.db("lab").collection<Row>("pool_load");
  await Promise.all(
    Array.from({ length: WORKERS }, async () => {
      for (let i = 0; i < rounds; i++) await rows.countDocuments({ payload: /abc/ });
    }),
  );
}

let answered = 0;
let withinLimit = true;
for (const size of [1, 2, 5, 10, 20, 50, 100]) {
  client = new MongoClient(url, { appName: APP, maxPoolSize: size, monitorCommands: true });
  // O driver informa quanto cada operação esperou por uma conexão e quanto o comando levou.
  let waited = 0;
  let inDatabase = 0;
  let commands = 0;
  let opened = 0;
  client.on("connectionCheckedOut", (event) => (waited += event.durationMS));
  client.on("commandSucceeded", (event) => {
    inDatabase += event.duration;
    commands++;
  });
  client.on("connectionCreated", () => opened++);
  await load(client, 2); // aquecimento: abre as conexões, fora da medição
  waited = inDatabase = commands = 0;
  const start = performance.now();
  await load(client, ROUNDS);
  const seconds = (performance.now() - start) / 1000;
  answered += commands;
  withinLimit &&= opened <= size;
  console.log(
    `    ${String(size).padStart(4)}${(commands / seconds).toFixed(0).padStart(14)}${`${(waited / commands).toFixed(1)} ms`.padStart(23)}${`${(inDatabase / commands).toFixed(1)} ms`.padStart(22)}`,
  );
  await client.close();
}
check(answered === 7 * WORKERS * ROUNDS && withinLimit, `as ${answered} consultas responderam e nenhum pool passou do seu maxPoolSize`);
await admin.close();
