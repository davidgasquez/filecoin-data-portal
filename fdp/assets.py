import difflib
import hashlib
import re
from collections.abc import Iterable
from dataclasses import dataclass
from graphlib import CycleError, TopologicalSorter
from pathlib import Path
from typing import Literal

from fdp.api import find_project_root

AssetRuntime = Literal["sql", "lily", "dataframe", "custom"]

EPOCH = "1"
COMMENT_PREFIXES = {".py": "#", ".sql": "--"}
METADATA_KEYS = (
    "description",
    "depends",
    "column",
    "not_null",
    "unique",
    "assert",
    "materialization",
    "resource",
    "keep_existing_on_failure",
)
SOURCE_KEYS = ("resource", "keep_existing_on_failure")
IDENTIFIER_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
METADATA_LINE_RE = re.compile(r"asset\.(?P<key>\w+)\s*=\s*(?P<value>.+)")
REFERENCE_RE = re.compile(r"\b[A-Za-z_]\w*\.[A-Za-z_]\w*\b")

Header = dict[str, list[tuple[int, str]]]


@dataclass(frozen=True)
class AssetColumn:
    name: str
    description: str
    line: int


@dataclass(frozen=True)
class Asset:
    name: str
    schema: str
    key: str
    path: Path
    runtime: AssetRuntime
    keep_existing_on_failure: bool
    depends: tuple[str, ...]
    names: frozenset[str]
    reads_itself: bool
    description: str | None
    columns: tuple[AssetColumn, ...]
    tests: tuple[tuple[int, str, str], ...]
    custom: tuple[Path, ...]
    code: str

    @property
    def source(self) -> bool:
        return self.schema == "raw"


@dataclass(frozen=True)
class LoadedAssets:
    project_root: Path
    assets: dict[str, Asset]
    ordered_keys: tuple[str, ...]

    def label(self, asset: Asset) -> str:
        return asset.path.relative_to(self.project_root).as_posix()


def load_assets() -> LoadedAssets:
    project_root = find_project_root()
    assets_root = project_root / "assets"
    paths: dict[str, Path] = {}
    tests: dict[str, list[Path]] = {}
    for path in sorted(assets_root.rglob("*")):
        if path.suffix not in COMMENT_PREFIXES or path.name.startswith("_"):
            continue
        if path.name.endswith(".test.sql"):
            stem, separator, name = path.name.removesuffix(".test.sql").partition("__")
            if not separator or not IDENTIFIER_RE.fullmatch(name):
                raise ValueError(f"Data tests are named asset__name.test.sql: {path}")
            tests.setdefault(asset_key(path.with_name(stem), assets_root), []).append(
                path
            )
        elif paths.setdefault(key := asset_key(path, assets_root), path) != path:
            raise ValueError(f"Duplicate asset key {key}: {paths[key]} and {path}")
    if orphans := tests.keys() - paths.keys():
        raise ValueError(f"Data tests without an asset: {sorted(orphans)}")

    assets = {
        key: asset_from_path(
            key, path, path.relative_to(project_root).as_posix(), tests, set(paths)
        )
        for key, path in paths.items()
    }
    try:
        graph = {key: assets[key].depends for key in sorted(assets)}
        ordered_keys = tuple(TopologicalSorter(graph).static_order())
    except CycleError as exc:
        raise ValueError(f"Dependency cycle: {' -> '.join(exc.args[1])}") from exc
    return LoadedAssets(project_root, assets, ordered_keys)


def asset_key(path: Path, assets_root: Path) -> str:
    schema, *table = path.relative_to(assets_root).with_suffix("").parts
    if not table or not all(IDENTIFIER_RE.fullmatch(p) for p in (schema, *table)):
        raise ValueError(f"Asset paths are assets/<schema>/<name>.sql|py: {path}")
    return f"{schema}.{'_'.join(table)}"


def asset_from_path(
    key: str, path: Path, label: str, tests: dict[str, list[Path]], keys: set[str]
) -> Asset:
    text = path.read_text(encoding="utf-8-sig")
    custom = tuple(tests.get(key, ()))
    custom_texts = [test.read_text(encoding="utf-8-sig") for test in custom]
    schema, _, name = key.partition(".")
    metadata, body = parse_header(
        text, COMMENT_PREFIXES[path.suffix], label, schema == "raw"
    )
    if not body.strip():
        raise ValueError(f"{label}:1: no content beyond the header")
    asserts = [value for _, value in metadata.get("assert", [])]
    names = frozenset(REFERENCE_RE.findall("\n".join([body, *asserts, *custom_texts])))
    return Asset(
        name=name,
        schema=schema,
        key=key,
        path=path,
        runtime=parse_runtime(path.suffix, metadata, label),
        keep_existing_on_failure="keep_existing_on_failure" in metadata,
        depends=parse_depends(
            metadata.get("depends", []),
            names,
            keys - {key},
            label,
            COMMENT_PREFIXES[path.suffix],
        ),
        names=names,
        reads_itself=key in REFERENCE_RE.findall(body),
        description=single(metadata, "description", label),
        columns=parse_columns(metadata.get("column", []), label),
        tests=parse_tests(metadata, label),
        custom=custom,
        code=hashlib.sha256(
            (EPOCH + text + "".join(custom_texts)).encode()
        ).hexdigest()[:16],
    )


