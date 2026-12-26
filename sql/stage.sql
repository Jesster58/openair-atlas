-- Opens a per-file transaction and staging tables. ./load streams the validated CSV
-- right after this file, then the rejects (see stage_rejects.sql), then merge.sql.
-- psql vars: :source_file, :sha256, :data_year
BEGIN;
SELECT pg_advisory_xact_lock(1855000 + :data_year);
SELECT core.ensure_year_partition(:data_year);

INSERT INTO etl.load_batch (source_file, sha256, data_year)
VALUES (:'source_file', :'sha256', :data_year)
RETURNING batch_id \gset

CREATE TEMP TABLE stage (
    geoid              char(5),
    obs_date           date,
    aqi                integer,
    category           text,
    defining_parameter text,
    defining_site      text,
    sites_reporting    smallint,
    state_name         text,
    county_name        text,
    source_file        text
) ON COMMIT DROP;

CREATE TEMP TABLE stage_reject (
    source_file text,
    line        integer,
    reason      text,
    record      text
) ON COMMIT DROP;

COPY stage FROM STDIN WITH (FORMAT csv, HEADER true);
