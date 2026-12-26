-- Pool county-days, not daily percentages. Reject seven-row frames with gaps.
WITH daily AS (
    SELECT year, obs_date, count(*) AS n, count(*) FILTER (WHERE aqi > 100) AS high
    FROM observations GROUP BY year, obs_date
), windows AS (
    SELECT year, obs_date AS end_date, min(obs_date) OVER w AS start_date,
           sum(n) OVER w AS observations, sum(high) OVER w AS high,
           count(*) OVER w AS days
    FROM daily
    WINDOW w AS (PARTITION BY year ORDER BY obs_date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW)
), ranked AS (
    SELECT *, row_number() OVER (
        PARTITION BY year ORDER BY CAST(high AS DOUBLE) / observations DESC, end_date
    ) AS position
    FROM windows WHERE days = 7 AND end_date = start_date + INTERVAL '6 days'
)
SELECT year, start_date, end_date, observations, high FROM ranked
WHERE position = 1 ORDER BY year
