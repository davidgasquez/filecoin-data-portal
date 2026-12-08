<div align="center">
  <img width="80px" src="https://filecoindataportal.xyz/favicon.svg">

  # Filecoin Data Portal

  Open datasets for the Filecoin ecosystem, built from open source code and published daily.

  [Website](https://filecoindataportal.xyz) · [Datasets](https://filecoindataportal.xyz/datasets) · [Docs](https://filecoindataportal.xyz/docs) · [SKILL.md](https://filecoindataportal.xyz/SKILL.md)

  ![Build](https://img.shields.io/github/actions/workflow/status/davidgasquez/filecoin-data-portal/pipeline.yml?style=flat-square)
  ![License](https://img.shields.io/github/license/davidgasquez/filecoin-data-portal?style=flat-square)
  ![Stars](https://img.shields.io/github/stars/davidgasquez/filecoin-data-portal?style=flat-square)
</div>

## 🚀 Quickstart

Every dataset is a Parquet file, rebuilt daily. Browse them at [filecoindataportal.xyz/datasets](https://filecoindataportal.xyz/datasets).

```
https://data.filecoindataportal.xyz/<dataset>.parquet
```

Query them with any Parquet reader. With [DuckDB](https://duckdb.org/) (or [SQL Workbench](https://sql-workbench.com/) in the browser):

```sql
select date, onboarded_pibs
from 'https://data.filecoindataportal.xyz/daily_network_metrics.parquet'
order by date desc
limit 10;
```

With Python:

```python
import polars as pl

pl.read_parquet("https://data.filecoindataportal.xyz/miners.parquet")
```

All datasets are also available in one DuckDB file:

```sql
attach 'https://data.filecoindataportal.xyz/fdp.duckdb' as fdp (read_only);
```

### 🤖 Agents

Point your agent to [`SKILL.md`](https://filecoindataportal.xyz/SKILL.md). It explains how to choose, query, and interpret datasets, and links the Markdown dataset catalog.

## ⚙️ Development

With [`uv`](https://docs.astral.sh/uv/) or Nix, a fresh clone needs no setup and no secrets:

```bash
git clone https://github.com/davidgasquez/filecoin-data-portal
cd filecoin-data-portal
bin/fdp build main.providers
bin/fdp sql "select provider_id, name, is_endorsed from main.providers limit 10"
```

`bin/fdp` creates the environment on first use. `direnv allow` puts `fdp` on the PATH and loads `.env`. The daily loop:

- `fdp`: what needs attention (stale assets and why)
- `fdp build`: build every stale `model` and `main` asset and run its tests
- `fdp build main.providers`: build one asset and its stale inputs
- `fdp show main.providers`: one asset in detail
- `fdp sql "select * from main.providers limit 10"`: DuckDB CLI on the local database, read-only
- `fdp pull`: replace local tables with the published ones
- `fdp refresh raw.coincodex_market_data`: fetch a source again (nothing else runs sources)
- `make check`: lint and validate every asset

State lives in `fdp.duckdb`, one per checkout. Tables a build reads and you do not have are copied from `https://data.filecoindataportal.xyz/dev/latest.duckdb`, the daily pipeline's working database: a development snapshot of `raw`, `model` and `main`, overwritten daily, with no stability guarantees. `https://data.filecoindataportal.xyz/fdp.duckdb` stays the public, `main`-only contract.

Only `fdp refresh` of BigQuery and OSO sources and `fdp publish` need secrets. `fdp` never reads `.env`; direnv loads it:

```bash
ENCODED_GOOGLE_APPLICATION_CREDENTIALS= # base64 Google service account JSON
OSO_API_KEY=
R2_ACCESS_KEY_ID=
R2_SECRET_ACCESS_KEY=
R2_ACCOUNT_ID=
R2_BUCKET=
CLOUDFLARE_API_TOKEN= # needs Cache Purge on filecoindataportal.xyz
CLOUDFLARE_ZONE_ID=d301192e601454a9cf7a87b4cd6ee243
FDP_FILECOIN_RPC_URLS= # optional: comma-separated JSON-RPC endpoints for raw.rpc_providers
```

Commands, state and the published build are in [docs/fdp/cli.md](docs/fdp/cli.md); writing assets in [docs/fdp/assets.md](docs/fdp/assets.md).

## 📃 Disclaimer

Datasets are provided "as is", without express or implied warranties or guarantees. Use them at your own risk.

## 📝 Licenses

The Filecoin Data Portal is licensed under the [MIT License](https://choosealicense.com/licenses/mit/).
