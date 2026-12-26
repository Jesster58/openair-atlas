-- Same grain and thresholds as mart.county_year and mart.national_day.
SELECT year, max(obs_date) AS through, count(DISTINCT geoid) AS counties,
       count(*) AS observations, count(*) FILTER (WHERE aqi > 100) AS high,
       count(*) FILTER (WHERE aqi > 100 AND defining_parameter = 'PM2.5') AS pm25,
       count(*) FILTER (WHERE aqi > 100 AND defining_parameter = 'Ozone') AS ozone
FROM observations
GROUP BY year
ORDER BY year
