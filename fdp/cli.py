import argparse
import os
import re
import sys
from pathlib import Path

from fdp.api import default_db_path

COMMANDS = {
    "build": "Build derived assets: the selected ones plus their stale inputs; with "
    "no selector, every stale table of this database and every new asset. Missing "
    "inputs are copied from the published build. Never runs a source.",
    "refresh": "Run sources (assets/raw): fetch from the outside world.",
    "pull": "Replace local tables with the published ones; with no selector, every "
    "table the local database has, or every published table when it is empty.",
    "show": "Show the state of the database, or one asset in detail.",
    "publish": "Publish main tables to R2.",
}


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="fdp",
        description="Filecoin Data Portal CLI. With no command: fdp show.",
        allow_abbrev=False,
        suggest_on_error=True,
        color=False,
    )
    commands = parser.add_subparsers(dest="command", required=True)
    for name, text in COMMANDS.items():
        command = commands.add_parser(
            name, help=text, description=text, allow_abbrev=False
        )
        command.add_argument(
            "selectors",
            nargs="+" if name == "refresh" else "*",
            metavar="SELECTOR",
            help="Asset key (main.providers), folder (model.foc) or file path.",
        )
    commands.add_parser(
        "check", help="Validate every asset without building it.", allow_abbrev=False
    )
    commands.add_parser(
        "sql", help="DuckDB CLI on the local database, read-only.", allow_abbrev=False
    )
    text = "Export main tables to a standalone DuckDB file."
    export_parser = commands.add_parser(
        "export", help=text, description=text, allow_abbrev=False
    )
    export_parser.add_argument("out", nargs="?", help="Default: build/fdp.duckdb.")
    argv = sys.argv[1:] or ["show"]

    try:
        if argv[0] == "sql":
            cli, database = Path(sys.executable).with_name("duckdb"), default_db_path()
            for path in (cli, database):
                if not path.exists():
                    raise FileNotFoundError(f"Not found: {path}")
            os.execv(cli, [str(cli), "-readonly", str(database), *argv[1:]])
        run(parser.parse_args(argv))
        sys.stdout.flush()
    except KeyboardInterrupt:
        sys.exit(130)
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        sys.exit(141)
    except Exception as exc:
        import duckdb

        if "Query interrupted" in str(exc):
            sys.exit(130)
        expected = isinstance(exc, (ValueError, OSError, duckdb.Error))
        if os.environ.get("FDP_DEBUG") or not expected:
            raise
        located = re.match(r"\S+:\d+: ", str(exc))
        sys.exit(f"{'' if located else 'fdp: '}{exc}")


def run(args: argparse.Namespace) -> None:
    from fdp.assets import load_assets

    loaded = load_assets()
    match args.command:
        case "build" | "refresh":
            from fdp.build import build

            build(loaded, args.selectors, refresh=args.command == "refresh")
        case "pull":
            from fdp.build import pull_assets

            pull_assets(loaded, args.selectors)
        case "show":
            from fdp.show import show

            show(loaded, args.selectors)
        case "check":
            from fdp.build import check

            check(loaded)
        case "export":
            from fdp.export import export

            print(export(loaded, args.out))
        case "publish":
            from fdp.publish import publish

            publish(loaded, args.selectors)
