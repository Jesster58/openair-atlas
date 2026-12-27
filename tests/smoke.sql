-- Run after ./load-smoke. Check all archive days and independently clip the
-- original polygons for a sample of counties before dissolving overlaps.
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM core.hms_day) OR EXISTS (
        SELECT FROM core.hms_day d
        WHERE d.plume_count <> (SELECT count(*) FROM core.hms_plume WHERE day=d.day)
           OR (SELECT count(*) FROM mart.smoke_coverage WHERE day=d.day)
              <> (SELECT count(*) FROM core.dim_county)
    ) THEN RAISE EXCEPTION 'Incomplete HMS load'; END IF;
    IF EXISTS (SELECT FROM core.hms_plume WHERE NOT ST_IsValid(geom)
               OR ST_XMin(geom)< -180 OR ST_XMax(geom)>180)
    THEN RAISE EXCEPTION 'Invalid plume geometry'; END IF;
    IF EXISTS (
        WITH sample AS (
            SELECT s.day,s.fraction,ST_Transform(c.geom,6933) AS geom
            FROM mart.smoke_coverage s JOIN core.dim_county c USING(geoid)
            WHERE s.day IN (SELECT min(day) FROM core.hms_day GROUP BY date_trunc('month',day::timestamp))
              AND s.geoid IN ('06037','17031','26163','42003','53033')
        )
        SELECT FROM sample s WHERE abs(s.fraction-coalesce((
            SELECT ST_Area(ST_Union(ST_Intersection(s.geom,ST_MakeValid(ST_Transform(p.geom,6933)))))
            FROM core.hms_plume p WHERE p.day=s.day
        ),0)/ST_Area(s.geom))>0.00001
    ) THEN RAISE EXCEPTION 'Smoky area disagrees with independent clip'; END IF;
END $$;
