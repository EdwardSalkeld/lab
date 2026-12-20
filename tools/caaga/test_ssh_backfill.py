import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import ssh_backfill


class SSHTest(unittest.TestCase):
    def test_reject_other_commands(self):
        for cmd in [
            "",
            "bash",
            "apply 2027",
            "preview 2025; id",
            "status\n",
            "apply 2024 --file x",
        ]:
            with self.subTest(cmd=cmd), self.assertRaises(SystemExit):
                ssh_backfill.run(cmd)

    @patch("ssh_backfill.psycopg2.connect")
    @patch("ssh_backfill.backfill.daily_rows", return_value=[("2025-01-01",)])
    @patch("ssh_backfill.fetch", return_value="page")
    def test_only_preview_can_fetch(self, fetch, parse, connect):
        with (
            TemporaryDirectory() as tmp,
            patch.object(ssh_backfill, "CACHE", Path(tmp)),
        ):
            with self.assertRaises(SystemExit):
                ssh_backfill.run("apply 2025")
            fetch.assert_not_called()
            ssh_backfill.run("preview 2025")
            ssh_backfill.run("preview 2025")
            connect.assert_not_called()
            fetch.assert_called_once_with("/year-2025.html")
