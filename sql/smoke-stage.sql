BEGIN;
SELECT pg_advisory_xact_lock(1860000);
CREATE TEMP TABLE incoming_hms (
    day date NOT NULL, sha text NOT NULL, wkt text NOT NULL,
    density text NOT NULL CHECK (density IN ('Light','Medium','Heavy'))
) ON COMMIT DROP;
COPY incoming_hms FROM STDIN CSV;
