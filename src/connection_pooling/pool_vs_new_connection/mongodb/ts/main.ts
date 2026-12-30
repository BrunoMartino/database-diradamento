// Pool × conexão nova · MongoDB · TypeScript (um MongoClient por consulta × um MongoClient)
//
// No MongoDB o pool é o próprio MongoClient. O "jeito antigo" é criar um
// cliente a cada requisição. Reproduz o experimento do tema: 1.000 consultas
// triviais criando e fechando um cliente a cada uma, e as mesmas 1.000 num
// cliente criado uma vez só. Cada comando informa o número da conexão do
// servidor que o atendeu (serverConnectionId, o connectionId que o servidor
// devolve no hello): conta-se quantas conexões diferentes cada jeito usou. No
// fim, 50 consultas simultâneas num cliente com maxPoolSize 5.
//
// Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mongodb/ts/main.ts
import { MongoClient, type MongoClientOptions } from "mongodb";

const QUERIES = 1000;
const url = process.env.MONGO_URL ?? "mongodb://localhost:57017/?directConnection=true";
type Employee = { _id: number; name: string };

function check(ok: boolean, msg: string): void {
  if (!ok) {
    console.log(`    ✘ ${msg}`);
    process.exit(1);
  }
  console.log(`    ✔ ${msg}`);
}

function row(label: string, mean: string, connections: string): void {
  console.log(`    ${label.padEnd(32)}${mean.padStart(18)}${connections.padStart(22)}`);
}

// Cliente que anota em `seen` a conexão do servidor que atendeu cada find.
function connect(seen: Set<bigint>, options: MongoClientOptions = {}): MongoClient {
  const client = new MongoClient(url, { ...options, monitorCommands: true });
  client.on("commandStarted", (event) => {
    if (event.commandName === "find" && event.serverConnectionId !== null) seen.add(event.serverConnectionId);
  });
  return client;
}

const admin = new MongoClient(url);
const totalCreated = async (): Promise<number> =>
  (await admin.db("admin").command({ serverStatus: 1 })).connections.totalCreated;
const employees = admin.db("lab").collection<Employee>("pool_employees");
await employees.drop();
await employees.insertMany(Array.from({ length: 1000 }, (_, i) => ({ _id: i + 1, name: `employee ${i + 1}` })));

console.log("Pool × conexão nova · MongoDB · TypeScript (um MongoClient por consulta × um MongoClient)");
console.log(`\n${QUERIES} consultas, uma depois da outra`);
row("jeito", "média por consulta", "conexões no servidor");

// Jeito antigo: um cliente (um pool inteiro, com monitoramento) por consulta.
const oldConnections = new Set<bigint>();
const createdBefore = await totalCreated();
let start = performance.now();
for (let i = 1; i <= QUERIES; i++) {
  const client = connect(oldConnections);
  await client.db("lab").collection<Employee>("pool_employees").findOne({ _id: i });
  await client.close();
}
row("um cliente por consulta", `${((performance.now() - start) / QUERIES).toFixed(2)} ms`, String(oldConnections.size));
const created = (await totalCreated()) - createdBefore;

// Jeito com pool: UM MongoClient, criado na subida da aplicação.
const poolConnections = new Set<bigint>();
const client = connect(poolConnections, { maxPoolSize: 10 });
const shared = client.db("lab").collection<Employee>("pool_employees");
start = performance.now();
for (let i = 1; i <= QUERIES; i++) {
  await shared.findOne({ _id: i }); // pega uma conexão livre, executa e devolve
}
row("um cliente (maxPoolSize 10)", `${((performance.now() - start) / QUERIES).toFixed(2)} ms`, String(poolConnections.size));
await client.close();

check(oldConnections.size === QUERIES, `um cliente por consulta: cada consulta foi atendida por uma conexão diferente (${oldConnections.size})`);
check(created >= QUERIES, `um cliente por consulta: com as de monitoramento, o servidor aceitou ${created} conexões (connections.totalCreated)`);
check(poolConnections.size <= 10, `um cliente: as ${QUERIES} consultas reusaram conexões (${poolConnections.size}, limite 10)`);

// O pool como porteiro: mais requisições simultâneas do que conexões. O Node
// tem uma thread só, mas não bloqueia: as 50 promises avançam juntas.
console.log("\n50 consultas simultâneas num cliente com maxPoolSize 5");
const burstConnections = new Set<bigint>();
const small = connect(burstConnections, { maxPoolSize: 5 });
const answers = await Promise.all(
  Array.from({ length: 50 }, (_, i) =>
    // $where com sleep segura cada consulta por 10 ms no servidor
    small.db("lab").collection<Employee>("pool_employees").findOne({ _id: i + 1, $where: "sleep(10) || true" }),
  ),
);
await small.close();
check(
  answers.every((answer) => answer !== null) && burstConnections.size <= 5,
  `as 50 responderam e o servidor atendeu com no máximo 5 conexões (${burstConnections.size})`,
);
await admin.close();
