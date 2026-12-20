CREATE TABLE IF NOT EXISTS observations (
    interval_start timestamptz PRIMARY KEY, temperature_c real,
    humidity_pct real CHECK (humidity_pct BETWEEN 0 AND 100),
    wind_mph real CHECK (wind_mph >= 0),
    wind_from_deg real CHECK (wind_from_deg BETWEEN 0 AND 360),
    gust_mph real CHECK (gust_mph >= 0)
);
CREATE TABLE IF NOT EXISTS rain_windows (
    interval_start timestamptz PRIMARY KEY,
    rain_mm numeric CHECK (rain_mm >= 0)
);
CREATE OR REPLACE VIEW hourly_rain AS
    SELECT * FROM rain_windows
    WHERE extract(epoch FROM interval_start)::bigint % 3600 = 0;

CREATE TABLE IF NOT EXISTS daily_archive (
    local_date date PRIMARY KEY,
    min_temperature_c real, max_temperature_c real,
    humidity_pct real CHECK (humidity_pct BETWEEN 0 AND 100),
    rain_mm numeric CHECK (rain_mm >= 0),
    wind_speed_chart_mph real CHECK (wind_speed_chart_mph >= 0),
    gust_mph real CHECK (gust_mph >= 0),
    mean_wind_mph real CHECK (mean_wind_mph >= 0),
    wind_from_deg real CHECK (wind_from_deg BETWEEN 0 AND 360),
    CHECK (min_temperature_c <= max_temperature_c)
);
