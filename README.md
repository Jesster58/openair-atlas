# OpenAir Atlas

Explore daily county AQI from [EPA AirData](https://aqs.epa.gov/aqsweb/airdata/download_files.html). The map uses [2020 Census cartographic boundaries](https://www2.census.gov/geo/tiger/GENZ2020/shp/cb_2020_us_county_20m.zip) so Connecticut county identifiers align with the EPA files. Personal research project using public environmental measurements only.

[Explore the public atlas](https://jesster58.github.io/openair-atlas/) · [Accessibility and testing](ACCESSIBILITY.md) · [MIT license](LICENSE)

![Dark county map for 2025. 922 counties meet the 50% reporting cutoff.](docs/map.png)

## System design

```mermaid
flowchart TD
    EPA["EPA AirData · annual ZIP"] --> Rust["Rust · aqi-check"]
    Rust --> Stage["PostgreSQL staging"]
    Rust --> Reject["Rejected rows and reasons"]
    Stage --> Merge["Transactional snapshot merge"]
    Merge --> Facts["Daily AQI facts · year partitions"]
    Merge --> Reject
    Census["US Census boundaries"] --> Geo["PostGIS county geometry"]
    NOAA["NOAA HMS daily smoke maps"] --> Plumes["PostGIS · daily plume union"]
    Geo --> Plumes
    Plumes --> Exposure["County area under mapped smoke"]
    Exposure --> Shiny
    Exposure --> DF
    Geo --> Views["Materialized reporting views"]
    Facts --> Views
    Views --> Shiny["Read-only Shiny dashboard"]
    Reject --> Shiny
    Facts --> Shiny
    Views --> Export["Public aggregates · JSON and CSV"]
    Export --> Pages["GitHub Pages · static explorer"]
    Rust --> Match["DataFusion · county semi join"]
    Census --> Match
    Match --> Lake["Zstandard Parquet · one partition per year"]
    Lake --> DF["Embedded DataFusion · annual and rolling SQL"]
    DF --> Report["Quarto HTML report"]
```

The Rust validator separates invalid records before PostgreSQL reconciles each year. PostGIS joins county geography to the summaries. The dashboard reads the warehouse directly. GitHub Pages only reads exported public files and screenshots. To refresh the public tables after loading the full 2015–2025 series, run `./export-pages` and review the files under `docs/` before publishing.

## Run the report without a database

On Linux with Rust 1.95 or newer, Bash, curl, flock, and either Docker or Podman, run:

```bash
./fetch 2025
./render
```

Open `out/atlas.html`. The first build compiles DataFusion and pulls the Quarto image. Later runs reuse unchanged partitions. Use `./render --offline` to query already built Parquet with cached dependencies and image, even without the original ZIPs. For a full timeline use `./fetch` without a year, then `./render`. The report reads all partitions present.

[Walk through the Rust and SQL pipeline](analytics/README.md) · [Annual SQL](analytics/src/annual.sql) · [Rolling window SQL](analytics/src/windows.sql)

## Investigate smoke events

With the warehouse loaded, add the [NOAA HMS daily smoke archive](https://satepsanone.nesdis.noaa.gov/pub/FIRE/web/HMS/Smoke_Polygons/Shapefile/). These steps are optional.

```bash
./fetch-smoke
./load-smoke
./db < tests/smoke.sql
./compose restart dashboard
./render
./reconcile
```

The default sample covers September 2020, June 2023 and July–August 2025. For another inclusive interval use `./fetch-smoke 2023-06-01 2023-06-08`. The loader processes all downloaded archives. Match the years in your EPA load. Use `FORCE=1 ./fetch-smoke` to redownload the default dates and `FORCE=1 ./load-smoke` to rebuild cached geometry. Missing archives are never interpreted as clear skies.

Open **Smoke**, choose June 29, 2023, then compare June 2. The colored plumes represent satellite-observed smoke. Dots show reporting counties above AQI 100 by defining pollutant. Play advances through consecutive dates and stops at gaps. Choose a state to filter the dots, table and CSV. The plume layer remains regional. The table gives exact readings without requiring map interaction.

[PostGIS](sql/smoke.sql) splits geometries crossing the antimeridian, projects to equal-area EPSG:6933, unions overlapping plumes and divides intersected area by county polygon area. Any positive area counts as mapped. A county is counted once per reporting date. [DataFusion](analytics/src/smoke.sql) joins the portable `data/hms.csv` export to Parquet by date and five-digit county identifier. `out/smoke.csv` includes only groups with observations.

The comparison uses the HMS file date and EPA local observation date. Satellite smoke may be aloft and a missing detection does not guarantee clean air. Weather, geography and monitoring coverage also vary. These selected dates cannot establish a causal effect. The regional notices linked on June 29, 2023 and August 1, 2025 provide independent context.

## Explore the data

After setup, open [the local dashboard](http://127.0.0.1:3839). For an existing installation run `./compose up -d dashboard` to start it and `./compose down` to stop it while preserving the database.

1. Select 2025 and days above AQI 100. The coverage cutoff hides sparsely observed counties. Gray does not imply clean air. Pan to Alaska, Hawaii or Puerto Rico as needed.
2. Click a reporting county, open County and compare the time series with the calendar. Download the underlying CSV. Blank dates are missing, not zero.
3. In Compare, choose up to six states. The denominator is the sum of reported county-days. Each observation has equal weight regardless of county population. Years ending before December 31 are excluded. Observation coverage varies even in completed years.
4. National shows the pollutant that defined the daily index. June–September PM2.5 counts do not establish wildfire attribution. These data are AQI values, not raw concentrations.
5. Data quality shows the reporting cutoff, latest annual batch counts and exclusions. In the initial extract, 4,337 records were outside US geography and 1,840 could not be matched to the county layer. Extreme values above 500 are retained as published.

## Rebuild locally

On Linux install Bash, curl, openssl, Cargo, and Docker with Compose or rootless Podman with the Docker Compose plugin. The compose wrapper respects DOCKER_HOST. Start with one year for a smaller demo.

```bash
git clone https://github.com/Jesster58/openair-atlas.git
cd openair-atlas
./fetch 2025
./load data/raw/daily_aqi_by_county_2025.zip
./compose up -d dashboard
./db -c 'TABLE mart.freshness'
```

To reproduce the full lab use `./fetch` then `./load` without arguments. Restart the dashboard after loading to refresh cached years and boundaries. The launcher generates machine-specific credentials under an ignored private directory. Never commit or transfer them. Keep the database volume and its credentials together. The map draws Census county and state boundaries directly from PostGIS. No external basemap or API key is required.

## Follow a record

[The Rust validator](ingest/src/main.rs) reads compressed CSV and keeps county codes as text. It owns the duplicate index for the current file and borrows the input row for validation. Invalid rows are quarantined, and fatal errors abort before SQL staging. The loader skips unchanged SHA-256 digests. A changed file replaces a complete year, including removal of vanished keys. Never pass a partial extract as a replacement. [The merge](sql/merge.sql) rejects empty snapshots, locks by year and checks batch totals before commit.

[PostGIS](sql/schema.sql) stores county polygons and date-partitioned facts. The [materialized views](sql/marts.sql) precompute map and time-series summaries. [Shiny](dashboard/app.R) uses a read-only role. The [report pipeline](render) independently validates those same archives and runs analytical SQL in Rust. Running the dashboard alone requires no DataFusion build. When the warehouse and report cover the same snapshots, compare both outputs with `./reconcile`.

```bash
(cd ingest && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked)
(cd analytics && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked)
./test
./render
./reconcile
```

The dashboard test assumes the 2025 US snapshot. Open `out/atlas.html` after rendering. See [private hosting](deploy/README.md).

## License and sources

The [MIT license](LICENSE) covers original software and documentation. EPA AirData, Census boundaries, and third-party libraries retain their own terms and attribution. This independent project has no agency endorsement.
