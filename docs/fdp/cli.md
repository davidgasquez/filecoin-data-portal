# CLI

`fdp` works on the local database, `fdp.duckdb` at the repository root. It has no flags. Without `fdp` on the PATH, call `bin/fdp`: it creates the environment on first use and loads no secrets. `bin/python`, `bin/ruff` and `bin/ty` work the same way.

| Command | What it does |
| --- | --- |
| `fdp` | Status view: what needs attention. Same as `fdp show` with no selector. Never writes, never touches the network |
| `fdp build [SELECTOR...]` | Build derived assets (schemas `model`, `main`): the selected ones plus their stale derived inputs; with no selector, every stale table of this database and every new asset. Copies missing inputs from the published build. Never runs a source |
| `fdp refresh SELECTOR...` | Run sources (schema `raw`): fetch from the outside world. At least one selector is required |
| `fdp pull [SELECTOR...]` | Replace local tables with the published ones. With no selector: every table the local database has, or every published table when the local database is empty |
| `fdp show [SELECTOR...]` | Status view, a list for several matches, or one asset in detail |
| `fdp sql [DUCKDB ARGS...]` | DuckDB CLI on the local database, read-only |
| `fdp check` | Validate every asset without building: a zero-row build of the project in memory |
| `fdp export [PATH]` | `main` tables into a standalone DuckDB file (default `build/fdp.duckdb`) |
| `fdp publish [SELECTOR...]` | `main` tables to R2 |

- `fdp sql` hands its arguments to DuckDB: alone it opens a shell, `fdp sql "select ..."` runs a query, and `fdp sql -f assets/main/providers.sql` previews a SQL asset without building it. Only the local database is read-only: `copy ... to` still writes files. `-csv` or `-json` prints complete results, which the default output truncates
- `fdp check` binds every asset to what `fdp build` would read: sources and Python assets from their tables, in the local database first and else in the published build, and derived SQL assets from their files. A source is bound from its table even when its file was edited since (its header is checked when it is refreshed); a derived Python asset edited since its table was built is not bound, nor are its SQL dependents, without failing the check. Its last line counts what was bound and what was not, with the reason, including a published build it could not open. It fails on any problem, on a local database it cannot open, and when it could bind nothing

## Selectors

- An asset key: `main.providers`
- A folder: `model`, `model.foc`
- A path, relative to the current directory or to the repository root: `assets/model/foc/providers.sql`, one of its test files, or `assets/model/foc`. A selector with a `/`, or ending in `.sql` or `.py`, is a path: `providers.sql` works inside `assets/model/foc`
- `fdp build` takes derived assets and `fdp refresh` takes sources. The other kind is an error that prints the right command, for folders too: `fdp build raw` fails and `fdp refresh raw` runs every source

## State and staleness

