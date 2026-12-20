# CAAGA allotment weather

Partridge fetches [Current](https://www.caagawx.org/index.html) once around
00:02, 06:02, 12:02 and 18:02 UTC. Each request reads just the HTML, about
154 kB in December 2026. No assets, redirects, retries or archive crawling.
The station publishes a rolling day, so three missed runs can normally be
recovered. Longer outages can leave gaps. A failed run waits for the next timer.

PostgreSQL database `caaga` uses local peer authentication. Chart epochs
appear to label interval starts (the 00:15 report ends with 00:10 data).
`observations` contains five-minute outdoor readings. Wind speed and direction
come from the wind rose, aligned by position and checked against gusts.
Missing bearings are NULL. Times are stored as timestamptz.

Rain is published in centimetres in one-hour windows that move with the
report. Use **hourly_rain** for sums in mm. The underlying `rain_windows`
can overlap. A late report may miss the clock hour, in which case the
next aligned report normally fills it. Missing data does not mean zero rain.

Inspect with `journalctl -u caaga` and
`sudo -u caaga psql -c 'SELECT max(interval_start) FROM observations'`.
Run offline tests with psycopg2 installed using
`python -m unittest discover -s tools/caaga` from the repo root.

## Manual historical import

The [archive](https://www.caagawx.org/archive.html) links one HTML page per
year from 2024. On Partridge, choose one listed year at a time. Preview it,
then reuse the same saved page for the write. No timer runs this command.

```sh
cache=$(sudo -u caaga mktemp -d)
sudo -u caaga caaga-backfill 2025 --file "$cache/2025.html"
sudo -u caaga caaga-backfill 2025 --file "$cache/2025.html" --apply
sudo -u caaga psql -c 'SELECT count(*), min(local_date), max(local_date) FROM daily_archive'
```

Use a fresh directory for a newer snapshot. Without a file each invocation
makes one request. No retries or redirects. Stop on server errors or throttling.
An import commits the year in one transaction and leaves existing dates alone.

Use `daily_archive` separately from the rolling tables. The annual charts
contain London calendar days, including 23 and 25 hour days. Today, future
dates and wholly empty days are skipped. Partial days retain NULL fields.
Rain is converted from cm to mm. Temperature is daily min/max. Humidity and
`wind_speed_chart_mph` preserve the station's chart values without assuming
their aggregation. Mean wind speed and bearing come from the wind rose.
Never add archive rainfall to hourly rainfall for the same day.

### Temporary SSH access for the initial import

The dedicated GVM key expires at 00:00 UTC on 20 January 2027. It permits
only `status`, `preview YEAR` and `apply YEAR` for 2024–2026 as caaga on
Partridge. For example, from the original VM:

```sh
ssh -i ~/.ssh/caaga_partridge caaga@partridge preview 2025
ssh -i ~/.ssh/caaga_partridge caaga@partridge apply 2025
ssh -i ~/.ssh/caaga_partridge caaga@partridge status
```

Preview caches each year in /var/lib/caaga-backfill. Apply always reads
the cached copy. Leave at least 30 seconds between new years. Remove the
authorized key and shell setting after import to revoke access early.

## Grafana

The Weather folder has three linked dashboards. Current shows the last
48 hours at station resolution. Long term shows completed London days.
Year comparison groups calendar months by year and averages available days.
The coverage table shows day counts. Partial rain and frost totals are lower bounds.
Any subzero reading confirms air frost. Only complete coverage can rule it out. Frost means a daily minimum below 0 °C.

The caaga-views service provisions the schema and grants Grafana SELECT on
observations, hourly_rain and daily_weather. Daily values prefer non-null
archive fields. A local rain total needs every clock hour, including on
23 and 25 hour days. Local temperature, wind and humidity on Long term
summarise whatever samples exist. For comparisons these require a full
day of readings. The archive does not report five-minute coverage.

Grafana checks PostgreSQL every five minutes. Alcachofa Alerts receives
an alert after five minutes above seven hours for observations or eight
hours for rain (hourly timestamps mark the start). Empty series also alert.
Check the caaga timer, journal and station timestamp before taking action.
These checks never fetch the station page.

Run test_weather.sql with psql -v ON_ERROR_STOP=1 in a disposable database
after applying schema.sql and weather.sql. The tests roll back their fixtures.

The cumulative rain chart sums recorded daily totals from 1 January before
filtering the display range. A shared leap-year axis keeps calendar dates
aligned. The comparison table uses the last selected day with rain data
as its cutoff and shows coverage since January, including missing days
before the archive began. Incomplete totals are lower bounds.

Air frost means a low below 0 °C. The separate 0–4 °C column flags cool
days when ground frost may be possible, especially on clear, calm nights.
The air sensor alone cannot confirm ground frost.
