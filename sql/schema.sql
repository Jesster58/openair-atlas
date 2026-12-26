-- OpenAir Atlas warehouse schema. Safe to run repeatedly.
\set ON_ERROR_STOP 1
CREATE EXTENSION IF NOT EXISTS postgis;

CREATE SCHEMA IF NOT EXISTS core;   -- conformed dimensions and the daily fact
CREATE SCHEMA IF NOT EXISTS etl;    -- load bookkeeping, staging, rejects
CREATE SCHEMA IF NOT EXISTS mart;   -- read-optimized aggregates for the dashboard and reports

-- ---------------------------------------------------------------- dimensions
CREATE TABLE IF NOT EXISTS core.dim_state (
    state_fips  char(2) PRIMARY KEY,
    stusps      char(2) NOT NULL UNIQUE,
    state_name  text    NOT NULL
);

CREATE TABLE IF NOT EXISTS core.dim_county (
    geoid        char(5) PRIMARY KEY,
    state_fips   char(2) NOT NULL REFERENCES core.dim_state,
    county_fips  char(3) NOT NULL,
    county_name  text    NOT NULL,        -- "Wayne"
    full_name    text    NOT NULL,        -- "Wayne County"
    land_sq_km   numeric(12, 2) NOT NULL,
    boundary_vintage smallint NOT NULL,   -- Census cartographic boundary year
    geom         geometry(MultiPolygon, 4326) NOT NULL,
    CHECK (geoid = state_fips || county_fips)
);
CREATE INDEX IF NOT EXISTS dim_county_geom_gix ON core.dim_county USING gist (geom);

CREATE TABLE IF NOT EXISTS core.dim_category (
    category_id smallint PRIMARY KEY,
    name        text     NOT NULL UNIQUE,
    aqi_low     integer  NOT NULL,
    aqi_high    integer,                -- NULL = open-ended (Hazardous)
    color       char(7)  NOT NULL       -- EPA AirNow palette
);
INSERT INTO core.dim_category VALUES
    (1, 'Good',                           0,   50,  '#00E400'),
    (2, 'Moderate',                       51,  100, '#FFFF00'),
    (3, 'Unhealthy for Sensitive Groups', 101, 150, '#FF7E00'),
    (4, 'Unhealthy',                      151, 200, '#FF0000'),
    (5, 'Very Unhealthy',                 201, 300, '#8F3F97'),
    (6, 'Hazardous',                      301, NULL, '#7E0023')
ON CONFLICT (category_id) DO NOTHING;

CREATE TABLE IF NOT EXISTS core.dim_parameter (
    parameter_id smallint PRIMARY KEY,
    code         text NOT NULL UNIQUE,   -- as written in EPA files
    name         text NOT NULL
);
INSERT INTO core.dim_parameter VALUES
    (1, 'Ozone', 'Ozone'),
    (2, 'PM2.5', 'Fine particulate matter (PM2.5)'),
    (3, 'PM10',  'Coarse particulate matter (PM10)'),
    (4, 'NO2',   'Nitrogen dioxide'),
    (5, 'CO',    'Carbon monoxide'),
    (6, 'SO2',   'Sulfur dioxide')
ON CONFLICT (parameter_id) DO NOTHING;

CREATE TABLE IF NOT EXISTS core.dim_date (
    obs_date     date PRIMARY KEY,
    year         smallint NOT NULL,
    month        smallint NOT NULL,
    day_of_year  smallint NOT NULL,
    iso_dow      smallint NOT NULL,      -- 1 = Monday
    season       text     NOT NULL,      -- meteorological seasons
    smoke_season boolean  NOT NULL       -- June through September
);
INSERT INTO core.dim_date
SELECT d::date,
       extract(year FROM d), extract(month FROM d), extract(doy FROM d), extract(isodow FROM d),
       CASE WHEN extract(month FROM d) IN (12, 1, 2) THEN 'Winter'
            WHEN extract(month FROM d) IN (3, 4, 5)  THEN 'Spring'
            WHEN extract(month FROM d) IN (6, 7, 8)  THEN 'Summer'
            ELSE 'Fall' END,
       extract(month FROM d) BETWEEN 6 AND 9
FROM generate_series(date '1980-01-01', date '2035-12-31', interval '1 day') AS d
ON CONFLICT (obs_date) DO NOTHING;

