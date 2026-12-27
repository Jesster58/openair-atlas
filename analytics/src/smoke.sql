-- Only dates actually mapped by NOAA and counties observed by EPA enter either group.
SELECT obs_date, CASE WHEN fraction > 0 THEN 'Mapped' ELSE 'None mapped' END AS coverage,
       count(*) AS reporting, count(*) FILTER (WHERE aqi > 100) AS high,
       count(*) FILTER (WHERE aqi > 100 AND defining_parameter = 'PM2.5') AS pm25,
       count(*) FILTER (WHERE aqi > 100 AND defining_parameter = 'Ozone') AS ozone
FROM observations o JOIN hms h ON o.geoid=h.geoid AND o.obs_date=h.day
GROUP BY 1,2 ORDER BY 1,2
