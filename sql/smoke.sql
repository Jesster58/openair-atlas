-- The file date is the HMS analysis date. No inference about plume altitude,
-- hours of exposure or local monitor times is possible from this daily join.
CREATE TABLE IF NOT EXISTS core.hms_day (
    day date PRIMARY KEY, sha text NOT NULL, plume_count integer NOT NULL CHECK (plume_count>0)
);
CREATE TABLE IF NOT EXISTS core.hms_plume (
    day date NOT NULL REFERENCES core.hms_day ON DELETE CASCADE,
    density text NOT NULL, geom geometry(MultiPolygon,4326) NOT NULL CHECK (NOT ST_IsEmpty(geom))
);
CREATE INDEX IF NOT EXISTS hms_plume_day ON core.hms_plume(day);
CREATE TABLE IF NOT EXISTS mart.smoke_coverage (
    day date REFERENCES core.hms_day ON DELETE CASCADE,
    geoid char(5) REFERENCES core.dim_county,
    fraction double precision NOT NULL CHECK (fraction BETWEEN 0 AND 1),
    PRIMARY KEY (day,geoid)
);
DO $$ BEGIN
    IF NOT EXISTS (SELECT FROM core.dim_county) OR NOT EXISTS (SELECT FROM incoming_hms)
        THEN RAISE EXCEPTION 'Load county boundaries and nonempty NOAA archives first'; END IF;
END $$;
DELETE FROM incoming_hms i USING core.hms_day d WHERE d.day=i.day AND d.sha=i.sha AND NOT :'refresh'::boolean;
DELETE FROM core.hms_day d USING (SELECT DISTINCT day FROM incoming_hms) i WHERE d.day=i.day;
INSERT INTO core.hms_day SELECT day,sha,count(*) FROM incoming_hms GROUP BY day,sha;
-- Split NOAA polygons extending beyond the antimeridian before projecting.
INSERT INTO core.hms_plume
SELECT day,density,ST_Multi(ST_CollectionExtract(ST_WrapX(ST_WrapX(ST_MakeValid(ST_GeomFromText(wkt,4326)),-180,360),180,-360),3))
FROM incoming_hms;

-- Union first. Nested light/medium/heavy plumes must never inflate coverage.
-- EPSG:6933 is equal-area. Subdivision reduces the cost of coastal intersections.
CREATE TEMP TABLE pieces ON COMMIT DROP AS
SELECT day, ST_Subdivide(ST_Union(ST_MakeValid(ST_Transform(geom,6933))),128) AS geom
FROM core.hms_plume JOIN (SELECT DISTINCT day FROM incoming_hms) d USING(day)
GROUP BY day;
CREATE TEMP TABLE areas ON COMMIT DROP AS
SELECT geoid,ST_Transform(geom,6933) AS geom FROM core.dim_county;
CREATE INDEX ON areas USING gist(geom);
ANALYZE pieces, areas;
WITH overlap AS (
    SELECT p.day,c.geoid,sum(CASE WHEN ST_Covers(p.geom,c.geom) THEN ST_Area(c.geom)
                             ELSE ST_Area(ST_Intersection(c.geom,p.geom)) END) AS area
    FROM pieces p JOIN areas c ON ST_Intersects(p.geom,c.geom)
    GROUP BY p.day,c.geoid
)
INSERT INTO mart.smoke_coverage
SELECT d.day,c.geoid,least(1.0,coalesce(o.area,0)/ST_Area(c.geom))
FROM (SELECT DISTINCT day FROM incoming_hms) d CROSS JOIN areas c
LEFT JOIN overlap o USING(day,geoid);
GRANT SELECT ON core.hms_day,core.hms_plume,mart.smoke_coverage TO atlas_reader;
COMMIT;
