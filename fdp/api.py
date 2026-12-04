import os
from collections.abc import Generator
from contextlib import contextmanager
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    import duckdb

PUBLISHED = "https://data.filecoindataportal.xyz/dev/latest.duckdb"


def find_project_root() -> Path:
    root = os.environ.get("FDP_ROOT")
    parents = [Path(root).resolve()] if root else [Path.cwd(), *Path.cwd().parents]
    for parent in parents:
        if (parent / "assets").is_dir():
            return parent
    where = f"in FDP_ROOT={root}" if root else "here or in any parent directory"
    raise FileNotFoundError(f"No assets/ directory {where}.")


def default_db_path() -> Path:
    return find_project_root() / "fdp.duckdb"


def source() -> str:
    return os.environ.get("FDP_SOURCE", PUBLISHED)


@contextmanager
def db_connection(*, read_only: bool = False) -> Generator[duckdb.DuckDBPyConnection]:
    import duckdb

    path = default_db_path()
    if read_only and not path.exists():
        with duckdb.connect() as conn:
            yield conn
        return
    with duckdb.connect(path, read_only=read_only) as conn:
        yield conn


def local_tables(
    conn: duckdb.DuckDBPyConnection, database: str | None = None
) -> dict[str, int]:
    return dict(
        conn.execute(
            "select schema_name || '.' || table_name, estimated_size "
            "from duckdb_tables() where schema_name != '_fdp' "
            "and database_name = coalesce(?, current_database())",
            [database],
        ).fetchall()
    )


def table_exists(conn: duckdb.DuckDBPyConnection, schema: str, name: str) -> bool:
    return f"{schema}.{name}" in local_tables(conn)


def quote_identifier(value: str) -> str:
    escaped = value.replace('"', '""')
    return f'"{escaped}"'


def quote_literal(value: str) -> str:
    escaped = value.replace("'", "''")
    return f"'{escaped}'"


def quote_table_key(key: str) -> str:
    return ".".join(quote_identifier(part) for part in key.split("."))
