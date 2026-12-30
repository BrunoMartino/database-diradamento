# B-tree passo a passo: construir, organizar e deletar nós — Indexing

## Intenção

*Acompanhar o algoritmo da B-tree operação por operação (busca, inserção com split, deleção com borrow e merge) e saber o que ele custa em cada índice que você cria.*

---

## Regra de conduta

### O que fazer

- Trate todo índice criado com `CREATE INDEX` como uma B-tree de nós largos: cada nó é uma página do banco, guarda centenas de chaves, e cada busca lê uma página por nível.
- Conte o custo de escrita antes de criar um índice: cada `INSERT` pode dividir uma página (split) em cada índice da tabela, e apagar linhas não devolve o espaço do índice.
- Ao explicar ou estimar uma B-tree, use a regra geral, não os números do exemplo: o máximo de chaves por nó é o que cabe na página, e o mínimo é sempre a metade do máximo.

### Como fazer

- **Estimar a altura.** Máximo de chaves por nó = tamanho da página ÷ tamanho da chave. No PostgreSQL cabem 407 chaves `bigint` numa página de 8 KB, e 200.000 chaves ficam em 3 níveis ([`postgresql/01_search.sql`](./postgresql/01_search.sql)).
- **Olhar as páginas de um índice.** No PostgreSQL, com a extensão `pageinspect` ([`postgresql/02_leaf_split.sql`](./postgresql/02_leaf_split.sql)). No MySQL, com `information_schema.INNODB_BUFFER_PAGE` ([`mysql/01_split_and_new_level.sql`](./mysql/01_split_and_new_level.sql)). O MongoDB só mostra contadores ([`mongodb/01_splits_and_deletes.js`](./mongodb/01_splits_and_deletes.js)).
- **Escolher a chave.** Chave estreita põe mais chaves por página e deixa a árvore mais baixa. Chave crescente enche as páginas; chave aleatória divide páginas ao meio e deixou 22% mais folhas no PostgreSQL e 39% mais no InnoDB para os mesmos dados ([`postgresql/03_root_split_new_level.sql`](./postgresql/03_root_split_new_level.sql), [`mysql/01_split_and_new_level.sql`](./mysql/01_split_and_new_level.sql)).
- **Compactar depois de apagar muito.** No PostgreSQL, `REINDEX`: o `VACUUM` tira as entradas, mas só retira da árvore a página que ficou totalmente vazia ([`postgresql/04_delete_and_vacuum.sql`](./postgresql/04_delete_and_vacuum.sql)). No InnoDB as páginas se juntam sozinhas na purga, e `OPTIMIZE TABLE` devolve o espaço ([`mysql/02_delete_and_merge.sql`](./mysql/02_delete_and_merge.sql)).

### Quando fazer

- Estime a altura e o custo de split ao desenhar um índice novo ou ao escolher o tipo da chave.
- Olhe as páginas quando um índice ficou grande demais para o que guarda. Depois de apagar 90% das linhas de forma espalhada, o índice do PostgreSQL continuou com as mesmas 547 folhas, cada uma com 17 a 38 itens de 407 possíveis.

### Quando pedir autorização ao desenvolvedor

- Antes de rodar `REINDEX` ou `OPTIMIZE TABLE` fora de um banco de teste: reconstruir índice é manutenção, não parte de uma feature.
- Antes de trocar o tipo ou a forma de gerar uma chave que já existe.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

> Os exemplos numéricos deste tema seguem um modelo didático: **máximo de 4 chaves por nó, mínimo de 2**. Esses dois números são só do exemplo. Na prática um nó guarda centenas de chaves, e o mínimo é sempre a metade do máximo.

## 1. A motivação: comparação é barata, buscar nó é caro

Na árvore binária de busca (BST), cada nó tem 1 chave e 2 filhos; cada comparação descarta metade do espaço. A pergunta de partida: se descartar metade é bom, por que não descartar mais? Nó com 2 chaves cria **3 faixas** (menor que a primeira, entre as duas, maior que a segunda) e a árvore fica mais rasa: menos nós visitados, ao custo de mais comparações por nó.

