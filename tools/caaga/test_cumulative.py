"""Run with CAAGA_TEST_DSN set to a local test PostgreSQL database."""

import json
import os
import unittest
from pathlib import Path

import psycopg2

DASHBOARD = (
    Path(__file__).resolve().parents[2]
    / "nixos/hosts/partridge/grafana/dashboards/weather/caaga-comparison.json"
)


class RainChartTest(unittest.TestCase):
    @unittest.skipUnless(os.getenv("CAAGA_TEST_DSN"), "requires PostgreSQL")
    def test_years_have_independent_dates(self):
        panels = json.loads(DASHBOARD.read_text())["panels"]
        panel = next(p for p in panels if p["id"] == 8)
        (transform,) = panel["transformations"]
        self.assertEqual(transform["id"], "partitionByValues")
        self.assertEqual(transform["options"]["fields"], ["Year"])
        sql = panel["targets"][0]["rawSql"].replace(
            "$__timeFilter(local_date::timestamp AT TIME ZONE 'Europe/London')",
            "local_date >= DATE '2024-02-28'",
        )
        with psycopg2.connect(os.environ["CAAGA_TEST_DSN"]) as db, db.cursor() as cur:
            cur.execute("""
                CREATE TEMP TABLE daily_weather(local_date date, rain_mm numeric) ON COMMIT DROP;
                INSERT INTO daily_weather VALUES
                ('2024-01-01', 5), ('2024-02-29', 1), ('2024-12-31', 3),
                ('2025-02-28', 2), ('2025-03-01', NULL), ('2025-03-02', 0),
                ('2025-03-03', 4), ('2025-03-04', NULL);
                SET LOCAL TIME ZONE 'UTC';
            """)
            cur.execute(sql)
            self.assertEqual(
                [(year, day.strftime("%m-%d"), total) for day, year, total in cur],
                [
                    ("2024", "02-29", 6),
                    ("2024", "12-31", 9),
                    ("2025", "02-28", 2),
                    ("2025", "03-02", 2),
                    ("2025", "03-03", 6),
                ],
            )
