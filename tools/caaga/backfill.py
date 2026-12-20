"""Import one year of CAAGA daily summaries on demand."""

import argparse
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import psycopg2
from collect import chart, fetch, wind_vectors
from psycopg2.extras import execute_values

LONDON = ZoneInfo("Europe/London")


def daily_rows(page, year, today):
    series = [
        chart(page, name, unit)
        for name, unit in [
            ("Temperature Min", "°C"),
            ("Temperature Max", "°C"),
            ("Humidity", "%"),
            ("Rain", " cm"),
            ("Wind Speed", " mph"),
            ("Gust Speed", " mph"),
        ]
    ]
    rows = []
    for points in zip(*series, wind_vectors(page), strict=True):
        *charts, wind = points
        timestamps, values = zip(*charts, strict=True)
        stamp = datetime.fromtimestamp(timestamps[0], LONDON)
        day = stamp.date()
        if (
            len(set(timestamps)) != 1
            or day.year != year
            or stamp.time() != datetime.min.time()
        ):
            raise ValueError(f"Unexpected chart timestamps at {stamp}")
        if day >= today:
            continue
        low, high, humidity, rain, speed, gust = values
        if gust is not None and abs(float(wind["max"]) - gust) > 0.51:
            raise ValueError(f"Wind data misaligned on {day}")
        mean = float(wind["speed"]) if wind["speed"] else None
        bearing = float(wind["dir"]) if wind["dir"] else None
        if all(v is None for v in (*values, mean, bearing)):
            continue
        rows.append((day, low, high, humidity, rain, speed, gust, mean, bearing))
    if not rows:
        raise ValueError("No completed days with data")
    return rows


def save(cur, rows):
    cur.execute("""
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
        )
    """)
    inserted = execute_values(
        cur,
        """
        INSERT INTO daily_archive VALUES %s
        ON CONFLICT (local_date) DO NOTHING RETURNING local_date
    """,
        rows,
        template="(%s,%s,%s,%s,%s::numeric * 10,%s,%s,%s,%s)",
        fetch=True,
    )
    return len(inserted)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("year", type=int)
    parser.add_argument(
        "--apply", action="store_true", help="write to local PostgreSQL"
    )
    parser.add_argument(
        "--file",
        type=Path,
        help="reuse a saved annual HTML page, or save it here on first download",
    )
    args = parser.parse_args()
    today = datetime.now(LONDON).date()
    if not 2024 <= args.year <= today.year:
        parser.error(f"choose a year from 2024 to {today.year}")
    if args.file and args.file.exists():
        page = args.file.read_text()
    else:
        page = fetch(f"/year-{args.year}.html")
        if args.file:
            with args.file.open("x") as output:
                output.write(page)
    rows = daily_rows(page, args.year, today)
    print(f"{len(rows)} daily summaries from {rows[0][0]} to {rows[-1][0]}")
    if not args.apply:
        print("Preview only. Use --apply to insert missing dates.")
        return
    with (
        psycopg2.connect("dbname=caaga host=/run/postgresql") as db,
        db.cursor() as cur,
    ):
        count = save(cur, rows)
    print(f"Inserted {count} new days")


if __name__ == "__main__":
    main()