A troca vale porque os custos são assimétricos: **comparar chave no processador é quase grátis; buscar um nó novo no disco é caro** (a CPU fica esperando). Então compensa comparar muito dentro do nó já carregado para visitar poucos nós. É por isso que B-tree domina banco de dados e sistema de arquivos: nó largo = página de disco bem aproveitada.

```mermaid
flowchart TD
    subgraph BST["BST: 1 chave, 2 faixas por nó"]
        A["[50]"] --> A1["< 50"]
        A --> A2["> 50"]
    end
    subgraph BT["B-tree: k chaves, k+1 faixas por nó"]
        B["[30 | 50 | 70]"] --> B1["< 30"]
        B --> B2["30–50"]
        B --> B3["50–70"]
        B --> B4["> 70"]
    end
```

## 2. As regras do jogo

| Regra | Em qualquer B-tree | No exemplo deste tema |
|---|---|---|
| Máximo de chaves por nó | Escolha de projeto; na prática, centenas | 4 |
| Mínimo de chaves por nó | Metade do máximo | 2 |
| Ocupação válida | Entre metade cheio e cheio | 2, 3 ou 4 chaves |
| Filhos de nó interno com k chaves | k + 1 | 2–4 chaves → 3–5 filhos |
| Folhas | Todas no mesmo nível, sempre | Todas no mesmo nível, sempre |
| Raiz | A exceção: pode ter menos que o mínimo | Ex.: 1 chave |

As chaves dentro do nó são **separadores ordenados**: cada filho guarda a faixa entre dois separadores vizinhos. A regra do mínimo (metade cheio) é o que garante as duas coisas ao mesmo tempo: bom aproveitamento do espaço e folga para inserir sem reestruturar toda hora.

O 4 e o 2 não são da B-tree, são do exemplo: foram escolhidos para a árvore caber num desenho. O que vale para qualquer B-tree é a proporção: **o mínimo é sempre a metade do máximo**. É essa metade que mantém a árvore balanceada quando split e merge se repetem nível a nível, sem deixá-la crescer níveis demais:

- no **split**, o nó cheio recebe mais uma chave, a do meio sobe e as outras se dividem em dois nós com metade cada um: os dois já nascem no mínimo (seção 4);
- no **merge**, um nó que caiu abaixo do mínimo, um irmão no mínimo e o separador do pai cabem juntos num nó só (seção 5);
- como todo nó tem pelo menos metade das chaves, todo nó interno tem pelo menos metade dos filhos, e a altura continua pequena com qualquer quantidade de chaves (seção 6).

> Complemento, medido em [`postgresql/02_leaf_split.sql`](./postgresql/02_leaf_split.sql) e [`mysql/01_split_and_new_level.sql`](./mysql/01_split_and_new_level.sql): numa página de 8 KB do PostgreSQL cabem 407 chaves `bigint`, e o split no meio da árvore dividiu uma folha em 203 e 204. Numa página de 16 KB do InnoDB cabem 320 linhas de 47 bytes, e o primeiro split dividiu em 160 e 161.

## 3. Busca

Começa na raiz, compara com as chaves do nó: achou, acabou; não achou, desce pelo filho da faixa onde a chave se encaixa (esquerda se menor que todas, direita se maior que todas, ou o filho entre os dois separadores que a cercam). Repete até achar ou chegar numa folha sem a chave. Como cada nível corta o espaço em k+1 faixas, poucos nós são examinados mesmo com milhões de chaves.

## 4. Inserção

### Caso simples: cabe na folha

Toda inserção desce pelos separadores até uma **folha** e entra em ordem dentro dela. Se a folha não está cheia, acabou. É o caso da maioria das inserções, justamente porque os nós vivem entre metade cheios e cheios.

### Overflow: split + promoção da chave do meio

Folha cheia (4 chaves, no exemplo) recebendo a quinta: ela se divide em dois nós respeitando o mínimo, e a **chave do meio sobe** para o pai como novo separador. Funciona porque tudo no nó esquerdo é menor que a chave do meio, e tudo no direito é maior.

