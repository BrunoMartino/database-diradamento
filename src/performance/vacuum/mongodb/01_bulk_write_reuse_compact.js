// VACUUM · MongoDB · 01: escrita em massa, reuso de espaço e compact
//
// O mesmo roteiro do Experimento 1 do PostgreSQL, numa cópia de 1 milhão
// de documentos. O WiredTiger não altera o bloco no lugar: grava blocos
// novos e, no checkpoint seguinte, os antigos ficam livres para reuso
// DENTRO do arquivo. O arquivo não diminui sozinho; quem devolve espaço ao
// sistema operacional é o comando compact.
//   size             tamanho lógico dos documentos, sem compressão
//   storageSize      tamanho do arquivo da coleção no disco
//   freeStorageSize  espaço livre dentro do arquivo, reutilizável
//   totalIndexSize   tamanho dos arquivos de índice
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/vacuum/mongodb/01_bulk_write_reuse_compact.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const megabytes = (bytes) => (bytes / 1024 / 1024).toFixed(1);

db.grades_churn.drop();
db.grades.aggregate([{ $match: { _id: { $lte: 1000000 } } }, { $out: "grades_churn" }]);
db.grades_churn.createIndex({ g: 1 });

// Uma linha por passo. fsync força um checkpoint: é nele que os blocos
// antigos são liberados. Sozinho, o checkpoint acontece a cada syncdelay
// segundos (60 por padrão).
const syncdelay = db.adminCommand({ getParameter: 1, syncdelay: 1 }).syncdelay;
check(syncdelay === 60, "o intervalo padrão entre checkpoints (syncdelay) é de 60 segundos");
const steps = [];
const record = (label) => {
  db.adminCommand({ fsync: 1 });
  const stats = db.grades_churn.aggregate([{ $collStats: { storageStats: {} } }]).toArray()[0].storageStats;
  steps.push({ label, count: stats.count, size: stats.size, storageSize: stats.storageSize,
               freeStorageSize: stats.freeStorageSize, totalIndexSize: stats.totalIndexSize });
};

record("início");
db.grades_churn.updateMany({ _id: { $lte: 300000 } }, { $inc: { g: 1 } });
record("update em 300 mil documentos");
db.grades_churn.updateMany({ _id: { $gt: 300000, $lte: 600000 } }, { $inc: { g: 1 } });
record("update em outros 300 mil");
db.grades_churn.deleteMany({ _id: { $lte: 500000 } });
record("delete de 500 mil documentos");
db.grades.aggregate([{ $match: { _id: { $lte: 250000 } } }, { $merge: { into: "grades_churn" } }]);
record("insert de 250 mil documentos");
// No primário de um replica set o compact exige force: true.
try {
  db.runCommand({ compact: "grades_churn" });
  check(false, "o compact sem force deveria ter sido recusado");
} catch (error) {
  check(/force:true/.test(error.message), "sem force: true o compact é recusado no primário de um replica set");
}
// freeSpaceTargetMB é o mínimo de espaço recuperável, por arquivo, para o
// compact agir (20 MB por padrão, pela documentação). Aqui: 1 MB.
const compacted = db.runCommand({ compact: "grades_churn", force: true, freeSpaceTargetMB: 1 });
record("compact");

print("    passo                         | documentos | size (MB) | storageSize (MB) | freeStorageSize (MB) | totalIndexSize (MB)");
steps.forEach((step) => print(
  `    ${step.label.padEnd(29)} | ${String(step.count).padStart(10)} | ${megabytes(step.size).padStart(9)} | ` +
  `${megabytes(step.storageSize).padStart(16)} | ${megabytes(step.freeStorageSize).padStart(20)} | ${megabytes(step.totalIndexSize).padStart(19)}`));
print(`    compact devolveu ${megabytes(compacted.bytesFreed)} MB ao sistema operacional`);

const [start, updated, updatedAgain, deleted, inserted, afterCompact] = steps;
check(updated.size === start.size && updated.storageSize > start.storageSize && updated.freeStorageSize > 0,
  "update de 30%: o tamanho lógico não muda, o arquivo cresce e aparece espaço livre dentro dele");
check(updatedAgain.storageSize - updated.storageSize < updated.storageSize - start.storageSize,
  "o segundo update de 30% fez o arquivo crescer menos que o primeiro: reusou o espaço livre");
check(deleted.size < start.size * 0.51 && deleted.storageSize >= updatedAgain.storageSize,
  "delete de metade dos documentos: o tamanho lógico cai pela metade, o arquivo não diminui");
check(inserted.freeStorageSize < deleted.freeStorageSize
  && inserted.storageSize - deleted.storageSize < (deleted.freeStorageSize - inserted.freeStorageSize),
  "insert seguinte: gravado no espaço livre de dentro do arquivo, que diminuiu");
check(compacted.bytesFreed > 0 && afterCompact.storageSize + afterCompact.totalIndexSize < inserted.storageSize + inserted.totalIndexSize,
  "compact: os arquivos da coleção e dos índices, somados, diminuíram no disco");

db.grades_churn.drop();
