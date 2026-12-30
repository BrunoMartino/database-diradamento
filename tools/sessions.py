#!/usr/bin/env python3
"""Executor de cenários de concorrência para PostgreSQL e MySQL.

Um cenário é um arquivo .sql comum em que comentários `-- @nome` dizem em
qual sessão (conexão) cada trecho roda. O executor abre uma conexão por
sessão, envia os trechos na ordem do arquivo, mostra o que cada sessão
recebeu e confere o resultado esperado. Quem não tem o executor pode
seguir o mesmo arquivo à mão, com um terminal por sessão.

Marcadores
    -- @setup                 prepara o cenário (conexão própria, autocommit)
    -- @A                     trecho da sessão A (qualquer nome serve)
    -- @A [expectativas]      trecho com resultado esperado
    -- @paralelo 20           20 conexões rodam o trecho ao mesmo tempo
    -- @paralelo 20 [ok 10]   idem, conferindo quantas terminaram sem erro

Expectativas (separadas por vírgula; valem para o último comando do trecho)
    bloqueia              o comando tem de ficar esperando (lock)
    depois <expectativa>  o que acontece quando o comando bloqueado acorda
    erro <código>         SQLSTATE (PostgreSQL) ou errno (MySQL)
    linhas <n>            linhas devolvidas (SELECT) ou afetadas (escrita); aceita < > <= >= !=
    valor <v>             primeira coluna da primeira linha; aceita < > <= >= !=

Expectativas de @paralelo
    ok <n>                quantas conexões terminaram sem erro
    afetadas <n>          linhas afetadas, somando todas as conexões
    conta <valor> <n>     quantas conexões receberam <valor> na primeira coluna
    erro <código>         pelo menos uma conexão recebeu esse erro

Toda sessão começa em autocommit: transação só existe com BEGIN explícito.
Um trecho pode ter vários comandos (separados por `;` no fim da linha).
`[bloco]` envia o trecho inteiro como um comando só (procedure, função).

Uso
    uv run tools/sessions.py caminho/do/cenario.sql
    uv run tools/sessions.py --engine mysql cenario.sql

O banco é escolhido pelo caminho (.../postgresql/... ou .../mysql/...) ou
por --engine. Conexão: variáveis PG_* e MYSQL_* (padrões do docker-compose).
"""

from __future__ import annotations

import argparse
import os
import queue
import re
import sys
import threading
import time
from dataclasses import dataclass, field

BLOCK_WAIT = float(os.environ.get("SESSIONS_BLOCK_WAIT", "0.8"))  # espera para declarar "bloqueada"
WAKE_WAIT = float(os.environ.get("SESSIONS_WAKE_WAIT", "0.4"))  # folga para um bloqueado acordar
MAX_WAIT = float(os.environ.get("SESSIONS_MAX_WAIT", "120"))  # limite de qualquer comando
MAX_ROWS = 20

MARKER = re.compile(r"^\s*--\s*@(\w+)(?:\s+(\d+))?\s*(?:\[(.*?)\])?\s*(.*)$")
# A vírgula só separa expectativas quando o que vem depois é uma palavra-chave;
# assim o valor esperado pode conter vírgula: [valor (1,182), linhas 1].
EXPECTATION_SPLIT = re.compile(r",\s*(?=(?:bloqueia|depois|erro|linhas|valor|bloco|ok|afetadas|conta)\b)")


# --------------------------------------------------------------------------
# Conexões
# --------------------------------------------------------------------------


def connect(engine: str):
    if engine == "postgresql":
        import psycopg

        return psycopg.connect(
            host=os.environ.get("PG_HOST", "localhost"),
            port=int(os.environ.get("PG_PORT", "55432")),
            user=os.environ.get("PG_USER", "lab"),
            password=os.environ.get("PG_PASSWORD", "lab"),
            dbname=os.environ.get("PG_DATABASE", "lab"),
            autocommit=True,
        )
    import pymysql
    from pymysql.constants import CLIENT

    return pymysql.connect(
        host=os.environ.get("MYSQL_HOST", "127.0.0.1"),
        port=int(os.environ.get("MYSQL_PORT", "53306")),
        user=os.environ.get("MYSQL_USER", "root"),
        password=os.environ.get("MYSQL_PASSWORD", "lab"),
        database=os.environ.get("MYSQL_DATABASE", "lab"),
        autocommit=True,
        client_flag=CLIENT.MULTI_STATEMENTS,
    )