Exemplo: raiz `[10 | 20 | 30 | 40]`, inserir 50.

```mermaid
flowchart TD
    subgraph Antes["Antes: folha cheia, chega o 50"]
        A["[10 | 20 | 30 | 40] + 50"]
    end
    subgraph Depois["Depois: split, 30 promovido"]
        R["[30]"] --> L["[10 | 20]"]
        R --> D["[40 | 50]"]
    end
    Antes --> Depois
```

### Split recursivo e split da raiz

Se o pai também estiver cheio, a promoção transborda o pai, que se divide e promove a chave do meio dele, recursivamente, nível a nível. Se quem transborda é a **raiz**, ela se divide e nasce uma raiz nova com a chave promovida. Esse é o **único momento em que a árvore ganha altura**, e como a altura cresce por cima, todas as folhas descem juntas e continuam no mesmo nível. É assim que o balanceamento se mantém sem nenhum rebalanceamento global.

```mermaid
flowchart TD
    A[Desce até a folha certa] --> B{Folha tem espaço?}
    B -->|Sim| C[Insere em ordem. Fim]
    B -->|Não, overflow| D[Split: dois nós +<br/>chave do meio sobe]
    D --> E{Pai tem espaço?}
    E -->|Sim| F[Chave vira separador no pai. Fim]
    E -->|Não| G[Split do pai, promove de novo]
    G --> E
    G -.->|chegou na raiz| H[Nova raiz:<br/>árvore ganha 1 nível]
```

## 5. Deleção

### Caso simples: sobra o mínimo

Remove a chave do nó; se ele continua com pelo menos o mínimo (2 chaves, no exemplo), nada mais acontece. Ex.: folha `[40 | 50 | 60]`, remover 50 → `[40 | 60]`.

### Underflow com irmão folgado: borrow, rotação pelo pai

Nó no mínimo perde uma chave e cai abaixo do permitido. Se um irmão tem chave sobrando, empresta, mas **não** movendo a chave direto do irmão para o nó deficiente, porque isso quebraria o separador no pai. A rotação correta: **o separador do pai desce** para o nó deficiente, e a **chave extrema do irmão sobe** para virar o novo separador.

Exemplo: pai `[30]`, esquerda `[10 | 20]`, direita `[40 | 50 | 60]`. Remover 10 deixa a esquerda com `[20]`, abaixo do mínimo.

```mermaid
flowchart TD
    subgraph Antes["Antes: remover 10"]
        P1["[30]"] --> L1["[10 | 20]"]
        P1 --> R1["[40 | 50 | 60]"]
    end
    subgraph Depois["Depois: 30 desce, 40 sobe"]
        P2["[40]"] --> L2["[20 | 30]"]
        P2 --> R2["[50 | 60]"]
    end
    Antes --> Depois
```

Confira a ordenação: esquerda toda < 40, direita toda > 40, mínimos respeitados. A rotação preserva as faixas porque o separador antigo (30) é maior que tudo na esquerda e menor que a nova chave do pai (40).

### Underflow sem irmão folgado: merge

Se os irmãos também estão no mínimo, ninguém pode emprestar. Então **funde**: nó deficiente + irmão + separador do pai viram um nó só (cheio, no limite). O pai perde uma chave, e se ele cair abaixo do mínimo, o mesmo raciocínio se repete um nível acima: borrow se der, merge se não der, até a raiz. Se a raiz esvaziar no processo, ela some e a árvore **perde** um nível: o espelho do split da raiz.

Exemplo: pai `[30 | 70]`, nó deficiente `[20]`, irmão `[40 | 50]` no mínimo. Merge de `[20] + 30 + [40 | 50]`:

```mermaid
flowchart TD
    subgraph Antes["Antes: irmão no mínimo, sem borrow"]
        P1["[30 | 70]"] --> L1["[20] ⚠"]
        P1 --> M1["[40 | 50]"]
        P1 --> R1["[80 | 90]"]
    end
    subgraph Depois["Depois: merge, pai perde o 30"]
        P2["[70]"] --> L2["[20 | 30 | 40 | 50]"]
        P2 --> R2["[80 | 90]"]
    end
    Antes --> Depois
```

