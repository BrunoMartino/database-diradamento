// Paginação · MongoDB · 03: delete e insert no meio da paginação
//
// skip conta posições, e posição muda quando a coleção muda. Entre a
// página 1 e a página 2:
//   um delete num documento já visto puxa todos uma posição para cima: um
//     documento que estava na página 2 sobe para a página 1 e nunca é lido;
//   um insert no topo (feed do mais novo para o mais antigo) empurra todos
//     uma posição para baixo: o último da página 1 volta na página 2.
// Cursor guarda o valor do último documento visto, não a posição, e não
// sofre de nenhum dos dois.
//
// Pressupõe 00_setup.js.
// Rodar: tools/run src/performance/pagination/mongodb/03_changes_during_paging.js

const check = (ok, msg) => { if (!ok) throw new Error("não confere: " + msg); print("    ✔ " + msg); };
const ids = (cursor) => cursor.toArray().map((doc) => doc._id);
const bySkip = (direction, skipped) => ids(db.posts.find({}, { _id: 1 }).sort({ _id: direction }).skip(skipped).limit(10));

const removed = db.posts.findOne({ _id: 5 }); // guardado para devolver no fim
try {
  print("[A] página 1 por skip");
  const page1 = bySkip(1, 0);
  print("    " + page1.join(", "));

  print("[B] enquanto A lê a página 1, alguém apaga o post 5");
  db.posts.deleteOne({ _id: 5 });

  print("[A] página 2 por skip(10)");
  const page2BySkip = bySkip(1, 10);
  print("    " + page2BySkip.join(", "));
  check(page2BySkip[0] === 12, "começa no 12: o post 11 subiu para a página 1 e ficou sem ser lido");

  print("[A] página 2 por cursor (_id > 10, o último visto)");
  const page2ByCursor = ids(db.posts.find({ _id: { $gt: page1[page1.length - 1] } }, { _id: 1 }).sort({ _id: 1 }).limit(10));
  print("    " + page2ByCursor.join(", "));
  check(page2ByCursor[0] === 11, "começa no 11: nada se perde");

  print("[A] feed do mais novo para o mais antigo, página 1 por skip");
  const newest1 = bySkip(-1, 0);
  print("    " + newest1.join(", "));

  print("[B] chega um post novo");
  db.posts.insertOne({ _id: 1000001, author_id: 1, title: "Post 1000001", body: "x".repeat(128), created_at: new Date("2027-11-26T10:40:00Z") });

  print("[A] página 2 por skip(10)");
  const newest2BySkip = bySkip(-1, 10);
  print("    " + newest2BySkip.join(", "));
  check(newest2BySkip[0] === newest1[newest1.length - 1], "começa no 999991, que já tinha vindo na página 1");

  print("[A] página 2 por cursor (_id < 999991, o último visto)");
  const newest2ByCursor = ids(db.posts.find({ _id: { $lt: newest1[newest1.length - 1] } }, { _id: 1 }).sort({ _id: -1 }).limit(10));
  print("    " + newest2ByCursor.join(", "));
  check(newest2ByCursor[0] === 999990, "começa no 999990, sem repetir");
} finally {
  // devolve a coleção ao estado da carga
  db.posts.deleteOne({ _id: 1000001 });
  db.posts.replaceOne({ _id: 5 }, removed, { upsert: true });
}
check(db.posts.countDocuments({}) === 1000000, "a coleção voltou a ter 1000000 documentos");