@dataclass
class Outcome:
    """O que um comando devolveu."""

    columns: list[str] = field(default_factory=list)
    rows: list[tuple] = field(default_factory=list)
    rowcount: int = -1
    status: str = ""
    error_code: str | None = None
    error_text: str | None = None
    notices: list[str] = field(default_factory=list)

    @property
    def failed(self) -> bool:
        return self.error_code is not None


def run_statement(engine: str, conn, sql: str) -> Outcome:
    out = Outcome()
    try:
        if engine == "postgresql":
            notices: list[str] = []
            handler = lambda diag: notices.append(f"{diag.severity}: {diag.message_primary}")  # noqa: E731
            conn.add_notice_handler(handler)
            try:
                cur = conn.execute(sql)
                while True:
                    if cur.description:
                        out.columns = [d.name for d in cur.description]
                        out.rows = cur.fetchall()
                        out.rowcount = len(out.rows)
                    elif not out.columns:
                        out.rowcount = cur.rowcount
                    out.status = cur.statusmessage or ""
                    if not cur.nextset():
                        break
            finally:
                conn.remove_notice_handler(handler)
                out.notices = notices
        else:
            cur = conn.cursor()
            cur.execute(sql)
            # CALL devolve o SELECT da procedure e depois um "ok": fica o SELECT.
            while True:
                if cur.description:
                    out.columns = [d[0] for d in cur.description]
                    out.rows = list(cur.fetchall())
                    out.rowcount = len(out.rows)
                elif not out.columns:
                    out.rowcount = cur.rowcount
                if not cur.nextset():
                    break
            cur.close()
    except Exception as exc:  # o erro é um resultado, não uma falha do executor
        if engine == "postgresql":
            out.error_code = getattr(exc, "sqlstate", None) or type(exc).__name__
            diag = getattr(exc, "diag", None)
            out.error_text = (getattr(diag, "message_primary", None) or str(exc)).strip()
        else:
            args = getattr(exc, "args", ())
            out.error_code = str(args[0]) if args else type(exc).__name__
            out.error_text = str(args[1]).strip() if len(args) > 1 else str(exc)
    return out


# --------------------------------------------------------------------------
# Leitura do cenário
# --------------------------------------------------------------------------


@dataclass
class Step:
    session: str
    count: int | None  # só para @paralelo
    expect: list[str]
    note: str
    statements: list[str]
    line: int


def split_statements(body: str) -> list[str]:
    """Separa por `;` no fim da linha, respeitando blocos $$ ... $$."""
    statements, current, in_dollar = [], [], False
    for raw in body.splitlines():
        line = raw.rstrip()
        if not line.strip() or line.strip().startswith("--"):
            continue
        if line.count("$$") % 2 == 1:
            in_dollar = not in_dollar
        current.append(line)
        if line.endswith(";") and not in_dollar:
            statements.append("\n".join(current).rstrip(";").strip())
            current = []
    if current:
        statements.append("\n".join(current).rstrip(";").strip())
    return [s for s in statements if s]


def parse(path: str) -> list[Step]:
    steps: list[Step] = []
    header: tuple | None = None
    body: list[str] = []

    def flush():
        if header is None:
            return
        session, count, expect, note, line = header
        text = "\n".join(body)
        if "bloco" in expect:
            statements = [text.strip().rstrip(";")] if text.strip() else []
        else:
            statements = split_statements(text)
        if statements:
            steps.append(Step(session, count, [e for e in expect if e != "bloco"], note, statements, line))

    with open(path, encoding="utf-8") as fh:
        for number, raw in enumerate(fh, 1):
            match = MARKER.match(raw)
            if match:
                flush()
                session, count, expect, note = match.groups()
                expectations = [e.strip() for e in EXPECTATION_SPLIT.split(expect or "") if e.strip()]
                header = (session, int(count) if count else None, expectations, note.strip(), number)
                body = []
            elif header is not None:
                body.append(raw.rstrip("\n"))
    flush()
    return steps


# --------------------------------------------------------------------------
# Sessões
# --------------------------------------------------------------------------


