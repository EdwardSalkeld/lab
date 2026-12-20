import json
import unittest
from datetime import date
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import backfill


def sample():
    # London midnight on either side of the spring clock change, 23 hours apart.
    charts = []
    for name, unit, value in [
        ("Temperature Min", "°C", -1),
        ("Temperature Max", "°C", 8),
        ("Humidity", "%", None),
        ("Rain", " cm", 0),
        ("Wind Speed", " mph", 6),
        ("Gust Speed", " mph", 10),
    ]:
        points = [[1743292800, value], [1743375600, value]]
        charts.append(
            f'yaxis: + "{unit}" name: "{name}", data: {json.dumps(points)} }}'
        )
    vector = {"dir": "", "speed": "2.3", "max": "10"}
    return "\n".join(charts) + "var raw_data = " + json.dumps([vector, vector]) + ";"


class BackfillTest(unittest.TestCase):
    def test_local_dates_and_missing_fields(self):
        rows = backfill.daily_rows(sample(), 2025, date(2025, 4, 1))
        self.assertEqual(
            [row[0] for row in rows], [date(2025, 3, 30), date(2025, 3, 31)]
        )
        self.assertEqual(rows[0][1:], (-1, 8, None, 0, 6, 10, 2.3, None))
        self.assertEqual(
            backfill.daily_rows(sample(), 2025, date(2025, 3, 31)), rows[:1]
        )

    def test_reject_wrong_year_or_misalignment(self):
        with self.assertRaises(ValueError):
            backfill.daily_rows(sample(), 2024, date(2026, 1, 1))
        with self.assertRaises(ValueError):
            backfill.daily_rows(
                sample().replace("1743292800", "1743375600", 1), 2025, date(2026, 1, 1)
            )

    @patch("backfill.psycopg2.connect")
    @patch("backfill.fetch", return_value=sample())
    def test_preview_reuses_file_without_database(self, fetch, connect):
        with (
            TemporaryDirectory() as tmp,
            patch(
                "sys.argv", ["backfill", "2025", "--file", str(Path(tmp) / "year.html")]
            ),
        ):
            backfill.main()
            backfill.main()
        fetch.assert_called_once_with("/year-2025.html")
        connect.assert_not_called()
