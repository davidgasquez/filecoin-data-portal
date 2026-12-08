# Assets

- Write assets (`.py` and `.sql`) inside `assets/`
- The first folder under `assets/` is the schema
  - Remaining folders plus the file stem are joined with `_` to form the table name (`raw/riba/eth_logs.py` → `raw.riba_eth_logs`, `model/foc/providers.sql` → `model.foc_providers`)
  - Keep `main` flat (`main/providers.sql` → `main.providers`)
  - Table names must be unique per schema
- Prefer SQL, then Python with `asset.materialization = dataframe`, then Python with `asset.materialization = custom`
- Define asset metadata only in the asset header.
- Build and inspect assets with the [CLI](./cli.md)

## Header format

The header is the run of comment lines at the top of the file, up to the first line of code. A comment that starts with `asset.` is a header line, `asset.<key> = <value>`, and an unknown key is an error. A value may continue on the following comment lines when they are indented by two or more spaces, until a blank line or an empty comment. Any other comment is a note and is ignored, unless it comes right after a header line or a continuation, where it is an error: leave a blank line before it.

- Optional `asset.description`
- Required on Python assets: `asset.materialization` (`dataframe` or `custom`)
- Optional on SQL sources: `asset.resource` (currently `bigquery.lily`)
- Optional on sources: `asset.keep_existing_on_failure = true`
- Optional and repeatable `asset.column` as `column_name | description`
- Optional and repeatable `asset.not_null`
- Optional and repeatable `asset.unique` (`a, b` for a composite key)
- Optional and repeatable `asset.assert`
- Leave a blank line between metadata sections, such as `description`, `materialization`, and tests

## Sources and derived assets

- Assets under `assets/raw` are sources: the only assets that may fetch from outside. Only `fdp refresh` runs them
- `model` and `main` assets are derived: they read local tables only. `fdp build` builds them
- `asset.resource`, `asset.materialization = custom` and `asset.keep_existing_on_failure` are errors outside `assets/raw`

## Dependencies

- An asset depends on every asset whose `schema.table` name is written in its body, in its `asset.assert` lines or in its test files. Nothing is declared
- Write names in full, lowercase and unquoted (`model.foc_providers`): a name built at runtime is not seen, and a name inside a string counts
- `fdp show schema.table` prints the result as `depends` and `used by`

## Columns

- `asset.description` and `asset.column` become the table and column comments. In `main` they are the published dataset documentation
- An `asset.column` for a column the table does not have is an error
- Every `main` column must end up described. Otherwise `fdp build` and `fdp check` fail and print the missing header lines, ready to paste
- A `main` column without its own line inherits the description of the same-named column in the header of a direct dependency. When direct dependencies describe it differently, it needs its own line
- Define computed columns with `as <name>`. A column the file defines that way never inherits: describe it where it is defined
- `raw` and `model` assets do not inherit. One that documents any column documents all of them, or fails the same way
- `fdp show schema.table` prints where an inherited description comes from

## Tests

- `asset.not_null = column` fails on rows where the column is null
- `asset.unique = column`, or `asset.unique = a, b` for a composite key, fails on duplicates
- `asset.assert = <condition>` fails on rows where the SQL condition is false
- Custom tests are SQL files next to the asset named `<asset file stem>__name.test.sql` (`model/foc/pieces__canonical_piece_cid.test.sql` → `model.foc_pieces`) that return the failing rows
- Each `asset.not_null` column, `asset.unique` line, `asset.assert` line and test file is one test
- Tests run inside the build of their asset, before it commits: a failing test rolls it back and the previous table stays. The failure names the `path:line` that declares the test and shows up to five failing rows
- A test may read only its asset and upstream tables. Tables named in a test file become dependencies, so a test that compares two assets belongs to the downstream one

## Python assets

- Define a top-level function whose name matches the file name
- Declare `asset.materialization = dataframe` when FDP should write the returned `pl.DataFrame` as the table
- Declare `asset.materialization = custom` (sources only) when the asset writes its own table and returns `None`
- Return annotations are optional and do not affect execution
- Use `fdp.db_connection()` to load dependencies or run SQL (`conn.sql("select * from schema.table").pl()`)
- Use a SQL asset with `asset.resource = bigquery.lily` when the query must run in Lily BigQuery and the result should be copied into DuckDB
- Use `fdp.resources.*` helpers inside a custom Python asset when the upstream source is not a SQL backend
- A custom asset commits its own writes, so `fdp refresh` marks it `failed` before its loader starts and records it once its tests pass. A refresh that fails or is killed leaves what the loader wrote and the mark: nothing that reads the table is built until a refresh succeeds or `fdp pull` replaces it. Return a dataframe when the loader can
- When a source reads its own table and that table is missing locally, `fdp refresh` copies it from the published build first, so an incremental loader resumes instead of backfilling. When the published build cannot be opened it says so and loads from scratch

## SQL assets

- File content is a SQL query only
- SQL assets run in DuckDB by default
- SQL assets with `asset.resource = bigquery.lily` run in Lily BigQuery and copy the result into DuckDB
- DuckDB-backed SQL assets execute `create or replace table schema.table as <sql>`

## Keeping a table when its source is down

- `asset.keep_existing_on_failure = true` covers network errors only (`httpx.HTTPError`, `OSError`, raised or underlying), and only when the table exists at that moment: `fdp refresh` prints one `kept` line, leaves the table and its build record alone, and continues
- Any other exception fails the run. So does a network error when there is no table to keep
- Not for custom assets: they commit their own writes, so there is no untouched table to keep