class Session:
    """Uma conexão com sua própria thread: assim um comando pode ficar bloqueado."""

    def __init__(self, engine: str, name: str):
        self.engine, self.name = engine, name
        self.conn = connect(engine)
        self.jobs: queue.Queue = queue.Queue()
        self.pending: Pending | None = None
        threading.Thread(target=self._loop, daemon=True).start()

    def _loop(self):
        while True:
            job = self.jobs.get()
            if job is None:
                return
            sql, pending = job
            pending.outcome = run_statement(self.engine, self.conn, sql)
            pending.done.set()

    def submit(self, sql: str, expect: list[str], line: int) -> "Pending":
        pending = Pending(self.name, sql, expect, line)
        self.pending = pending
        self.jobs.put((sql, pending))
        return pending

    def close(self):
        self.jobs.put(None)
        try:
            self.conn.close()
        except Exception:
            pass


@dataclass
class Pending:
    session: str
    sql: str
    expect: list[str]
    line: int
    done: threading.Event = field(default_factory=threading.Event)
    outcome: Outcome | None = None
    reported: bool = False


# --------------------------------------------------------------------------
# Saída e conferência
# --------------------------------------------------------------------------


class Report:
    def __init__(self):
        self.checked = 0
        self.failures: list[str] = []

    def fail(self, message: str):
        self.failures.append(message)
        print(f"    ✘ {message}")

    def ok(self, message: str):
        self.checked += 1
        print(f"    ✔ {message}")


def show_sql(session: str, sql: str):
    lines = sql.splitlines()
    print(f"[{session}] {lines[0]}")
    for line in lines[1:]:
        print(f"{' ' * (len(session) + 3)}{line}")


def show_outcome(out: Outcome, indent: str = "    "):
    pad = lambda text: str(text).replace("\n", "\n" + indent)  # noqa: E731
    for notice in out.notices:
        print(f"{indent}{pad(notice)}")
    if out.failed:
        print(f"{indent}ERRO {out.error_code}: {pad(out.error_text)}")
        return
    if out.columns and len(out.columns) == 1 and any("\n" in str(row[0]) for row in out.rows[:MAX_ROWS]):
        # Uma coluna só, com texto de várias linhas (plano em árvore): sem tabela.
        print(indent + out.columns[0])
        print(indent + "-" * len(out.columns[0]))
        for row in out.rows[:MAX_ROWS]:
            print(indent + pad("NULL" if row[0] is None else row[0]))
        print(f"{indent}({len(out.rows)} linha{'s' if len(out.rows) != 1 else ''})")
    elif out.columns:
        table = [out.columns] + [["NULL" if v is None else str(v) for v in row] for row in out.rows[:MAX_ROWS]]
        widths = [max(len(line) for r in table for line in r[i].split("\n")) for i in range(len(out.columns))]
        for i, row in enumerate(table):
            print(indent + pad(" | ".join(cell.ljust(widths[j]) for j, cell in enumerate(row)).rstrip()))
            if i == 0:
                print(indent + "-+-".join("-" * w for w in widths))
        extra = len(out.rows) - MAX_ROWS
        suffix = f" (mais {extra} omitidas)" if extra > 0 else ""
        print(f"{indent}({len(out.rows)} linha{'s' if len(out.rows) != 1 else ''}){suffix}")
    elif out.status:
        print(f"{indent}{out.status}")  # PostgreSQL: "UPDATE 1", "BEGIN", "COMMIT"
    elif out.rowcount > 0:
        print(f"{indent}({out.rowcount} linha{'s' if out.rowcount != 1 else ''} afetada{'s' if out.rowcount != 1 else ''})")
    else:
        print(f"{indent}ok")


def compare(actual: str, wanted: str) -> bool:
    match = re.match(r"^(<=|>=|!=|<|>)\s*(.+)$", wanted)
    if not match:
        return actual == wanted
    op, value = match.groups()
    try:
        a, b = float(actual), float(value)
    except ValueError:
        a, b = actual, value
    return {"<": a < b, ">": a > b, "<=": a <= b, ">=": a >= b, "!=": a != b}[op]


def check(out: Outcome, expect: list[str], report: Report, where: str):
    """Confere as expectativas de um comando que já terminou."""
    wants_error = [e for e in expect if e.startswith("erro")]
    if out.failed and not wants_error:
        report.fail(f"{where}: erro inesperado {out.error_code}: {out.error_text}")
        return
    for item in expect:
        kind, _, arg = item.partition(" ")
        arg = arg.strip()
        if kind == "erro":
            if not out.failed:
                report.fail(f"{where}: esperava erro {arg}, o comando passou")
            elif arg and out.error_code.lower() != arg.lower():
                report.fail(f"{where}: esperava erro {arg}, veio {out.error_code}")
            else:
                report.ok(f"erro {out.error_code}, como esperado")
        elif kind == "linhas":
            if not compare(str(out.rowcount), arg):
                report.fail(f"{where}: esperava {arg} linha(s), vieram {out.rowcount}")
            else:
                report.ok(f"{out.rowcount} linha(s), como esperado")
        elif kind == "valor":
            actual = None if not out.rows else out.rows[0][0]
            actual = "NULL" if actual is None else str(actual)
            if not compare(actual, arg):
                report.fail(f"{where}: esperava valor {arg}, veio {actual}")
            else:
                report.ok(f"valor {actual}, como esperado ({arg})" if arg != actual else f"valor {actual}, como esperado")
        elif kind == "ok":
            continue
        else:
            report.fail(f"{where}: expectativa desconhecida '{item}'")


