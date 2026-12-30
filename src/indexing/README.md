# Indexing

Guia de indexação: o que fazer, como fazer, quando fazer e quando pedir autorização ao desenvolvedor antes de criar, mudar ou remover um índice. Cada tema é uma pasta, com o texto de estudo do tema e exemplos executados em PostgreSQL, MySQL e MongoDB.

## Por onde começar

| Situação | O que fazer | Tema |
| --- | --- | --- |
| Consulta lenta por filtro | Olhe a distribuição real dos valores e crie index se o resultado é uma ou poucas linhas. Confira no plano o que o banco fez com ele | [`when_to_use_indexing`](./when_to_use_indexing) |
| Consulta que ficou lenta depois de uma carga grande | Atualize as estatísticas antes de mexer em index: `ANALYZE` no PostgreSQL, `ANALYZE TABLE` no MySQL | [`when_to_use_indexing`](./when_to_use_indexing) |
| Filtro, ou filtro + ordenação, em várias colunas | Crie um index composto, na ordem igualdade, ordenação, faixa. O padrão é implementar e avisar o desenvolvedor | [`composite_indexes`](./composite_indexes) |
| Poucas linhas quentes numa tabela grande | Mapeie a hot query, avise o desenvolvedor e sugira o index parcial. Nunca implemente sem autorização. O MySQL não tem index parcial | [`partial_indexes`](./partial_indexes) |
| Escolher a chave primária | Prefira chave estreita. No InnoDB a PK vai dentro de todo índice secundário: a escolha dela é crítica, e não se atualiza PK | [`mysql_indexing`](./mysql_indexing), [`b_tree_vs_b_plus_tree`](./b_tree_vs_b_plus_tree) |
| Tabela com muitos índices e muita escrita | Conte o custo: no PostgreSQL todo índice aponta para a linha, e atualizar uma linha envolve avisar todos os índices | [`postgres_indexing`](./postgres_indexing) |
| Tabela que apaga muito | Apagar linhas não devolve o espaço do índice. Veja o que cada banco faz com a página que esvazia e como compactar | [`b_tree_step_by_step`](./b_tree_step_by_step) |
| Entender o que o `CREATE INDEX` constrói | Trate o índice como uma árvore larga e baixa: cada nó é uma página com centenas de chaves, e descer um nível é um I/O | [`b_tree_vs_b_plus_tree`](./b_tree_vs_b_plus_tree), [`b_tree_step_by_step`](./b_tree_step_by_step) |
| Índice no MongoDB | Veja onde ele guarda cada índice, para onde aponta e o que custa em cada escrita e leitura. É um tema sem rascunho, complemento do repositório | [`mongodb_indexing`](./mongodb_indexing) |

Para ler o plano que confirma cada decisão, ver [`performance/explain`](../performance/explain) e [`performance/explain_analyze`](../performance/explain_analyze).

## Regras do assunto

Valem para qualquer índice, em qualquer tema desta pasta. As regras numeradas são as "Regras principais na construção de indexes", de [`when_to_use_indexing`](./when_to_use_indexing), onde estão as medições.

### O padrão

