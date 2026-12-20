"""Import the rolling charts from CAAGA's static current conditions page."""

import itertools
import json
import re
from http.client import HTTPSConnection

import psycopg2
from psycopg2.extras import execute_values


def fetch(path="/index.html"):
    # A single request, including on errors, throttling or redirects.
    conn = HTTPSConnection("www.caagawx.org", timeout=20)
    try:
        conn.request(
            "GET",
            path,
            headers={"User-Agent": "CAAGA-member-weather/1.0"},
        )
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Station returned HTTP {response.status}")
        data = response.read(1_000_001)
        if len(data) > 1_000_000:
            raise ValueError("Unexpectedly large weather page")
        return data.decode()
    finally:
        conn.close()


def chart(page, name, unit):
    before, marker, after = page.partition(f'name: "{name}"')
    if not marker or f'+ "{unit}"' not in before.rsplit("yaxis:", 1)[-1]:
        raise ValueError(f"Missing or unexpected units for {name}")
    body = after.split("data:", 1)[1].split("}", 1)[0].strip()
    rows = json.loads(re.sub(r",\s*\]$", "]", body))
    return rows


def wind_vectors(page):
    raw = page.split("var raw_data = ", 1)[1].split(";", 1)[0].strip()
    return json.loads(re.sub(r",\s*\]$", "]", raw.replace("'", '"')))


def parse(page):
    def series(name, unit, step=300):
        rows = chart(page, name, unit)
        times = [t for t, _ in rows]
        if not times or any(b - a != step for a, b in itertools.pairwise(times)):
            raise ValueError(f"Invalid timestamps for {name}")
        return rows

    temps = series("Temperature", "°C")
    humidity = series("Humidity", "%")
    gusts = series("Gust Speed", " mph")
    rain = series("Rain", " cm", 3600)
    # The wind rose has unrounded speeds and bearings but no timestamps.
    # Check alignment against the timestamped gust chart before joining.
    vectors = wind_vectors(page)
    observations = []
    for (t, temp), (h, rh), (g, gust), wind in zip(
        temps, humidity, gusts, vectors, strict=True
    ):
        if t != h or t != g or abs(float(wind["max"]) - gust) > 0.51:
            raise ValueError("Misaligned wind or humidity data")
        direction = float(wind["dir"]) if wind["dir"] else None
        observations.append(
            (t, temp, rh, float(wind["speed"]), direction, float(wind["max"]))
        )
    return observations, rain


def save(cur, page):
    observations, rain = parse(page)
    cur.execute("""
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
    """)
    for table, rows, template in [
        ("observations", observations, "(to_timestamp(%s),%s,%s,%s,%s,%s)"),
        ("rain_windows", rain, "(to_timestamp(%s),%s::numeric * 10)"),
    ]:
        inserted = execute_values(
            cur,
            f"INSERT INTO {table} VALUES %s ON CONFLICT DO NOTHING RETURNING interval_start",
            rows,
            template=template,
            fetch=True,
        )
        print(f"{table}: {len(inserted)} new of {len(rows)}")


if __name__ == "__main__":
    with (
        psycopg2.connect("dbname=caaga host=/run/postgresql") as db,
        db.cursor() as cursor,
    ):
        save(cursor, fetch())