-- ---------------------------------------------------------------- fact
-- Grain: one county, one day. AQI is EPA's daily county value (the highest of the
-- pollutant sub-indices across that county's monitors). Partitioned by year so a
-- yearly reload or a one-year query only touches one partition.
CREATE TABLE IF NOT EXISTS core.fact_daily_aqi (
    geoid           char(5)  NOT NULL REFERENCES core.dim_county,
    obs_date        date     NOT NULL REFERENCES core.dim_date,
    aqi             integer  NOT NULL CHECK (aqi >= 0),
    category_id     smallint NOT NULL REFERENCES core.dim_category,
    parameter_id    smallint NOT NULL REFERENCES core.dim_parameter,
    defining_site   text     NOT NULL,
    sites_reporting smallint NOT NULL CHECK (sites_reporting > 0),
    batch_id        bigint   NOT NULL,
    PRIMARY KEY (geoid, obs_date)
) PARTITION BY RANGE (obs_date);

CREATE OR REPLACE FUNCTION core.ensure_year_partition(y int) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE format(
        'CREATE TABLE IF NOT EXISTS core.fact_daily_aqi_%s PARTITION OF core.fact_daily_aqi
         FOR VALUES FROM (%L) TO (%L)',
        y, make_date(y, 1, 1), make_date(y + 1, 1, 1));
END $$;

-- ---------------------------------------------------------------- ETL bookkeeping
CREATE TABLE IF NOT EXISTS etl.load_batch (
    batch_id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_file       text        NOT NULL,
    sha256            char(64)    NOT NULL,
    data_year         smallint    NOT NULL,
    started_at        timestamptz NOT NULL DEFAULT now(),
    finished_at       timestamptz,
    rows_read         integer,     -- rows in the source file
    rows_validated    integer,     -- passed aqi-check
    rows_rejected     integer,     -- failed aqi-check or SQL checks
    rows_inserted     integer,
    rows_updated      integer,
    rows_deleted      integer,     -- present before, absent from the new snapshot
    rows_unchanged    integer
);

-- One row per EPA file: the fingerprint of what's currently loaded. Lets a replay of an
-- unchanged file be skipped before any work, and a republished file be detected.
CREATE TABLE IF NOT EXISTS etl.source_file (
    source_file  text PRIMARY KEY,
    sha256       char(64) NOT NULL,
    batch_id     bigint   NOT NULL REFERENCES etl.load_batch
);

CREATE TABLE IF NOT EXISTS etl.reject (
    batch_id    bigint  NOT NULL REFERENCES etl.load_batch ON DELETE CASCADE,
    source_file text    NOT NULL,
    line        integer,
    reason      text    NOT NULL,
    record      text    NOT NULL
);
CREATE INDEX IF NOT EXISTS reject_batch_idx ON etl.reject (batch_id);

-- Every source row must land somewhere: in the fact table (new, changed or unchanged)
-- or in etl.reject with a reason. If the arithmetic doesn't close, the batch rolls back.
CREATE OR REPLACE FUNCTION etl.assert_reconciled(b bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE r etl.load_batch;
BEGIN
    SELECT * INTO STRICT r FROM etl.load_batch WHERE batch_id = b;
    IF r.rows_read IS DISTINCT FROM
       r.rows_inserted + r.rows_updated + r.rows_unchanged + r.rows_rejected THEN
        RAISE EXCEPTION 'batch % (%) does not reconcile: read=% inserted=% updated=% unchanged=% rejected=%',
            b, r.source_file, r.rows_read, r.rows_inserted, r.rows_updated, r.rows_unchanged, r.rows_rejected;
    END IF;
END $$;

-- ---------------------------------------------------------------- read-only role
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'atlas_reader') THEN
        CREATE ROLE atlas_reader LOGIN;
    END IF;
END $$;
-- The password lives in a Compose secret, never in SQL files or shell history.
SELECT format('ALTER ROLE atlas_reader PASSWORD %L',
              btrim(pg_read_file('/run/secrets/reader_password'), E' \n\r\t')) \gexec
ALTER ROLE atlas_reader SET default_transaction_read_only = on;
ALTER ROLE atlas_reader SET statement_timeout = '30s';
GRANT CONNECT ON DATABASE atlas TO atlas_reader;
GRANT USAGE ON SCHEMA core, mart, etl TO atlas_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA core, mart, etl TO atlas_reader;
ALTER DEFAULT PRIVILEGES IN SCHEMA core, mart, etl GRANT SELECT ON TABLES TO atlas_reader;