- **Seletividade manda:** é a conclusão das sete regras.
- **Regra 1.** Indexes são montados sempre na seguinte ordem: igualdade (equals), depois ordenação (sort), depois faixa (ranges).
- **Regra 2.** Um index composto é melhor que 7 indexes simples na consulta para a qual foi desenhado (no PostgreSQL 16, 23 páginas lidas sem sort contra 303 com sort). Ele não atende consulta fora do prefixo.
- **Regra 4.** Todo index custa em escrita, mas por linha inserida é ínfimo quando comparado com custo de leitura; prefira pagar o custo de escrita para mais consistência de leitura e dados no seu banco. No insert inteiro o custo aparece: no PostgreSQL 16, 100.000 linhas levaram 270 ms sem index secundário, 494 ms com 1 e 1.379 ms com 7.
- **Regra 5.** Index brilha quando seu resultado é uma ou poucas linhas (alta seletividade).
- **Regra 6.** Quanto mais linhas retorna, é melhor trocar para index composto, ou indexes combinados, ou fazer full table scan diretamente; não crie indexes densos, longos ou com muitas rows de resposta.
- **Regra 7.** Antes de criar indexes sempre olhamos a distribuição real dos valores (`ANALYZE` ou `VACUUM` no PostgreSQL); index onde o valor domina a tabela é um peso morto no PostgreSQL, que o ignora na busca desse valor, deixa essa busca mais lenta que a varredura no MySQL e no MongoDB, que o usam, e ainda desperdiça custo em escrita.
- **Estatísticas.** Depois de carga grande ou ao perder performance, atualizar as estatísticas: `ANALYZE` no PostgreSQL (vacuum antes, quando cabível), gather statistics no Oracle.
- **Index composto** ([`composite_indexes`](./composite_indexes)). Diferente de partial indexing, o padrão é implementar por default: ao mapear queries que filtram ou ordenam por mais de uma coluna, criar o composite quando houver ganho significativo de performance e oportunidade para isso, e avisar o desenvolvedor do que foi criado. O ganho tem que aparecer no plano (`EXPLAIN`), não ser presumido.
- **Hot queries** ([`partial_indexes`](./partial_indexes)). Partial indexing funciona muito bem quando temos conhecimento e controle das "hot queries" que são usadas no banco, e por isso esse tipo de monitoramento passa a ser crítico para a otimização, principalmente armazenando isso em logs.
- **Chave primária no InnoDB** ([`mysql_indexing`](./mysql_indexing)). Se você atualizar o valor da PK, todos os índices secundários precisam ser atualizados, porque todos guardam esse valor. Não atualize PK no InnoDB.
- **B-tree ou B+ tree** ([`b_tree_vs_b_plus_tree`](./b_tree_vs_b_plus_tree)). B+ tree praticamente sempre vence; B-tree pura quase não é usada atualmente, mas é mais simples de implementar e lida bem com quantidades altas de dados, e reservamos B+ tree para quantidades enormes de dados e que requerem muita otimização de leitura. Essa escolha é de quem implementa a própria estrutura: para quem escreve `CREATE INDEX` ela não existe, porque o índice `btree` do PostgreSQL e o do InnoDB já são B+ tree com qualquer volume.

### O que exige perguntar ao desenvolvedor

- **Regra 3.** Partial + covering: são menores, pulam muitas linhas, mas dependem de conhecimento do negócio; fazer só com consentimento do desenvolvedor.
- **Index parcial** ([`partial_indexes`](./partial_indexes)). Diferente de composite indexing, o padrão é mapear hot queries quando houver, avisar o desenvolvedor e sugerir o partial indexing, nunca implementar sem autorização. Partial indexing só pode ser usado em hot queries estáveis, com pouca ou nenhuma probabilidade de mudança, ou quando é solicitado pelo UX, de forma que o próprio UX ou regra de negócio não venha a matar o partial indexing, direcionando o usuário para queries sem cobertura ou que obrigue a query otimizada atual a mudar de forma significativa.
- **Index composto fora do default** ([`composite_indexes`](./composite_indexes)). Seguem a regra geral de perguntar ao desenvolvedor: remover um índice existente que ficou redundante, composto com mais de três colunas, e tabela de escrita intensa com leitura rara.
- **Regra geral.** O que faltar em instruções implícitas ou explícitas nos docs de features deve ser sempre perguntado diretamente ao desenvolvedor como resolver.

## Temas

- **[Quando usar índice](./when_to_use_indexing)**: decidir se um índice vale a pena antes de criá-lo; quem decide usá-lo é o planner, com o que sabe sobre os dados.
- **[B-tree vs. B+ tree](./b_tree_vs_b_plus_tree)**: a árvore por trás do índice e a diferença entre as duas.
- **[B-tree passo a passo](./b_tree_step_by_step)**: busca, inserção com split e deleção com borrow e merge, operação por operação.
- **[Indexação no PostgreSQL](./postgres_indexing)**: todo índice aponta direto para a linha no heap.
- **[Indexação no MySQL (InnoDB)](./mysql_indexing)**: a tabela é o índice da primary key, e o índice secundário aponta para a PK.
- **[Indexação no MongoDB](./mongodb_indexing)**: onde o MongoDB guarda cada índice e para onde ele aponta.
- **[Índices parciais](./partial_indexes)**: indexar só as linhas que as consultas quentes buscam.
- **[Índices compostos](./composite_indexes)**: um índice só para a consulta que filtra ou ordena por mais de uma coluna.
