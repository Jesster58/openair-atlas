# From a daily EPA observation to a seven-day window

The dashboard and report answer related questions using separate storage. The dashboard needs PostGIS geometry, indexed lookups, and a transactional load history. The report runs on a desktop with the downloaded files. It can be checked against PostgreSQL without using PostgreSQL to produce its results.

## Run from the repository root

```bash
./fetch 2025
./lake data/raw/daily_aqi_by_county_2025.zip
./render
```

The explicit lake step lets you inspect one partition. `./render` calls it for all local annual ZIPs, then writes `out/annual.csv`, `out/windows.csv` and a self-contained `out/atlas.html`. The first release build can take several minutes. After a successful render, `./render --offline` uses the existing partitions and local image. It skips validation and refresh, so it can show older data.

To run only the embedded SQL after building, without Quarto or Podman:

```bash
analytics/target/release/atlas-analytics report data/parquet out
```

## How one record moves

1. [aqi-check](../ingest/src/main.rs) reads a ZIP, checks the EPA header, validates dates and categories, and detects repeated county/date keys. A five-digit identifier such as `01001` remains text. The validator owns a duplicate index for one year. It borrows fields from each CSV row until the next read. Rejects go to `out/rejects-YYYY.csv` after a successful build. A bad header, empty input or a rejection rate above 1% stops the build.
2. [The lake script](../lake) stages one normalized CSV in a temporary directory. This extra disk pass lets both paths use the same validator and rejection policy. It also keeps the dashboard loader small. Building both paths validates the archive twice.
3. [The Rust engine](src/main.rs) reads the Census DBF attribute table from the 2020 ZIP using the dbase and zip crates. A DataFusion left semi join keeps only valid county identifiers. This is the equivalent of SQL EXISTS, so a repeated dimension key cannot multiply facts. Unmatched counties are omitted here. The PostgreSQL loader records them separately as unknown_county.
4. DataFusion yields Arrow record batches. Each batch owns references to its column buffers. The writer borrows the batch for one write, so the loop can drop it before fetching the next. Zstandard compression and row groups capped at 65,536 rows keep the files compact. The output path is `data/parquet/year=2025/observations.parquet`. The directory supplies the integer year. Arrow stores the observation date as Date32 and AQI as Int32.
5. [Annual SQL](src/annual.sql) counts reported county-days and days strictly above 100. [Window SQL](src/windows.sql) aggregates by date first, then sums seven rows within each year. A frame must span exactly six calendar days between its endpoints. This excludes gaps and incomplete frames. The highest pooled fraction wins, with the earliest end date breaking ties.
6. [Quarto](../report/atlas.qmd) reads just the annual results. The embedded DataFusion library lives in the Rust executable. No database connection, DataFusion CLI, R database driver, or background query server is required.

For example, the 2025 snapshot had 486 observations above 100 out of 6,542 reported county-days from July 30 through August 5. The share is 7.43%. A day with twice as many reporting counties has twice the weight. The result does not measure population exposure, and later EPA revisions can change it.

## Replays and corrections

Each archive must be a full replacement for its year. The script checks SHA-256 digests of the inputs, conversion code and previous Parquet file before skipping a partition. Use `FORCE=1 ./lake data/raw/daily_aqi_by_county_2025.zip` to rebuild a year. Removing a raw ZIP does not delete a previously built partition. Reports include every year in the Parquet directory.

The shell serializes builds and report reads with flock. Rust propagates read, query and write failures with `?`. A temporary Parquet file is renamed only after its footer is complete. A failure leaves the old partition available. Replacement is atomic per year, not across a group of years. If a multi-year refresh stops, rerun it before publishing results.

## Verification

```bash
(cd analytics && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked)
./reconcile
```

The Rust test uses temporary synthetic files. It checks geographic filtering, threshold boundaries, years, gaps, ties, empty and malformed inputs, and replacement of a partition. [Reconciliation](../reconcile) is optional and read-only. Run it after loading the same years and revisions into PostgreSQL and rendering the report. It compares every annual field and independently computes the peak windows using a date-range join on the national mart. A mismatch exits with a diff. Check snapshot dates, coverage and county vintage before changing either query.
