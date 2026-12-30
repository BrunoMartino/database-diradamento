// SELECT FOR UPDATE · MongoDB · 06: fila com claim atômico
//
// O SKIP LOCKED do MongoDB é um findOneAndUpdate que muda o status no
// mesmo comando em que escolhe o job. Dois workers nunca pegam o mesmo
// job: quem atualiza primeiro muda o status, e o documento sai do filtro
// do outro. Sem espera, sem lock explícito. Como não há lock que morra
// junto com a conexão, um worker que cai deixa o job preso em
// "processing": o claim grava um prazo (lease) e aceita retomar job
// vencido.
//
// Rodar: tools/run src/race_conditions/select_for_update/mongodb/06_claim_by_status.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const resetQueue = async () => {
  await db.jobs.drop();
  await db.jobs.createIndex({ status: 1, createdAt: 1 });
  await db.jobs.insertMany(
    [...Array(8)].map((_, i) => ({ _id: i + 1, payload: "job " + (i + 1), status: "pending", createdAt: new Date(2027, 0, 1, 0, 0, i), attempts: 0 })));
};

// O claim da síntese: o mais antigo entre os pendentes passa a ser deste worker.
const claim = (workerId) =>
  db.jobs.findOneAndUpdate(
    { status: "pending" },
    { $set: { status: "processing", workerId, startedAt: new Date() } },
    { sort: { createdAt: 1 }, returnDocument: "after" });

// O mesmo claim com prazo: aceita job pendente ou job em processamento vencido.
const claimWithLease = (workerId, leaseMs) =>
  db.jobs.findOneAndUpdate(
    { $or: [{ status: "pending" }, { status: "processing", lockedUntil: { $lt: new Date() } }] },
    { $set: { status: "processing", workerId, lockedUntil: new Date(Date.now() + leaseMs) }, $inc: { attempts: 1 } },
    { sort: { createdAt: 1 }, returnDocument: "after" });

// A conclusão confere que o job ainda é de quem está concluindo.
const finish = (jobId, workerId) =>
  db.jobs.updateOne({ _id: jobId, workerId, status: "processing" }, { $set: { status: "done" } });

const main = async () => {
  await resetQueue();
  print("[paralelo x8] 8 workers, 8 jobs, um claim por worker");
  const claimed = await Promise.all([...Array(8)].map((_, i) => claim(i + 1)));
  const ids = claimed.map((job) => (job ? job._id : null)).sort();
  print("    jobs recebidos: " + ids.join(", "));
  check(claimed.every((job) => job !== null), "todo worker recebeu um job");
  check(new Set(ids).size === 8, "nenhum job foi entregue duas vezes");
  check((await claim(99)) === null, "fila vazia: o claim devolve null, e isso não é erro");

  await resetQueue();
  print("[paralelo x4] 4 workers esvaziando a fila, 50 ms por job");
  const processedBy = {};
  let running = 0;
  let maxRunning = 0;
  const worker = async (workerId) => {
    for (let job = await claim(workerId); job; job = await claim(workerId)) {
      running += 1;
      maxRunning = Math.max(maxRunning, running);
      await sleep(50); // o worker processando, sem lock nenhum
      running -= 1;
      processedBy[job._id] = (processedBy[job._id] || 0) + 1;
      await finish(job._id, workerId);
    }
  };
  await Promise.all([1, 2, 3, 4].map(worker));
  print(`    jobs em processamento ao mesmo tempo, no pico: ${maxRunning}`);
  check(Object.keys(processedBy).length === 8 && Object.values(processedBy).every((n) => n === 1), "cada job processado exatamente uma vez");
  check((await db.jobs.countDocuments({ status: "done" })) === 8, "os 8 concluídos");
  check(maxRunning === 4, "os 4 workers trabalharam ao mesmo tempo: ninguém esperou ninguém");

  await resetQueue();
  print("[A] o worker 1 pega o job 1 com 1 s de prazo... e morre");
  check((await claimWithLease(1, 1000))._id === 1, "worker 1 ficou com o job 1");
  print("[B] dentro do prazo, o job 1 não é oferecido");
  check((await claimWithLease(2, 1000))._id === 2, "worker 2 recebe o job 2");
  check((await finish(2, 2)).modifiedCount === 1, "worker 2 conclui o job dele");
  print("[C] vencido o prazo, o job 1 volta a ser oferecido");
  await sleep(1100);
  const retaken = await claimWithLease(3, 1000);
  check(retaken._id === 1 && retaken.workerId === 3, "worker 3 retoma o job 1");
  print("[A] o worker 1 'ressuscita' e tenta concluir");
  check((await finish(1, 1)).modifiedCount === 0, "0 documentos modificados: o job já não é dele");
  check((await db.jobs.findOne({ _id: 1 })).attempts === 2, "o job 1 foi entregue duas vezes: o processamento tem de ser idempotente");
};
main(); // o mongosh espera a promise da última linha do arquivo
