import hashlib
import importlib.util
import re
import traceback
from contextlib import suppress
from datetime import datetime
from itertools import groupby
from time import perf_counter
from typing import NamedTuple, assert_never

import duckdb

from fdp.api import (
    db_connection,
    default_db_path,
    local_tables,
    quote_identifier,
    quote_literal,
    quote_table_key,
    source,
)
from fdp.assets import (
    COMMENT_PREFIXES,
    IDENTIFIER_RE,
    Asset,
    LoadedAssets,
    inherited,
    select,
    with_inputs,
)

STATE = (
    "create schema if not exists _fdp; create table if not exists _fdp.builds "
    "(asset text primary key, code text, inputs text, built_at timestamptz, "
    "seconds double, rows bigint); create table if not exists _fdp.source (id text)"
)
SET_SOURCE_ID = "create or replace table _fdp.source as select ?::text as id"
COPY_RECORDS = "insert or ignore into _fdp.builds from source._fdp.builds where"
UNVALIDATED = (
    "insert into _fdp.builds (asset, built_at) values (?, now()) "
    "on conflict do update set code = null"
)
COLUMNS = (
    "select schema_name || '.' || table_name, list(column_name order by column_index) "
    "from duckdb_columns() where database_name = current_database() group by all"
)


class Build(NamedTuple):
    code: str | None
    inputs: str
    built_us: int
    built_at: datetime
    rows: int


Test = tuple[str, str, str, str]
QUERIES = {
    "not_null": "select * from {table} where {value} is null",
    "unique": "select {value}, count(*) as n from {table} group by all "
    "having count(*) > 1",
    "assert": "select * from {table} where not ({value}\n)",
}


def build(loaded: LoadedAssets, selectors: list[str], refresh: bool = False) -> None:
    selected = select(loaded, selectors)
    kind, verb = ("derived", "build") if refresh else ("a source", "refresh")
    past = "refreshed" if refresh else "built"
    for key in sorted(selected):
        if loaded.assets[key].source != refresh:
            raise ValueError(f"{key} is {kind}: fdp {verb} {' '.join(selectors)}")
    with db_connection() as conn:
        if not local_tables(conn):
            with suppress(OSError):
                pull(conn, set())
        keys = selected
        if not refresh:
            keys = selected or set(pending(conn, loaded))
            keys = with_inputs(loaded, keys, set(stale(conn, loaded)))
        assets = [loaded.assets[key] for key in loaded.ordered_keys if key in keys]
        tables = local_tables(conn).keys()
        broken = failed(builds(conn)) - keys
        for asset in assets:
            if orphans := sorted(asset.names & tables - loaded.assets.keys()):
                raise ValueError(
                    f"{loaded.label(asset)}:1: reads {', '.join(orphans)}: "
                    "tables with no asset file"
                )
            if unsafe := sorted(broken.intersection(asset.depends)):
                raise ValueError(
                    f"{asset.key} reads {', '.join(unsafe)}, whose last refresh "
                    f"failed: fdp refresh {' '.join(unsafe)}"
                )
        needed = {d for a in assets for d in a.depends} - keys - tables
        resumable = {a.key for a in assets if a.source and a.reads_itself} - tables
        copied: set[str] = set()
        if needed or resumable:
            try:
                copied = pull(conn, needed | resumable)
            except OSError as exc:
                if needed:
                    raise
                print(f"{exc}; loading from scratch", flush=True)
        if absent := needed - copied:
            copy = "" if source() else "set FDP_SOURCE to copy them, or "
            fixes = {True: f"sources: {copy}fdp refresh", False: "fdp build"}
            missing = "; ".join(
                f"{' '.join(group)} ({fixes[is_source]})"
                for is_source, group in groupby(
                    sorted(absent), lambda key: loaded.assets[key].source
                )
            )
            where = f"not in {source()}" if source() else "FDP_SOURCE is empty"
            raise ValueError(f"Missing inputs, {where}: {missing}")
        if unsafe := sorted(failed(builds(conn)) & needed):
            raise ValueError(
                f"{', '.join(unsafe)} failed its last refresh in {source()}: "
                f"fdp refresh {' '.join(unsafe)}"
            )
        before = dict(conn.execute(COLUMNS).fetchall())

    width = max((len(asset.key) for asset in assets), default=0)
    started_at = perf_counter()
    done = 0
    for index, asset in enumerate(assets):
        head = f"{asset.key:<{width}} "
        again = head if asset.path.suffix == ".py" else ""
        print(f"{asset.key}\n" if again else head, end="", flush=True)
        try:
            rows, tests, seconds, names = build_asset(loaded, asset)
        except BaseException as exc:
            keep = asset.keep_existing_on_failure and isinstance(exc, Exception)
            if keep and (reason := network_error(exc)):
                with db_connection(read_only=True) as conn:
                    if asset.key in local_tables(conn):
                        print(f"{again}kept: {reason}", flush=True)
                        continue
            print(f"{again}FAIL", flush=True)
            if asset.runtime == "custom":
                with suppress(duckdb.Error), db_connection() as conn:
                    conn.execute(UNVALIDATED, [asset.key])
            if not isinstance(exc, (ValueError, OSError, duckdb.Error)):
                raise
            fate = "is unchanged"
            if asset.runtime == "custom":
                fate = "keeps what its loader wrote and is marked failed"
            raise ValueError(
                f"{exc}\nfdp: {done} {past}, 1 failed ({asset.key} {fate}), "
                f"{len(assets) - index - 1} not {past}"
            ) from exc
        done += 1
        old = before.get(asset.key, names)
        notes = [f"+{name}" for name in names if name not in old]
        notes += [f"-{name}" for name in old if name not in names]
        line = f"{rows:>10,} rows {tests:>2} tests {seconds:>5.1f}s  {' '.join(notes)}"
        print(again + line.rstrip(), flush=True)
    verdict = f"{done} {past} in {perf_counter() - started_at:.1f}s"
    with db_connection(read_only=True) as conn:
        if left := len(pending(conn, loaded)):
            verdict += f", {left} {'stale' if refresh else 'still stale'}: fdp build"
    print(verdict)


