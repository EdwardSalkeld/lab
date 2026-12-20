-- Completed London days only. Generate missing dates so charts break at gaps.
CREATE OR REPLACE VIEW daily_weather AS
WITH samples AS (
    SELECT (interval_start AT TIME ZONE 'Europe/London')::date AS day,
           min(temperature_c) AS low, max(temperature_c) AS high,
           avg(humidity_pct) AS humidity, avg(wind_mph) AS wind,
           max(gust_mph) AS gust, count(*) AS readings
    FROM observations GROUP BY 1
), rain AS (
    SELECT (interval_start AT TIME ZONE 'Europe/London')::date AS day,
           sum(rain_mm) AS mm, count(rain_mm) AS hours
    FROM hourly_rain GROUP BY 1
), dates AS (
    SELECT first_day + i AS day
    FROM (SELECT least((SELECT min(local_date) FROM daily_archive),
                       (SELECT min(day) FROM samples), (SELECT min(day) FROM rain)) AS first_day) bounds,
         generate_series(0, (now() AT TIME ZONE 'Europe/London')::date - first_day - 1) i
), calendar AS (
    SELECT day, extract(epoch FROM
        (((day + 1)::timestamp AT TIME ZONE 'Europe/London') -
         (day::timestamp AT TIME ZONE 'Europe/London'))) / 3600 AS hours
    FROM dates
)
SELECT c.day AS local_date,
       coalesce(a.min_temperature_c, s.low) AS min_temperature_c,
       coalesce(a.max_temperature_c, s.high) AS max_temperature_c,
       coalesce(a.humidity_pct, s.humidity) AS humidity_pct,
       coalesce(a.mean_wind_mph, s.wind) AS mean_wind_mph,
       coalesce(a.gust_mph, s.gust) AS gust_mph,
       coalesce(a.rain_mm, CASE WHEN r.hours = c.hours THEN r.mm END) AS rain_mm,
       a.local_date IS NOT NULL AS archived,
       coalesce(s.readings, 0) AS readings, c.hours * 12 AS expected_readings
FROM calendar c
LEFT JOIN daily_archive a ON a.local_date = c.day
LEFT JOIN samples s ON s.day = c.day
LEFT JOIN rain r ON r.day = c.day;

GRANT CONNECT ON DATABASE caaga TO grafana;
GRANT USAGE ON SCHEMA public TO grafana;
GRANT SELECT ON observations, hourly_rain, daily_weather TO grafana;