### Deletar separador interno: predecessor ou sucessor

Se a chave removida está no meio da árvore, separando duas subárvores, precisa entrar um separador novo que continue maior que tudo à esquerda e menor que tudo à direita. Só há duas candidatas:

- **Predecessor:** a maior chave da subárvore esquerda;
- **Sucessor:** a menor chave da subárvore direita.

A escolhida sobe para o lugar do separador e é removida do nó de origem. Se esse nó cair abaixo do mínimo, corrige com borrow ou merge, como nos casos acima. Na prática, escolhe-se o lado que tem folga, para evitar a correção.

```mermaid
flowchart TD
    A[Remover a chave] --> B{Está numa folha?}
    B -->|Não, é separador| C[Sobe predecessor ou sucessor<br/>e remove dele na origem]
    B -->|Sim| D[Remove da folha]
    C --> E{Nó de origem<br/>≥ mínimo?}
    D --> E
    E -->|Sim| F[Fim]
    E -->|Não, underflow| G{Irmão tem<br/>chave sobrando?}
    G -->|Sim| H[Borrow: separador desce,<br/>extrema do irmão sobe]
    G -->|Não| I[Merge: nó + irmão + separador]
    I --> J{Pai ≥ mínimo?}
    J -->|Não| G
    J -->|Sim| F
    H --> F
```

## 6. Por que isso é eficiente

- **Poucos nós por operação:** altura pequena mesmo com muitos nós. Na notação formal, O(log_m n) níveis, com m = filhos por nó. Com m na casa das centenas, bilhões de chaves ficam a 3–4 níveis.
- **Reestruturação é exceção:** split e merge só em overflow e underflow, e propagam no máximo até a raiz. A regra metade-cheio garante folga para o caso comum ser só "insere na folha".
- **Altura só muda na raiz:** cresce no split da raiz, encolhe quando o merge esvazia a raiz. Folhas sempre alinhadas, sem ramo degenerado.

## 7. Onde isso aparece

Bancos de dados e sistemas de arquivos: qualquer lugar onde o dado mora em disco e buscar nó é a operação cara. É a estrutura por trás do índice que você cria com `CREATE INDEX`.

Conexão com os outros temas de indexação:

