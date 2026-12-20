import unittest
from unittest.mock import patch

import collect

PAGE = """
yaxis: + "°C" name: "Temperature", data: [[0, 2.5], [300, 3],] }
yaxis: + " mph" name: "Gust Speed", data: [[0, 4], [300, 0],] }
yaxis: + "%" name: "Humidity", data: [[0, 90], [300, 92],] }
yaxis: + " cm" name: "Rain", data: [[0, 0.02],] }
var raw_data = [
{'dir': "112.5", 'speed': "3.6", 'max': "4.0"},
{'dir': "", 'speed': "0.0", 'max': "0.0"},
];
"""


class CollectorTest(unittest.TestCase):
    def test_vectors(self):
        rows, rain = collect.parse(PAGE)
        self.assertEqual(rows[0], (0, 2.5, 90, 3.6, 112.5, 4))
        self.assertIsNone(rows[1][4])
        self.assertEqual(rain, [[0, 0.02]])

    def test_incompatible_page(self):
        for before, after in [(" cm", " mm"), ("300, 92", "600, 92"), ("4.0", "9.0")]:
            with self.subTest(before=before), self.assertRaises(ValueError):
                collect.parse(PAGE.replace(before, after))

    @patch("collect.HTTPSConnection")
    def test_no_retries_or_redirects(self, connection):
        for status in (301, 429, 503):
            conn = connection.return_value
            conn.reset_mock()
            conn.getresponse.return_value.status = status
            with self.assertRaises(RuntimeError):
                collect.fetch()
            conn.request.assert_called_once()
            conn.close.assert_called_once()
