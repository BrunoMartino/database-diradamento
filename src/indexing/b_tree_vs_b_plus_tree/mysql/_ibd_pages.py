"""Lê o arquivo .ibd de uma tabela InnoDB e conta as páginas de cada índice por nível.

O InnoDB não mostra por SQL o nível de uma página nem o ponteiro para a
página vizinha. Os dois estão no cabeçalho de cada página do arquivo da
tabela, e este script lê só esses cabeçalhos:

    bytes 8-11   número da página anterior no mesmo nível (FIL_PAGE_PREV)
    bytes 12-15  número da próxima página no mesmo nível (FIL_PAGE_NEXT)
    bytes 24-25  tipo da página (17855 = página de índice)
    bytes 54-55  registros na página
    bytes 64-65  nível na árvore (0 = folha)
    bytes 66-73  id do índice

Para cada índice e nível imprime quantas páginas existem e quantas são
alcançadas partindo da primeira (a que não tem anterior) e seguindo só o
ponteiro para a próxima. Se os dois números batem, o nível é uma lista ligada.

Não roda sozinho: precisa do arquivo da tabela, que está dentro do container.
Vale para tabela recém-carregada e já gravada em disco, o que o 00_setup.sql
garante para bpt_1m com FLUSH TABLES ... FOR EXPORT. Página liberada continua
no arquivo com o conteúdo antigo e entra na contagem: acontece depois de
DELETE e com a cópia da raiz que o CREATE INDEX deixa para trás ao construir
um índice em tabela já carregada.

    docker compose exec -T mysql cat /var/lib/mysql/lab/bpt_1m.ibd \
        | python3 src/indexing/b_tree_vs_b_plus_tree/mysql/_ibd_pages.py

O id de cada índice está em information_schema.INNODB_INDEXES (INDEX_ID).
"""

import struct
import sys
from collections import defaultdict

PAGE_SIZE = 16384  # innodb_page_size padrão
FIL_PAGE_INDEX = 17855
NO_PAGE = 0xFFFFFFFF

data = sys.stdin.buffer.read()
pages = {}  # número da página -> (id do índice, nível, anterior, próxima, registros)
for offset in range(0, len(data) - PAGE_SIZE + 1, PAGE_SIZE):
    page = data[offset : offset + PAGE_SIZE]
    number, previous, following = struct.unpack(">III", page[4:16])
    if struct.unpack(">H", page[24:26])[0] != FIL_PAGE_INDEX:
        continue
    records = struct.unpack(">H", page[54:56])[0]
    level = struct.unpack(">H", page[64:66])[0]
    index_id = struct.unpack(">Q", page[66:74])[0]
    pages[number] = (index_id, level, previous, following, records)

levels = defaultdict(lambda: defaultdict(list))
for number, (index_id, level, *_rest) in pages.items():
    levels[index_id][level].append(number)

for index_id in sorted(levels):
    print(f"índice {index_id}")
    for level in sorted(levels[index_id], reverse=True):
        numbers = levels[index_id][level]
        records = sum(pages[n][4] for n in numbers)
        # Segue a corrente a partir de cada página sem anterior e fica com a mais longa.
        reached = 0
        for current in (n for n in numbers if pages[n][2] == NO_PAGE):
            length = 0
            while current != NO_PAGE and current in pages and length < len(numbers):
                length += 1
                current = pages[current][3]
            reached = max(reached, length)
        print(f"  nível {level}: {len(numbers):>6} páginas, {records:>8} registros, "
              f"{reached:>6} alcançadas seguindo o ponteiro para a próxima")