def network_error(exc: BaseException | None) -> str | None:
    import httpx

    while exc is not None and not isinstance(exc, (httpx.HTTPError, OSError)):
        exc = exc.__cause__ or exc.__context__
    return None if exc is None else f"{type(exc).__name__}: {exc}".partition("\n")[0]


def build_asset(
    loaded: LoadedAssets, asset: Asset
) -> tuple[int, int, float, list[str]]:
    label = loaded.label(asset)
    started_at = perf_counter()
    if asset.runtime == "custom":
        with db_connection() as conn:
            conn.execute(STATE)
            conn.execute(UNVALIDATED, [asset.key])
    result = produce(asset, label)
    with db_connection() as conn:
        conn.begin()
        materialize(conn, asset, label, result)
        names = describe(conn, loaded, asset)
        tests = test(conn, asset, label)
        conn.execute(STATE)
        rows = conn.execute(
            "insert or replace into _fdp.builds select ?, ?, ?, now(), ?, count(*) "
            f"from {quote_table_key(asset.key)} returning rows",
            [
                asset.key,
                asset.code,
                inputs(builds(conn), asset),
                perf_counter() - started_at,
            ],
        ).fetchall()[0][0]
        conn.commit()
    return rows, tests, perf_counter() - started_at, names


def produce(asset: Asset, label: str) -> object:
    match asset.runtime:
        case "sql":
            return asset.path.read_text(encoding="utf-8-sig").strip()
        case "lily":
            from fdp.resources import lily

            query = asset.path.read_text(encoding="utf-8-sig").strip()
            try:
                return lily.query_arrow(query)
            except Exception as exc:
                raise ValueError(f"{label}:1: {type(exc).__name__}: {exc}") from exc
        case "dataframe":
            import polars as pl

            result = call_python_asset(asset, label)
            if not isinstance(result, pl.DataFrame):
                raise ValueError(f"{label}:1: dataframe assets return polars.DataFrame")
            return result.to_arrow()
        case "custom":
            if call_python_asset(asset, label) is not None:
                raise ValueError(f"{label}:1: custom assets return None")
            return None
        case _:
            assert_never(asset.runtime)


def call_python_asset(asset: Asset, label: str) -> object:
    spec = importlib.util.spec_from_file_location(
        f"fdp_asset_{asset.key.replace('.', '_')}", asset.path
    )
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load asset module: {asset.path}")
    module = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(module)
        return getattr(module, asset.path.stem)()
    except Exception as exc:
        lines = [
            frame.lineno
            for frame in traceback.extract_tb(exc.__traceback__)
            if frame.filename == str(asset.path)
        ]
        raise ValueError(
            f"{label}:{lines[-1] if lines else 1}: {type(exc).__name__}: {exc}"
        ) from exc


