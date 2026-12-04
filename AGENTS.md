# Rules

The Filecoin Data Portal is a minimalistic and functional open data platform to help get, transform and publish Filecoin related datasets.

## Principles

- Minimal, simple, UNIXy, malleable, and opinionated
- Functional and idempotent transformations/pipelines with minimal cognitive load
- Modular, declarative, independent, composable transformations
- Low abstractions, small kernel, no frameworks, low LOC
- No code comments, doc comments, unit tests, test-only dependencies
- Everything as text/code, everything versioned
- Colocated assets, metadata, tests, and documentation
- Quick feedback cycles (run assets locally, immediately results, easy to debug)
- No backward compatibility constraints, don't care about regressions, old schemas, ...
- Clean and concise [documentation](./docs) with progressive disclosure
- Reconstructable state (persist facts, derive views)
- Separate lifecycle boundaries
- Files are the control plane
- The repo is the platform

## Code

- `fdp`, `python`, `ruff` and `ty` are not on PATH in a plain shell: call `bin/fdp`, `bin/python`, `bin/ruff` and `bin/ty`. They load no secrets
- After editing assets, run `fdp build <files you edited>`. It builds them and their stale inputs and runs their tests; an asset that fails keeps its previous table
- Look with `fdp` (what needs attention), `fdp show main.providers` (one asset) and `fdp sql "select ..."` (DuckDB CLI, read-only). `fdp sql -csv "select ..."` or `-json` prints complete results: the DuckDB CLI truncates otherwise
- Run `make check` before committing
- Never run `fdp refresh` or `fdp publish` unless asked: refresh fetches from the network and BigQuery sources bill
- The exit code is the signal: do not pipe `fdp` through `tail` or `grep`
- Commands and state are in [docs/fdp/cli.md](docs/fdp/cli.md), authoring in [docs/fdp/assets.md](docs/fdp/assets.md)
- Assets are executed once a day in GitHub Actions, optimize accordingly

### Assets

- Use consistent naming on columns (`_at` for timestamps)
- Keep descriptions short and concise (no need to mention mainnet, ...)
- If an asset can be generalized or modularized, ask the user (this will reduce asset LOC)
- When possible, order by date (or the timestamp that represent the assets) in descending order
- For daily assets, latest allowed date is UTC yesterday

#### Modeling

Produce simple and clean models under the right schema:

- `raw`. Sources, the only assets that may fetch from outside. Source-ish shaped tables. External extracts, source-level aggregations, ...
- `model`. Derived, built from local tables only. Reusable semantic layer. Entity modeling, derived daily facts, shared spines/calendars. Depend on raw and other `model` assets
- `main`. Derived, built from local tables only. Public contract with the final wide `entities` (mostly `select ... from model....`) and daily tables (mostly `left join of model.daily_*`) without core business logic

### Discovering Information

This repository and [relevant external Filecoin resources](.qmd/index.yml) are indexed by `qmd`, a local hybrid search engine.

Use QMD before `rg` when:

- Starting work related with Filecoin business logic or looking for specific patterns/business logic.
  - `qmd query "how does lily handle Y"` before writing some new logic
  - `qmd query "how does X work"` before reading random files
- Searching for concepts. when you know *what* you need but not *where* it lives or what it's called

Additionally, use `rg`/`grep` to explore the actual repository! Check and validate assumptions.

## Commits and Pull Requests

Use `<gitmoji> <short description>` for both commit subjects and PR titles. Use one actual emoji, an imperative verb, and no trailing period or `feat:`/`fix:` prefixes.

Examples:

- `🔧 Enable automatic garbage collection on tau`
- `🐛 Fix Hyprlock authentication failure text color`
- `📝 Document commit and pull request style`

Keep branch names short and descriptive (`remove-user-model`)

Keep PR descriptions to 1–3 sentences explaining the change and its reason. Add related issue links and brief validation or deployment notes when useful. Avoid repeating the title, listing changed files, boilerplate sections (Tests, How To Verify, ...), and filler.
