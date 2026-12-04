from collections import Counter
from pathlib import Path

import duckdb

from fdp.api import db_connection, default_db_path, local_tables, source
from fdp.assets import Asset, LoadedAssets, inherited, select
from fdp.build import Build, builds, data_tests, failed, inputs, pending

STATES = ("ok", "failed", "stale", "new", "edited", "orphan", "untracked", "published")
EMPTY = (
    "fdp build <asset> copies the inputs it needs from {}, fdp pull copies everything"
)
ALONE = "FDP_SOURCE is empty: fdp refresh runs sources, fdp build the rest"


def show(loaded: LoadedAssets, selectors: list[str]) -> None:
    keys = select(loaded, selectors) if selectors else set(loaded.assets)
    with db_connection(read_only=True) as conn:
        tables = local_tables(conn)
        state = builds(conn)
        tables |= {
            key: state[key].rows
            for key in tables.keys() & state.keys()
            if state[key].code
        }
        reasons = pending(conn, loaded)
        if selectors and len(keys) == 1:
            show_asset(conn, loaded, loaded.assets[keys.pop()], tables, state, reasons)
            return
    if not selectors and not tables:
        hint = EMPTY.format(source()) if source() else ALONE
        print(f"0 of {len(keys)} tables here\n{hint}")
        return
    lines = [
        (key, *asset_status(loaded.assets[key], tables, state, reasons))
        for key in loaded.ordered_keys
        if key in keys
    ]
    if not selectors:
        orphans = sorted(tables.keys() - keys)
        lines += [(key, "orphan", "no asset file") for key in orphans]
    shown = [line for line in lines if selectors or line[2]]
    wide = max([6, *(len(name) for _, name, _ in shown)])
    width = max((len(key) for key, _, _ in shown), default=0)
    for key, name, note in shown:
        rows = f"{tables[key]:>10,} rows" if key in tables else ""
        built = f"{state[key].built_at:%Y-%m-%d %H:%M}" if key in state else ""
        line = f"{name:<{wide}} {key:<{width}} {rows:>15}  {built:<16}  {note}"
        print(line.rstrip())
    counts = Counter(name for _, name, _ in lines)
    summary = f"{len(lines)} assets ok"
    if counts["ok"] < len(lines):
        summary = ", ".join(
            f"{counts[name]} {name}" for name in STATES if counts[name] or name == "ok"
        )
    if broken := [key for key, name, _ in lines if name == "failed"]:
        summary += f": fdp refresh {' '.join(broken)}"
    elif reasons.keys() & keys:
        summary += ": fdp build"
    if selectors:
        print(summary)
        return
    path = default_db_path()
    size = path.stat().st_size
    footer = f"{path.name if path.parent == Path.cwd() else path} "
    footer += f"{size / 1e9:.1f} GB" if size >= 1e9 else f"{size / 1e6:.0f} MB"
    if times := sorted(
        f"{state[key].built_at:%Y-%m-%d %H:%M}"
        for key in tables.keys() & state.keys() & keys
        if loaded.assets[key].source
    ):
        end = times[-1].removeprefix(times[0][:11])
        span = times[0] if times[0] == times[-1] else f"{times[0]} to {end}"
        footer = f"raw built {span} UTC   {footer}"
    print(summary, footer, sep="\n" if shown else "   ")


def asset_status(
    asset: Asset,
    tables: dict[str, int],
    state: dict[str, Build],
    reasons: dict[str, str],
) -> tuple[str, str]:
    key = asset.key
    fix = f"source: fdp refresh {key}"
    if key not in tables:
        if key in state:
            return "published", ""
        verb = "pull" if source() else "refresh"
        return "new", f"source: fdp {verb} {key}" if asset.source else "never built"
    if key in state and state[key].code is None:
        return "failed", f"last refresh did not finish, {fix}"
    if key in reasons:
        return "stale", reasons[key]
    if after := sorted(failed(state).intersection(asset.depends)):
        return "stale", f"after {after[0]}"
    if key not in state:
        return "untracked", ""
    if state[key].code != asset.code:
        return "edited", fix
    stale = state[key].inputs != inputs(state, asset)
    return ("stale", f"inputs changed, {fix}") if stale else ("ok", "")


def show_asset(
    conn: duckdb.DuckDBPyConnection,
    loaded: LoadedAssets,
    asset: Asset,
    tables: dict[str, int],
    state: dict[str, Build],
    reasons: dict[str, str],
) -> None:
    label = loaded.label(asset)
    users = [a.key for a in loaded.assets.values() if asset.key in a.depends]
    rows = f"{tables[asset.key]:,} rows" if asset.key in tables else "no local table"
    name, note = asset_status(asset, tables, state, reasons)
    kind = "source" if asset.source else "derived"
    print(f"{asset.key}: {asset.description or 'no description'}")
    print(f"  file     {label} ({kind}, {asset.runtime})")
    print(f"  state    {name}{f': {note}' if note else ''}, {rows}")
    if asset.key in state:
        print(f"  built    {state[asset.key].built_at:%Y-%m-%d %H:%M} UTC")
    print(f"  depends  {', '.join(asset.depends) or '-'}")
    print(f"  used by  {', '.join(sorted(users)) or '-'}")
    for _, test, _, _ in data_tests(asset, label):
        print(f"  test     {test}")
    if asset.key in tables:
        described = {
            name: f"{text} (from {origin})"
            for name, (text, origin) in inherited(loaded, asset).items()
        } | {column.name: column.description for column in asset.columns}
        columns = conn.execute(f"describe {asset.key}").fetchall()
        wide, kinds = (max(len(column[i]) for column in columns) for i in (0, 1))
        for name, kind, *_ in columns:
            text = described.get(name, "")
            print(f"  column   {name:<{wide}}  {kind:<{kinds}}  {text}".rstrip())