def materialize(
    conn: duckdb.DuckDBPyConnection, asset: Asset, label: str, result: object
) -> None:
    if result is None:
        return
    if not isinstance(result, str):
        conn.register("asset_result", result)
        result = "select * from asset_result"
    conn.execute(f"create schema if not exists {quote_identifier(asset.schema)}")
    try:
        conn.execute(
            f"create or replace table {quote_table_key(asset.key)} as {result}"
        )
    except duckdb.Error as exc:
        line = re.search(r"^LINE (\d+):", str(exc), re.MULTILINE)
        raise ValueError(f"{label}:{line[1] if line else 1}: {exc}") from exc


def describe(
    conn: duckdb.DuckDBPyConnection, loaded: LoadedAssets, asset: Asset
) -> list[str]:
    label = loaded.label(asset)
    table = quote_table_key(asset.key)
    if asset.description:
        conn.execute(f"comment on table {table} is {quote_literal(asset.description)}")
    described = {name: text for name, (text, _) in inherited(loaded, asset).items()}
    described |= {column.name: column.description for column in asset.columns}
    names = [row[0] for row in conn.execute(f"describe {table}").fetchall()]
    if unknown := [column for column in asset.columns if column.name not in names]:
        absent = ": the table has no such column"
        raise ValueError(
            "\n".join(
                f"{label}:{column.line}: asset.column = {column.name}{absent}"
                for column in unknown
            )
        )
    for name in names:
        if name in described:
            conn.execute(
                f"comment on column {table}.{quote_identifier(name)} "
                f"is {quote_literal(described[name])}"
            )
    strict = asset.schema == "main" or asset.columns
    if strict and (missing := [n for n in names if n not in described]):
        prefix = COMMENT_PREFIXES[asset.path.suffix]
        line = max((column.line for column in asset.columns), default=1)
        stubs = "\n".join(f"{prefix} asset.column = {name} | " for name in missing)
        raise ValueError(
            f"{label}:{line}: undocumented columns, add to the header:\n{stubs}"
        )
    return names


def test(conn: duckdb.DuckDBPyConnection, asset: Asset, label: str) -> int:
    tests = data_tests(asset, label)
    failures: list[str] = []
    for where, name, query, named in tests:
        try:
            failing = conn.execute(f"select count(*) from ({query}\n)").fetchall()[0][0]
        except duckdb.Error as exc:
            raise ValueError(f"{where}: {name}: {exc}") from exc
        if failing:
            total = conn.execute(f"select count(*) from {asset.key}").fetchall()[0][0]
            rows = sample(conn, query, named)
            failures.append(f"{where}: {name}: {failing} of {total} rows\n{rows}")
    if failures:
        raise ValueError("\n".join(failures))
    return len(tests)


def sample(conn: duckdb.DuckDBPyConnection, query: str, named: str) -> str:
    rows = conn.execute(
        "select coalesce(left(columns(*)::varchar, 60), 'NULL') "
        f"from ({query}\n) limit 5"
    )
    names = [column[0] for column in rows.description]
    shown = IDENTIFIER_RE.findall(named)
    keep = [i for i, name in enumerate(names) if name in shown] or range(len(names))
    lines = [[line[i] for i in keep] for line in [names, *rows.fetchall()]]
    widths = [max(map(len, column)) for column in zip(*lines, strict=True)]
    return "\n".join(
        "  " + "  ".join(map(str.rjust, line, widths, strict=True)) for line in lines
    )


def data_tests(asset: Asset, label: str) -> list[Test]:
    keys = ", ".join(value for _, kind, value in asset.tests if kind == "unique")
    tests: list[Test] = []
    for line, kind, value in asset.tests:
        sql = value if kind == "assert" else IDENTIFIER_RE.sub(r'"\g<0>"', value)
        query = QUERIES[kind].format(table=asset.key, value=sql)
        named = "" if kind == "unique" else f"{keys} {value}"
        tests.append((f"{label}:{line}", f"{kind} {value}", query, named))
    for path in asset.custom:
        query = path.read_text(encoding="utf-8-sig").strip().removesuffix(";")
        where = f"{label.rpartition('/')[0]}/{path.name}:1"
        tests.append((where, path.name, query, ""))
    return tests