- Este tema mostra a B-tree "pura", com valor junto da chave em qualquer nó. Na prática, PostgreSQL e InnoDB usam a variante **B+**: valor só nas folhas, internos só com separadores e folhas ligadas. O split é o mesmo algoritmo, e muda onde o valor mora. Na deleção os dois são mais frouxos que o algoritmo: nenhum faz borrow, o InnoDB faz merge quando a página cai abaixo de 50% e o PostgreSQL só retira a página que ficou totalmente vazia, sem perder nível ([`postgresql/04_delete_and_vacuum.sql`](./postgresql/04_delete_and_vacuum.sql), [`mysql/02_delete_and_merge.sql`](./mysql/02_delete_and_merge.sql)). Ver [`b_tree_vs_b_plus_tree`](../b_tree_vs_b_plus_tree).
- O "máximo de chaves" aqui é 4 por didática; no banco, quem define é o tamanho da página (8 KB no PostgreSQL) dividido pelo tamanho da chave. Chave larga, menos chaves por nó, árvore mais alta.
- Split e merge são o custo de escrita do índice: cada `INSERT` pode disparar a cascata do diagrama, em cada índice da tabela. É o mecanismo concreto por trás do "índice demais degrada escrita". Ver [`when_to_use_indexing`](../when_to_use_indexing).

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos repetem cada operação num índice de verdade e olham as páginas dele: com a extensão `pageinspect` no PostgreSQL e com `information_schema.INNODB_BUFFER_PAGE` no MySQL. O MongoDB não mostra as páginas do índice, só contadores do WiredTiger.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 (WiredTiger) |
| --- | --- | --- | --- |
| Busca | Uma página por nível: 3 páginas para achar uma chave entre 200.000 | 1 descida por busca | 1 descida por busca |
| Chaves por página | 407 `bigint` em 8 KB | 320 linhas de 47 bytes por folha, ou 928 separadores por página interna, em 16 KB | Não exposto |
| Split | No meio da árvore: metade / metade (203 e 204). Na ponta direita, com chave crescente: 90% / 10%. O separador sobe como cópia | A primeira divisão é ao meio (160 / 161); com chave crescente as folhas seguintes enchem até 320 linhas. A raiz não muda de endereço | Contadores de split sobem; páginas não são visíveis |
| A árvore ganha nível | Só no split da raiz: em 200.000 inserções, nas chaves 408 e 149.370 | Só no split da raiz: na 321ª linha e entre 290.000 e 300.000 linhas | Profundidade 2 com 200.000 chaves inseridas |
| Ordem de inserção | Crescente: 547 folhas, 90% cheias. Aleatória: 665 folhas, 74% cheias | Crescente: 626 folhas de 320 linhas. Aleatória: 870 folhas, 230 linhas em média | Não exposto |
| Quando a remoção acontece | No `VACUUM`, não no `DELETE` | Na purga em segundo plano, depois do `COMMIT` | Não exposto |
| Borrow (pegar emprestado do irmão) | Não faz | Não faz | Não observável |
| Merge de páginas meio vazias | Não faz. Só retira página totalmente vazia | Faz, abaixo de `MERGE_THRESHOLD` (50% por padrão), se couber na vizinha | Não observável |
| A árvore perde nível | Não: o nível registrado fica | Sim: a raiz volta a ser folha | A profundidade registrada não diminuiu |
| Espaço depois de apagar | Fica no arquivo, reusado por inserções futuras; `REINDEX` compacta | Fica no arquivo, reusado; `OPTIMIZE TABLE` compacta | Fica no arquivo, marcado para reuso |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Busca | A descida da raiz à folha, uma página por nível | [`01_search.sql`](./postgresql/01_search.sql) | | |
| Split e promoção | A página enche, divide e promove um separador | [`02_leaf_split.sql`](./postgresql/02_leaf_split.sql) | [`01_split_and_new_level.sql`](./mysql/01_split_and_new_level.sql) | [`01_splits_and_deletes.js`](./mongodb/01_splits_and_deletes.js) |
| Split da raiz | A árvore só ganha nível quando a raiz se divide; ordem crescente × aleatória | [`03_root_split_new_level.sql`](./postgresql/03_root_split_new_level.sql) | [`01_split_and_new_level.sql`](./mysql/01_split_and_new_level.sql) | |
| Deleção | O que acontece com a página que fica abaixo da metade | [`04_delete_and_vacuum.sql`](./postgresql/04_delete_and_vacuum.sql) | [`02_delete_and_merge.sql`](./mysql/02_delete_and_merge.sql) | [`01_splits_and_deletes.js`](./mongodb/01_splits_and_deletes.js) |

```bash
tools/run src/indexing/b_tree_step_by_step/postgresql/02_leaf_split.sql
tools/verify src/indexing/b_tree_step_by_step      # todos, com conferência
```

Cada arquivo cria os próprios dados (até 300.000 linhas) e roda sozinho. Os do PostgreSQL usam as extensões `pageinspect` e `pgstattuple`, que vêm com o PostgreSQL e são criadas pelo próprio arquivo. O `mysql/02_delete_and_merge.sql` liga contadores de `information_schema.INNODB_METRICS` que vêm desligados e os deixa ligados.

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com tabelas de até 300.000 linhas. Os 7 exemplos da pasta passam em `tools/verify src/indexing/b_tree_step_by_step`. Nenhum tempo foi medido neste tema: as evidências são páginas, itens por página, níveis e tamanhos. Os exemplos numéricos do modelo de 4 chaves (seções 4 e 5) não têm exemplo executável na pasta.
