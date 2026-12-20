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
