from fdp.api import db_connection, local_tables
from fdp.assets import LoadedAssets, select
from fdp.targets import r2


def publish(loaded: LoadedAssets, selectors: list[str]) -> None:
    keys = sorted(select(loaded, selectors or ["main"]))
    if unsupported := [key for key in keys if not key.startswith("main.")]:
        raise ValueError(f"Publish only supports main assets: {', '.join(unsupported)}")
    with db_connection(read_only=True) as conn:
        if missing := sorted(set(keys) - local_tables(conn).keys()):
            raise ValueError(f"Not built: {', '.join(missing)}. Run fdp build.")
        r2.publish(loaded, [loaded.assets[key] for key in keys], conn)