def parse_header(
    text: str, prefix: str, label: str, source: bool
) -> tuple[Header, str]:
    metadata: Header = {}
    last: list[tuple[int, str]] = []
    lines = text.splitlines()
    for number, line in enumerate(lines, start=1):
        stripped = line.strip()
        if stripped and not stripped.startswith(prefix):
            return metadata, "\n".join(lines[number - 1 :])
        content = stripped.removeprefix(prefix)
        entry = content.strip()
        if not entry:
            last = []
            continue
        if not entry.startswith("asset."):
            if not last:
                continue
            if content.startswith("  "):
                last[-1] = (last[-1][0], f"{last[-1][1]} {entry}")
                continue
        match = METADATA_LINE_RE.fullmatch(entry)
        if match is None or match["key"] not in METADATA_KEYS:
            raise ValueError(
                f"{label}:{number}: header lines are 'asset.<key> = <value>', an "
                "indented continuation or a note after a blank line, with key in "
                f"{', '.join(METADATA_KEYS)}"
            )
        key, value = match["key"], match["value"].strip()
        if not source and (
            key in SOURCE_KEYS or (key, value) == ("materialization", "custom")
        ):
            raise ValueError(
                f"{label}:{number}: asset.{key} = {value} is only for sources "
                "(assets/raw)"
            )
        if key == "keep_existing_on_failure" and value != "true":
            raise ValueError(f"{label}:{number}: asset.{key} is true or left out")
        last = metadata.setdefault(key, [])
        last.append((number, value))
    return metadata, ""


def single(metadata: Header, key: str, label: str) -> str | None:
    values = metadata.get(key, [])
    if len(values) > 1:
        raise ValueError(f"{label}:{values[1][0]}: asset.{key} must appear once")
    return values[0][1] if values else None


def parse_runtime(suffix: str, metadata: Header, label: str) -> AssetRuntime:
    materialization = single(metadata, "materialization", label)
    resource = single(metadata, "resource", label)
    if suffix == ".py" and resource is None:
        if materialization == "dataframe":
            return "dataframe"
        if materialization == "custom":
            if kept := metadata.get("keep_existing_on_failure"):
                raise ValueError(
                    f"{label}:{kept[0][0]}: asset.keep_existing_on_failure needs "
                    "asset.materialization = dataframe: a custom asset commits "
                    "its own writes"
                )
            return "custom"
    if suffix == ".sql" and materialization is None:
        if resource is None:
            return "sql"
        if resource == "bigquery.lily":
            return "lily"
    raise ValueError(
        f"{label}:1: Python assets declare asset.materialization = dataframe or "
        "custom; SQL assets may declare asset.resource = bigquery.lily"
    )


def parse_depends(
    declared: list[tuple[int, str]],
    names: frozenset[str],
    others: set[str],
    label: str,
    prefix: str,
) -> tuple[str, ...]:
    seen: set[str] = set()
    problems: list[str] = []
    for line, value in declared:
        if value not in others or value in seen:
            why = "duplicate" if value in seen else "must name another asset"
            problems.append(f"{label}:{line}: asset.depends = {value}: {why}")
        seen.add(value)
    if missing := sorted(names & others - seen):
        line = max((line for line, _ in declared), default=1)
        stubs = "\n".join(f"{prefix} asset.depends = {key}" for key in missing)
        problems.append(
            f"{label}:{line}: undeclared dependencies, add to the header:\n{stubs}"
        )
    if problems:
        raise ValueError("\n".join(problems))
    return tuple(sorted(seen))


def parse_columns(values: list[tuple[int, str]], label: str) -> tuple[AssetColumn, ...]:
    columns: dict[str, AssetColumn] = {}
    for line, value in values:
        name, _, description = (part.strip() for part in value.partition("|"))
        if not IDENTIFIER_RE.fullmatch(name) or not description:
            raise ValueError(f"{label}:{line}: asset.column = name | description")
        if name in columns:
            raise ValueError(f"{label}:{line}: duplicate asset.column = {name}")
        columns[name] = AssetColumn(name, description, line)
    return tuple(columns.values())


def parse_tests(metadata: Header, label: str) -> tuple[tuple[int, str, str], ...]:
    tests: list[tuple[int, str, str]] = []
    for key in ("not_null", "unique", "assert"):
        for line, value in metadata.get(key, []):
            names = [name.strip() for name in value.split(",")]
            if key != "assert" and not all(map(IDENTIFIER_RE.fullmatch, names)):
                raise ValueError(f"{label}:{line}: asset.{key} lists column names")
            values = {"not_null": names, "unique": [", ".join(names)]}.get(key, [value])
            tests += [(line, key, item) for item in values]
    return tuple(tests)


def select(loaded: LoadedAssets, selectors: Iterable[str]) -> set[str]:
    assets_root = loaded.project_root / "assets"
    selected: set[str] = set()
    for selector in selectors:
        dotted = all(map(IDENTIFIER_RE.fullmatch, selector.split(".")))
        targets = [assets_root.joinpath(*selector.split("."))] if dotted else []
        if "/" in selector or selector.endswith((".sql", ".py")):
            targets = [Path(selector).resolve(), loaded.project_root / selector]
        matches: set[str] = set()
        for target in targets:
            target = target.with_name(target.name.split(".")[0].partition("__")[0])
            matches = matches or {
                asset.key
                for asset in loaded.assets.values()
                if selector == asset.key
                or target == asset.path.with_suffix("")
                or target in asset.path.parents
            }
        if not matches:
            close = difflib.get_close_matches(selector, loaded.assets, n=3)
            hint = f" Did you mean {', '.join(close)}?" if close else ""
            raise ValueError(f"Unknown selector '{selector}'.{hint}")
        selected |= matches
    return selected


def with_inputs(loaded: LoadedAssets, keys: set[str], among: set[str]) -> set[str]:
    selected = set(keys)
    for key in reversed(loaded.ordered_keys):
        if key in selected:
            selected |= among.intersection(loaded.assets[key].depends)
    return selected