def builds(
    conn: duckdb.DuckDBPyConnection, database: str | None = None
) -> dict[str, Build]:
    if not conn.execute(
        "select 1 from duckdb_tables() where schema_name = '_fdp' "
        "and database_name = coalesce(?, current_database())",
        [database],
    ).fetchall():
        return {}
    table = f"{database}._fdp.builds" if database else "_fdp.builds"
    tables = local_tables(conn, database)
    return {
        asset: Build(*build)
        for asset, *build in conn.execute(
            "select asset, code, inputs, epoch_us(built_at), "
            f"timezone('UTC', built_at), rows from {table}"
        ).fetchall()
        if build[0] or asset in tables
    }


def failed(state: dict[str, Build]) -> set[str]:
    return {key for key, record in state.items() if record.code is None}


def inputs(state: dict[str, Build], asset: Asset) -> str:
    parts = [
        f"{key}:{state[key].code}:{state[key].built_us}"
        for key in asset.depends
        if key in state
    ]
    return hashlib.sha256(",".join(parts).encode()).hexdigest()[:16]


def stale(conn: duckdb.DuckDBPyConnection, loaded: LoadedAssets) -> dict[str, str]:
    state = builds(conn)
    tables = local_tables(conn)
    broken = failed(state)
    reasons: dict[str, str] = {}
    for key in loaded.ordered_keys:
        asset = loaded.assets[key]
        if asset.source:
            continue
        if key not in state:
            reasons[key] = "no record" if key in tables else "new"
        elif state[key].code != asset.code:
            reasons[key] = "edited"
        elif after := [d for d in asset.depends if d in reasons or d in broken]:
            reasons[key] = f"after {after[0]}"
        elif state[key].inputs != inputs(state, asset):
            reasons[key] = "inputs changed"
    return reasons


def pending(conn: duckdb.DuckDBPyConnection, loaded: LoadedAssets) -> dict[str, str]:
    tables, reasons = local_tables(conn), stale(conn, loaded)
    return {k: r for k, r in reasons.items() if k in tables or r == "new"}


def pull(conn: duckdb.DuckDBPyConnection, keys: set[str] | None) -> set[str]:
    if not source():
        return set()
    try:
        conn.execute(
            f"attach or replace {quote_literal(source())} as source (read_only)"
        )
        published = {
            key: (ddl, comment)
            for key, ddl, comment in conn.execute(
                "select schema_name || '.' || table_name, sql, comment "
                "from duckdb_tables() where database_name = 'source' "
                "and schema_name != '_fdp'"
            ).fetchall()
        }
        records = builds(conn, "source")
    except duckdb.Error as exc:
        wanted = ", ".join(sorted(keys or [])) or "the published build"
        reason = str(exc).split("\n")[0]
        raise OSError(f"Cannot copy {wanted} from {source()}: {reason}") from exc
    remote = str(max((record.built_at for record in records.values()), default=""))
    conn.execute(STATE)
    tables = set(local_tables(conn))
    synced = [row[0] for row in conn.execute("from _fdp.source").fetchall()]
    resync = keys is None and bool(tables)
    if resync:
        keys = tables
    pulled = set(published) if keys is None else keys & published.keys()
    changed = bool(tables) and not resync and synced not in ([], [remote])
    if changed and pulled:
        raise ValueError(
            "The published build changed since this database last pulled from it "
            f"({synced[0]} -> {remote}): fdp pull "
            "(replaces every local table with the published one)"
        )
    local = [list(tables)]
    conn.begin()
    if not changed:
        conn.execute(SET_SOURCE_ID, [remote])
        absent = "not list_contains(?, asset) and code is not null"
        conn.execute(f"delete from _fdp.builds where {absent}", local)
        if records:
            conn.execute(f"{COPY_RECORDS} {absent}", local)
    for key in sorted(pulled):
        if not resync:
            conn.commit()
            conn.begin()
        started_at = perf_counter()
        table = quote_table_key(key)
        ddl, comment = published[key]
        conn.execute(
            f"create schema if not exists {table.partition('.')[0]}; "
            f"drop table if exists {table}; {ddl}"
        )
        rows = conn.execute(f"insert into {table} from source.{table}").fetchall()
        if comment:
            conn.execute(f"comment on table {table} is {quote_literal(comment)}")
        for name, text in conn.execute(
            "select column_name, comment from duckdb_columns() "
            "where database_name = 'source' and comment is not null "
            "and schema_name || '.' || table_name = ?",
            [key],
        ).fetchall():
            conn.execute(
                f"comment on column {table}.{quote_identifier(name)} "
                f"is {quote_literal(text)}"
            )
        conn.execute("delete from _fdp.builds where asset = ?", [key])
        if records:
            conn.execute(f"{COPY_RECORDS} asset = ?", [key])
        seconds = perf_counter() - started_at
        print(f"pull {key}  {rows[0][0]:,} rows  {seconds:.1f}s", flush=True)
    conn.commit()
    conn.execute("detach source")
    return pulled