Each built or refreshed asset gets one record in `_fdp.builds`, written in its build transaction: `code` (hash of the asset file and its test files, plus a kernel epoch that changes when `fdp` changes what a build produces), `inputs` (hash of its dependencies' records), `built_at`, `seconds` and `rows`. A pulled table arrives with its published record. Staleness compares those hashes with the files, never clocks.

A derived asset is stale when:

- `new`: it has no table and no record
- `edited`: its file or one of its test files changed since it was built
- `after <asset>`: a derived input is stale, or a source it reads is `failed`
- `inputs changed`: an input was rebuilt, refreshed or pulled since it was built
- `no record`: it has a table but no record, as in a database built before records existed

Sources never run on their own, and the status view prints the command that updates one:

- `edited`: the file changed since the last refresh (`fdp refresh`). Its consumers stay current until it is refreshed or pulled
- `stale`: a source it reads was refreshed or pulled since (`inputs changed`: `fdp refresh`), or is `failed` (`after <source>`: refresh that one first). `fdp build` leaves it alone
- `failed`: a custom source whose last refresh did not finish (a record with no `code`): its loader stopped, was killed, or a test failed. The table may hold rows no test has seen, so nothing that reads it is built until `fdp refresh` succeeds or `fdp pull` replaces it. A loader that stops before it creates its table leaves the source `new`
- `untracked`: a table without a record. Trusted, age unknown
- `new`: no table and no record (`fdp pull`, or `fdp refresh` when `FDP_SOURCE` is empty)

An asset of either kind with a record and no local table is `published`: available from the published build, copied when a build needs it. The status view lists what needs attention and only counts `untracked` and `published` assets.

A table without an asset file is an `orphan`: shown, never dropped, and an asset that still reads it fails before anything is built. Drop it with `duckdb fdp.duckdb -c "drop table schema.table"`.

## Build, refresh, pull

| | `fdp build` | `fdp refresh` | `fdp pull` |
| --- | --- | --- | --- |
| Works on | derived assets | sources | any published table |
| Does | computes tables from local tables | fetches from outside | copies tables from the published build |
| With no selector | every stale local table and every new asset | error | every local table, or every published one when there are none |
| Needs | network only to copy missing inputs | network; secrets for BigQuery and OSO sources | network |

- `fdp build` builds a selected asset even when it is current, after its stale derived inputs, and ends by counting what is still stale
- With no selector it leaves `published` assets alone, so a small checkout stays small: they are built when named, or when a build needs them as stale inputs
- Each asset is replaced, described, validated, tested and recorded in one transaction. A failure rolls it back: the previous table, comments and record stay. A custom source is the exception: it keeps what its loader wrote and becomes `failed`
- Inputs that are missing locally are copied from the published build first, one line per table, never replacing a local table. Inputs that are missing there too are an error naming each table and the command that gets it
- `fdp build` and `fdp refresh` stop before running anything when an asset reads a `failed` source, with the `fdp refresh` that fixes it. A missing input that arrives `failed` from the published build stops them the same way
- `fdp refresh` ends by counting the stale assets: `fdp build` builds them

## Published build

`https://data.filecoindataportal.xyz/dev/latest.duckdb` is the working database of the daily pipeline (`raw`, `model`, `main` and `_fdp.builds`), overwritten every day. Each run resumes the sources that read their own table from the previous snapshot, loads them from scratch when it cannot be read, and builds everything else anew: a development snapshot with no stability guarantees. The public contract stays the `main`-only `https://data.filecoindataportal.xyz/fdp.duckdb` and the Parquet files.

A local database copies from one snapshot at a time. Once the published build has changed, copying a table from it (a missing input, or `fdp pull SELECTOR`) fails with one line that ends in `fdp pull (replaces every local table with the published one)`.

Without a selector `fdp pull` re-syncs in one transaction: every local table the published build has is replaced, or none is. A local table the published build does not have is listed as `kept` and left as it is: an asset only this checkout has, or one the published build no longer has (an `orphan` once its file is gone).

## Output

- One plain-text line per asset on stdout, started before the work so a slow asset shows its name. A Python asset prints its name on a line of its own first, so what its loader prints starts on a fresh line. The last line is always the verdict
- Errors go to stderr as `path:line: message` with DuckDB's own text. `FDP_DEBUG=1` adds the traceback
- The exit code is 0 only on success. Piping into `head` stops the run when the pipe closes (exit 141); what was built stays built
- The database takes one writer or several readers. A conflict is DuckDB's one-line error naming the PID that holds the lock: an open `fdp sql` shell blocks builds

## Environment

- `FDP_SOURCE`: path or URL of the published build. Default `https://data.filecoindataportal.xyz/dev/latest.duckdb`; empty disables pulling. A path must be a file nobody writes, never another checkout's live `fdp.duckdb`
- `FDP_DEBUG=1`: tracebacks
- `FDP_ROOT`: project root, the directory that holds `assets/`. `bin/fdp` sets it to its own checkout, so it works from any directory
- `fdp` never reads `.env`. direnv and CI provide the secrets listed in the [README](../../README.md); only `fdp refresh` of BigQuery and OSO sources and `fdp publish` need them

## Compare with the published build

```bash
fdp sql "attach 'https://data.filecoindataportal.xyz/dev/latest.duckdb' as published (read_only);
from main.providers except all from published.main.providers;
from published.main.providers except all from main.providers"
```

The first result is the rows only the local table has, the second the rows only the published one has. Float sums can differ in their last digits between two builds of the same inputs: round them before comparing.