def report_woken(sessions: dict[str, Session], report: Report, wait: float):
    """Mostra os comandos bloqueados que acordaram."""
    deadline = time.monotonic() + wait
    while True:
        for session in sessions.values():
            pending = session.pending
            if pending and not pending.reported and pending.done.is_set():
                pending.reported = True
                print(f"[{pending.session}] ↳ acordou: {pending.sql.splitlines()[0]}")
                show_outcome(pending.outcome)
                after = [e[len("depois") :].strip() for e in pending.expect if e.startswith("depois")]
                check(pending.outcome, after, report, f"linha {pending.line}")
        if time.monotonic() >= deadline:
            return
        time.sleep(0.02)


def run_parallel(engine: str, step: Step, report: Report):
    count = step.count or 2
    sql = ";\n".join(step.statements)
    print(f"[paralelo x{count}] {step.statements[0].splitlines()[0]}" + (" ..." if len(step.statements) > 1 else ""))
    connections: list = [None] * count
    barrier = threading.Barrier(count)
    outcomes: list[Outcome | None] = [None] * count

    def open_connection(index: int):
        try:
            connections[index] = connect(engine)
        except Exception as exc:  # banco sem vaga: conta como erro dessa conexão
            failure = Outcome()
            if engine == "postgresql":
                failure.error_code = getattr(exc, "sqlstate", None) or type(exc).__name__
            else:
                args = getattr(exc, "args", ())
                failure.error_code = str(args[0]) if args else type(exc).__name__
            failure.error_text = str(exc).strip().splitlines()[-1] if str(exc).strip() else type(exc).__name__
            outcomes[index] = failure

    openers = [threading.Thread(target=open_connection, args=(i,)) for i in range(count)]
    for thread in openers:
        thread.start()
    for thread in openers:
        thread.join(MAX_WAIT)

    def worker(index: int):
        barrier.wait()
        if connections[index] is None:
            return
        for statement in step.statements:
            outcomes[index] = run_statement(engine, connections[index], statement)
            if outcomes[index].failed:
                return

    started = time.monotonic()
    threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(MAX_WAIT)
    elapsed = time.monotonic() - started
    for connection in connections:
        try:
            if connection is not None:
                connection.close()
        except Exception:
            pass

    succeeded = sum(1 for o in outcomes if o is not None and not o.failed)
    errors: dict[str, int] = {}
    values: dict[str, int] = {}
    affected = 0
    for outcome in outcomes:
        if outcome is None:
            continue
        if outcome.failed:
            errors[outcome.error_code] = errors.get(outcome.error_code, 0) + 1
        elif outcome.columns:
            value = "NULL" if not outcome.rows or outcome.rows[0][0] is None else str(outcome.rows[0][0])
            values[value] = values.get(value, 0) + 1
        elif outcome.rowcount > 0:
            affected += outcome.rowcount
    print(f"    {succeeded} sem erro, {count - succeeded} com erro, em {elapsed:.2f}s")
    if values:
        print("    respostas: " + ", ".join(f"{total} x {value}" for value, total in sorted(values.items())))
    elif succeeded:
        print(f"    linhas afetadas, somando as conexões: {affected}")
    for code, total in sorted(errors.items()):
        sample = next(o.error_text for o in outcomes if o is not None and o.error_code == code)
        print(f"    {total} x ERRO {code}: {sample}")
    for item in step.expect:
        kind, _, arg = item.partition(" ")
        arg = arg.strip()
        if kind == "ok":
            if compare(str(succeeded), arg):
                report.ok(f"{succeeded} conexões sem erro, como esperado")
            else:
                report.fail(f"linha {step.line}: esperava ok {arg}, foram {succeeded}")
        elif kind == "afetadas":
            if compare(str(affected), arg):
                report.ok(f"{affected} linha(s) afetada(s) no total, como esperado")
            else:
                report.fail(f"linha {step.line}: esperava {arg} linha(s) afetada(s), foram {affected}")
        elif kind == "conta":
            value, _, wanted = arg.rpartition(" ")
            if compare(str(values.get(value, 0)), wanted):
                report.ok(f"{values.get(value, 0)} x {value}, como esperado")
            else:
                report.fail(f"linha {step.line}: esperava {wanted} x {value}, foram {values.get(value, 0)}")
        elif kind == "erro":
            if arg in errors:
                report.ok(f"erro {arg} em {errors[arg]} conexão(ões), como esperado")
            else:
                report.fail(f"linha {step.line}: esperava algum erro {arg}, vieram {sorted(errors) or 'nenhum'}")
        else:
            report.fail(f"linha {step.line}: expectativa desconhecida em @paralelo: '{item}'")