def check(loaded: LoadedAssets) -> None:
    problems: list[str] = []
    unchecked: set[str] = set()
    seeds: dict[str, str] = {}
    causes: dict[str, str] = {}
    notes: list[str] = []
    tabled = {k for k, a in loaded.assets.items() if a.source or a.runtime != "sql"}
    origins = {"local": str(default_db_path())} if default_db_path().exists() else {}
    with duckdb.connect() as conn:
        for schema in {asset.schema for asset in loaded.assets.values()}:
            conn.execute(f"create schema if not exists {quote_identifier(schema)}")
        for alias, origin in (origins | {"published": source()}).items():
            if not origin or tabled <= seeds.keys():
                continue
            try:
                conn.execute(f"attach {quote_literal(origin)} as {alias} (read_only)")
                state = builds(conn, alias)
                found = local_tables(conn, alias).keys() & tabled - seeds.keys()
            except duckdb.Error as exc:
                if alias == "local":
                    raise
                notes.append(f"cannot open {origin}: {str(exc).partition('\n')[0]}")
                continue
            for key in found:
                edited = key in state and state[key].code != loaded.assets[key].code
                causes[key] = "was edited since it was built" if edited else ""
                if loaded.assets[key].source or not edited:
                    seeds[key] = alias
        for key in loaded.ordered_keys:
            asset = loaded.assets[key]
            label = loaded.label(asset)
            table = quote_table_key(key)
            gaps = unchecked.intersection(asset.depends)
            if key in tabled - seeds.keys() or (gaps and key not in tabled):
                unchecked.add(key)
                continue
            try:
                if key in tabled:
                    conn.execute(
                        f"create table {table} as from {seeds[key]}.{table} limit 0"
                    )
                else:
                    sql = asset.path.read_text(encoding="utf-8-sig").strip().rstrip(";")
                    materialize(conn, asset, label, f"select * from ({sql}\n) limit 0")
                if not causes.get(key):
                    describe(conn, loaded, asset)
                    if not gaps:
                        test(conn, asset, label)
            except ValueError as exc:
                unchecked.add(key)
                problems.append(str(exc))
    total, bound = len(loaded.assets), len(loaded.assets) - len(unchecked)
    summary = f"{total} headers ok, {bound} bound"
    if skipped := len(unchecked) - len(problems):
        roots = sorted(tabled - seeds.keys())
        whys = [f"{key} {causes.get(key) or 'has no table'}" for key in roots[:3]]
        whys += [f"{len(roots) - 3} more"] if len(roots) > 3 else []
        why = "; ".join(whys + notes)
        summary += f", {skipped} not bound" + (f" ({why})" if why else "")
    if problems:
        summary += f", {len(problems)} failed"
        raise ValueError("\n".join([*problems, f"fdp: {summary}"]))
    if not bound:
        looked = f"{default_db_path()} or {source() or 'FDP_SOURCE, which is empty'}"
        reason = notes[0] if notes else f"no table schemas in {looked}"
        raise ValueError(f"{total} headers ok, 0 bound: {reason}")
    print(summary)


def pull_assets(loaded: LoadedAssets, selectors: list[str]) -> None:
    keys = select(loaded, selectors)
    if not source():
        raise ValueError("FDP_SOURCE is empty: there is no published build to pull")
    with db_connection() as conn:
        pulled = pull(conn, keys or None)
        if absent := keys - pulled:
            raise ValueError(f"Not in {source()}: {', '.join(sorted(absent))}")
        kept = sorted(set() if keys else local_tables(conn).keys() - pulled)
        for key in kept:
            print(f"kept {key}  not in the published build")
        verdict = f"{len(pulled)} pulled" + (f", {len(kept)} kept" if kept else "")
        left = len(pending(conn, loaded))
        print(verdict + (f", {left} stale: fdp build" if left else ""))
