-- Read-optimized marts. Rebuilt after every load in one transaction, so readers see either
-- the old set or the new set, never half of each.
BEGIN;
DROP MATERIALIZED VIEW IF EXISTS mart.county_year, mart.county_month, mart.national_day, mart.county CASCADE;
DROP VIEW IF EXISTS mart.freshness;

-- Map layer: every county, with or without a monitor.
CREATE MATERIALIZED VIEW mart.county AS
SELECT c.geoid, c.county_name, c.full_name, s.stusps, s.state_name,
       c.full_name || ', ' || s.stusps AS label,
       c.land_sq_km, c.geom
FROM core.dim_county c JOIN core.dim_state s USING (state_fips);
CREATE UNIQUE INDEX ON mart.county (geoid);

-- The reporting period for a year ends at the last date anyone reported, so the
-- current partial year gets an honest denominator.
CREATE MATERIALIZED VIEW mart.county_year AS
WITH period AS (
    SELECT d.year, max(f.obs_date) AS data_through
    FROM core.fact_daily_aqi f JOIN core.dim_date d USING (obs_date)
    GROUP BY d.year
)
SELECT f.geoid,
       d.year,
       p.data_through,
       (p.data_through - make_date(d.year, 1, 1) + 1)                         AS days_in_period,
       count(*)                                                               AS days_reported,
       round(count(*)::numeric / (p.data_through - make_date(d.year, 1, 1) + 1), 3) AS completeness,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY f.aqi)::numeric(6, 1)      AS median_aqi,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY f.aqi)::numeric(6, 1)      AS p90_aqi,
       max(f.aqi)                                                             AS max_aqi,
       count(*) FILTER (WHERE f.category_id = 1)                              AS days_good,
       count(*) FILTER (WHERE f.aqi > 100)                                    AS days_usg_plus,
       count(*) FILTER (WHERE f.aqi > 150)                                    AS days_unhealthy_plus,
       count(*) FILTER (WHERE f.aqi > 500)                                    AS days_beyond_index,
       count(*) FILTER (WHERE f.parameter_id = 1)                             AS days_ozone_defining,
       count(*) FILTER (WHERE f.parameter_id = 2)                             AS days_pm25_defining,
       count(*) FILTER (WHERE d.smoke_season AND f.parameter_id = 2 AND f.aqi > 100) AS smoke_season_pm25_days
FROM core.fact_daily_aqi f
JOIN core.dim_date d USING (obs_date)
JOIN period p ON p.year = d.year
GROUP BY f.geoid, d.year, p.data_through;
CREATE UNIQUE INDEX ON mart.county_year (geoid, year);
CREATE INDEX ON mart.county_year (year);

CREATE MATERIALIZED VIEW mart.county_month AS
SELECT f.geoid,
       date_trunc('month', f.obs_date)::date      AS month,
       count(*)                                   AS days_reported,
       round(avg(f.aqi), 1)                       AS mean_aqi,
       max(f.aqi)                                 AS max_aqi,
       count(*) FILTER (WHERE f.aqi > 100)        AS days_usg_plus
FROM core.fact_daily_aqi f
GROUP BY 1, 2;
CREATE UNIQUE INDEX ON mart.county_month (geoid, month);

-- One row per day nationwide: how many counties reported, how many were unhealthy,
-- and which county was worst. Smoke events stand out immediately here.
CREATE MATERIALIZED VIEW mart.national_day AS
SELECT f.obs_date,
       count(*)                                          AS counties_reporting,
       count(*) FILTER (WHERE f.aqi > 100)               AS counties_usg_plus,
       count(*) FILTER (WHERE f.aqi > 150)               AS counties_unhealthy_plus,
       count(*) FILTER (WHERE f.aqi > 100 AND f.parameter_id = 2) AS counties_usg_plus_pm25,
       count(*) FILTER (WHERE f.aqi > 100 AND f.parameter_id = 1) AS counties_usg_plus_ozone,
       (array_agg(f.geoid ORDER BY f.aqi DESC, f.geoid))[1] AS worst_geoid,
       max(f.aqi)                                        AS worst_aqi
FROM core.fact_daily_aqi f
GROUP BY f.obs_date;
CREATE UNIQUE INDEX ON mart.national_day (obs_date);

CREATE VIEW mart.freshness AS
SELECT (SELECT max(obs_date) FROM core.fact_daily_aqi)          AS data_through,
       (SELECT max(finished_at) FROM etl.load_batch)             AS last_load,
       (SELECT count(*) FROM core.fact_daily_aqi)                AS fact_rows,
       (SELECT count(DISTINCT geoid) FROM core.fact_daily_aqi)   AS counties_with_data,
       (SELECT count(*) FROM core.dim_county)                    AS counties_total;

GRANT SELECT ON ALL TABLES IN SCHEMA mart TO atlas_reader;
COMMIT;
ANALYZE mart.county, mart.county_year, mart.county_month, mart.national_day;
