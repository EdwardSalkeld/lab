from contextlib import closing
import importlib.util
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("music-integrity.py")
spec = importlib.util.spec_from_file_location("music_integrity", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class IntegrityTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.beets = self.root / "beets.db"
        self.nav = self.root / "nav.db"
        with closing(sqlite3.connect(self.beets)) as db, db:
            db.executescript("""
              create table albums (id integer, albumartist text, album text);
              create table items (album_id integer, path blob);
              insert into albums values (1, 'Artist', 'Album');
              insert into items values (1, '/legacy/one.flac'), (1, '/music/two.flac');
            """)
        with closing(sqlite3.connect(self.nav)) as db, db:
            db.executescript("""
              create table media_file (path text, album_id text, missing integer,
                  album_artist text, album text, title text);
              insert into media_file values ('one.flac', 'a', 0, 'Artist', 'Album', 'One');
              insert into media_file values ('two.flac', 'b', 0, 'Guest', 'Album', 'Two');
              insert into media_file values ('gone.flac', 'c', 1, 'Artist', 'Old', 'Gone');
            """)

    def test_split_and_missing_and_paths(self):
        result = module.check(self.beets, self.nav, "/music", "/legacy")
        self.assertEqual(len(result["split"]), 1)
        self.assertEqual(result["split"][0]["navidrome_album_ids"], ["a", "b"])
        self.assertEqual(result["missing"][0]["path"], "gone.flac")
        self.assertEqual(result["unmatched"], [])
        with closing(sqlite3.connect(self.nav)) as db, db:
            db.execute("update media_file set album_id='a' where path='two.flac'")
        self.assertEqual(
            module.check(self.beets, self.nav, "/music", "/legacy")["split"], []
        )

    def test_duplicate_matches_and_unmatched_paths(self):
        with closing(sqlite3.connect(self.beets)) as db, db:
            db.executemany(
                "insert into items values (1, ?)",
                [
                    ("one.flac",),
                    ("/legacy/gone.flac",),
                    ("/music/unindexed.flac",),
                    ("/music-other/two.flac",),
                ],
            )
        with closing(sqlite3.connect(self.nav)) as db, db:
            db.executemany(
                "insert into media_file values ('one.flac', ?, 0, 'Artist', 'Album', 'One')",
                [("d",), ("a",)],
            )

        result = module.check(self.beets, self.nav, "/music/", "/legacy/")
        self.assertEqual(result["beets_tracks"], 6)
        self.assertCountEqual(
            result["unmatched"],
            ["gone.flac", "unindexed.flac", "/music-other/two.flac"],
        )
        self.assertEqual(result["split"][0]["navidrome_album_ids"], ["a", "b", "d"])

    def test_failure_is_logged_and_exported(self):
        out = self.root / "out"
        cmd = [
            sys.executable,
            str(SCRIPT),
            "--beets",
            str(self.beets),
            "--navidrome",
            str(self.root / "absent"),
            "--music-root",
            "/music",
            "--legacy-root",
            "/legacy",
            "--output",
            str(out),
        ]
        result = subprocess.run(cmd, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn('"status": "error"', (out / "check.log").read_text())
        self.assertIn(
            "music_library_integrity_success 0", (out / "integrity.prom").read_text()
        )


if __name__ == "__main__":
    unittest.main()
