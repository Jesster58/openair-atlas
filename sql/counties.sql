-- Census cartographic boundaries -> core.dim_state / core.dim_county.
-- ogr2ogr has just written etl.stage_county (see ./load). Expects psql var :vintage.
BEGIN;
INSERT INTO core.dim_state (state_fips, stusps, state_name)
SELECT DISTINCT statefp, stusps, state_name FROM etl.stage_county
ON CONFLICT (state_fips) DO UPDATE
SET stusps = excluded.stusps, state_name = excluded.state_name;

INSERT INTO core.dim_county AS c
    (geoid, state_fips, county_fips, county_name, full_name, land_sq_km, boundary_vintage, geom)
SELECT geoid, statefp, countyfp, name, namelsad,
       round(aland / 1e6, 2), :vintage, ST_Multi(geom)
FROM etl.stage_county
ON CONFLICT (geoid) DO UPDATE
SET county_name = excluded.county_name, full_name = excluded.full_name,
    land_sq_km = excluded.land_sq_km, boundary_vintage = excluded.boundary_vintage,
    geom = excluded.geom;

DROP TABLE etl.stage_county;
COMMIT;
