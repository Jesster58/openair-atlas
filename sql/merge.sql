-- Merge one staged EPA year into the fact table. Runs inside the transaction from stage.sql.
-- A year file is a full snapshot, so the year in the warehouse is made to match it exactly:
-- new keys are inserted, changed values updated, vanished keys deleted, the rest untouched.

-- Rows the Rust validator refused.
INSERT INTO etl.reject (batch_id, source_file, line, reason, record)
SELECT :batch_id, source_file, line, reason, record FROM stage_reject;

-- Rows that are well formed but name a county the Census boundaries don't have
-- (U.S. Virgin Islands, or a county code retired before the boundary vintage).
INSERT INTO etl.reject (batch_id, source_file, line, reason, record)
SELECT :batch_id, s.source_file, NULL, 'unknown_county',
       concat_ws(',', s.geoid, s.obs_date, s.aqi, s.state_name, s.county_name)
FROM stage s
WHERE NOT EXISTS (SELECT FROM core.dim_county d WHERE d.geoid = s.geoid);

CREATE TEMP TABLE typed ON COMMIT DROP AS
SELECT s.geoid, s.obs_date, s.aqi, c.category_id, p.parameter_id,
       s.defining_site, s.sites_reporting
FROM stage s
JOIN core.dim_county d ON d.geoid = s.geoid
JOIN core.dim_category c ON c.name = s.category
JOIN core.dim_parameter p ON p.code = s.defining_parameter;
ALTER TABLE typed ADD PRIMARY KEY (geoid, obs_date);
ANALYZE typed;
DO $$ BEGIN IF NOT EXISTS (SELECT FROM typed) THEN RAISE EXCEPTION 'Refusing empty annual snapshot'; END IF; END $$;

WITH changed AS (
    UPDATE core.fact_daily_aqi f
    SET aqi = t.aqi, category_id = t.category_id, parameter_id = t.parameter_id,
        defining_site = t.defining_site, sites_reporting = t.sites_reporting,
        batch_id = :batch_id
    FROM typed t
    WHERE f.geoid = t.geoid AND f.obs_date = t.obs_date
      AND f.obs_date >= make_date(:data_year, 1, 1) AND f.obs_date < make_date(:data_year + 1, 1, 1)
      AND (f.aqi, f.category_id, f.parameter_id, f.defining_site, f.sites_reporting)
          IS DISTINCT FROM (t.aqi, t.category_id, t.parameter_id, t.defining_site, t.sites_reporting)
    RETURNING 1
)
SELECT count(*) AS updated FROM changed \gset

WITH added AS (
    INSERT INTO core.fact_daily_aqi
        (geoid, obs_date, aqi, category_id, parameter_id, defining_site, sites_reporting, batch_id)
    SELECT t.*, :batch_id FROM typed t
    WHERE NOT EXISTS (
        SELECT FROM core.fact_daily_aqi f
        WHERE f.geoid = t.geoid AND f.obs_date = t.obs_date
          AND f.obs_date >= make_date(:data_year, 1, 1) AND f.obs_date < make_date(:data_year + 1, 1, 1))
    RETURNING 1
)
SELECT count(*) AS inserted FROM added \gset

WITH gone AS (
    DELETE FROM core.fact_daily_aqi f
    WHERE f.obs_date >= make_date(:data_year, 1, 1) AND f.obs_date < make_date(:data_year + 1, 1, 1)
      AND NOT EXISTS (SELECT FROM typed t WHERE t.geoid = f.geoid AND t.obs_date = f.obs_date)
    RETURNING 1
)
SELECT count(*) AS deleted FROM gone \gset

UPDATE etl.load_batch b
SET finished_at    = clock_timestamp(),
    rows_read      = (SELECT count(*) FROM stage) + (SELECT count(*) FROM stage_reject),
    rows_validated = (SELECT count(*) FROM stage),
    rows_rejected  = (SELECT count(*) FROM etl.reject r WHERE r.batch_id = b.batch_id),
    rows_inserted  = :inserted,
    rows_updated   = :updated,
    rows_deleted   = :deleted,
    rows_unchanged = (SELECT count(*) FROM typed) - :inserted - :updated
WHERE batch_id = :batch_id;

SELECT etl.assert_reconciled(:batch_id);

INSERT INTO etl.source_file (source_file, sha256, batch_id)
VALUES (:'source_file', :'sha256', :batch_id)
ON CONFLICT (source_file) DO UPDATE SET sha256 = excluded.sha256, batch_id = excluded.batch_id;

\pset format unaligned
\pset tuples_only on
SELECT format('  batch %s: read=%s inserted=%s updated=%s deleted=%s unchanged=%s rejected=%s',
              batch_id, rows_read, rows_inserted, rows_updated, rows_deleted, rows_unchanged, rows_rejected)
FROM etl.load_batch WHERE batch_id = :batch_id;
COMMIT;