def main() -> int:
    parser = argparse.ArgumentParser(description="Roda um cenário de concorrência com várias sessões.")
    parser.add_argument("path")
    parser.add_argument("--engine", choices=["postgresql", "mysql"])
    args = parser.parse_args()

    engine = args.engine
    if not engine:
        parts = os.path.abspath(args.path).split(os.sep)
        engine = "postgresql" if "postgresql" in parts else "mysql" if "mysql" in parts else None
    if not engine:
        parser.error("não deu para deduzir o banco pelo caminho; use --engine")

    steps = parse(args.path)
    if not steps:
        print("nenhum trecho com marcador '-- @sessao' encontrado", file=sys.stderr)
        return 2

    report = Report()
    sessions: dict[str, Session] = {}
    print(f"# {os.path.relpath(args.path)}  ({engine})")

    try:
        for step in steps:
            if step.session == "paralelo":
                run_parallel(engine, step, report)
                report_woken(sessions, report, 0)
                continue

            session = sessions.get(step.session)
            if session is None:
                session = sessions[step.session] = Session(engine, step.session)

            # Uma conexão executa um comando por vez: espera o bloqueado acordar.
            if session.pending and not session.pending.done.is_set():
                if not session.pending.done.wait(MAX_WAIT):
                    report.fail(f"linha {step.line}: a sessão {step.session} continua bloqueada")
                    break
            report_woken(sessions, report, 0)

            blocks = "bloqueia" in step.expect
            immediate = [e for e in step.expect if e != "bloqueia" and not e.startswith("depois")]
            aborted = False
            for index, statement in enumerate(step.statements):
                last = index == len(step.statements) - 1
                show_sql(step.session, statement)
                pending = session.submit(statement, step.expect if last else [], step.line)
                if last and blocks:
                    if pending.done.wait(BLOCK_WAIT):
                        pending.reported = True
                        show_outcome(pending.outcome)
                        report.fail(f"linha {step.line}: esperava bloqueio, o comando voltou na hora")
                    else:
                        report.ok("bloqueada, esperando lock")
                    continue
                if not pending.done.wait(MAX_WAIT):
                    report.fail(f"linha {step.line}: comando bloqueado sem [bloqueia] no cenário")
                    aborted = True
                    break
                pending.reported = True
                show_outcome(pending.outcome)
                if last:
                    check(pending.outcome, immediate, report, f"linha {step.line}")
                elif pending.outcome.failed:
                    report.fail(f"linha {step.line}: erro inesperado {pending.outcome.error_code}: {pending.outcome.error_text}")
                if step.session == "setup" and pending.outcome.failed:
                    aborted = True  # sem preparação não há cenário
                    break
            if aborted:
                break
            report_woken(sessions, report, WAKE_WAIT if any(s.pending and not s.pending.reported for s in sessions.values()) else 0)

        # Fim do cenário: nada pode continuar bloqueado.
        for session in sessions.values():
            pending = session.pending
            if pending and not pending.reported and not pending.done.wait(MAX_WAIT):
                report.fail(f"linha {pending.line}: a sessão {pending.session} terminou o cenário bloqueada")
        report_woken(sessions, report, 0)
    finally:
        for session in sessions.values():
            session.close()

    print()
    if report.failures:
        print(f"FALHOU: {len(report.failures)} expectativa(s) não conferem")
        return 1
    print(f"OK: {len(steps)} trechos, {report.checked} expectativas conferidas")
    return 0


if __name__ == "__main__":
    sys.exit(main())
