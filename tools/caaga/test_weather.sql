-- Run in a disposable database after schema.sql and weather.sql.
BEGIN;
TRUNCATE observations, rain_windows, daily_archive;
INSERT INTO rain_windows
SELECT t, 1 FROM generate_series('2024-03-31 00:00Z'::timestamptz,
                                '2024-03-31 22:00Z', interval '1 hour') t;
INSERT INTO rain_windows
SELECT t, 1 FROM generate_series('2024-10-26 23:00Z'::timestamptz,
                                '2024-10-27 23:00Z', interval '1 hour') t;
INSERT INTO rain_windows VALUES ('2024-03-31 00:15Z', 100), ('2024-04-01 04:00Z', 3);
INSERT INTO observations VALUES ('2024-03-31 23:00Z', -2, 80, 4, 180, 9);
DO $$
BEGIN
    ASSERT (SELECT rain_mm = 23 AND expected_readings = 276 FROM daily_weather WHERE local_date = '2024-03-31');
    ASSERT (SELECT rain_mm = 25 AND expected_readings = 300 FROM daily_weather WHERE local_date = '2024-10-27');
    ASSERT (SELECT rain_mm IS NULL AND min_temperature_c = -2 FROM daily_weather WHERE local_date = '2024-04-01');
    ASSERT (SELECT min_temperature_c IS NULL AND rain_mm IS NULL FROM daily_weather WHERE local_date = '2024-04-02');
    INSERT INTO daily_archive (local_date, rain_mm) VALUES ('2024-03-31', 0);
    ASSERT (SELECT rain_mm = 0 FROM daily_weather WHERE local_date = '2024-03-31');
END $$;
ROLLBACK;
