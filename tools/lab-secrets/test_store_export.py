import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("store_export.py")
HEADER = b"age-encryption.org/v1\n"


def framed(data, length=None, digest=None):
    length = len(data) if length is None else length
    digest = digest or hashlib.sha256(data).hexdigest()
    return f"{length} {digest}\n".encode() + data


class StoreExportTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name) / "export"
        self.dir.mkdir()

    def run_export(
        self, data, command="lab-secrets-store-export", keep=3, directory=None
    ):
        env = dict(os.environ, SSH_ORIGINAL_COMMAND=command)
        return subprocess.run(
            [
                sys.executable,
                "-I",
                str(SCRIPT),
                "--dir",
                str(directory or self.dir),
                "--keep",
                str(keep),
            ],
            input=data,
            capture_output=True,
            check=False,
            env=env,
        )

    def exports(self):
        return sorted(p.name for p in self.dir.iterdir())

    def test_saves_an_age_file_under_todays_date(self):
        result = self.run_export(framed(HEADER + b"-> X25519 stanza\nbody"))
        self.assertEqual(result.returncode, 0, result.stderr)
        [name] = self.exports()
        self.assertRegex(name, r"^lab-secrets-\d{4}-\d{2}-\d{2}\.age$")
        self.assertEqual(
            (self.dir / name).read_bytes(), HEADER + b"-> X25519 stanza\nbody"
        )
        self.assertEqual(os.stat(self.dir / name).st_mode & 0o777, 0o640)
        self.assertIn(b"saved " + name.encode(), result.stdout)

    def test_a_second_export_the_same_day_replaces_the_first(self):
        self.run_export(framed(HEADER + b"first"))
        self.run_export(framed(HEADER + b"second"))
        [name] = self.exports()
        self.assertEqual((self.dir / name).read_bytes(), HEADER + b"second")

    def test_keeps_only_the_newest(self):
        for day in ("2026-01-01", "2026-01-02", "2026-01-03", "2026-01-04"):
            (self.dir / f"lab-secrets-{day}.age").write_bytes(HEADER + b"old")
        (self.dir / ".lab-secrets-export-tmp-abc").write_bytes(b"partial")
        (self.dir / "unrelated").write_bytes(b"left alone")
        result = self.run_export(framed(HEADER + b"new"), keep=3)
        self.assertEqual(result.returncode, 0, result.stderr)
        names = self.exports()
        self.assertNotIn("lab-secrets-2026-01-01.age", names)
        self.assertNotIn("lab-secrets-2026-01-02.age", names)
        self.assertNotIn(".lab-secrets-export-tmp-abc", names)
        self.assertIn("unrelated", names)
        self.assertEqual(len([n for n in names if n.startswith("lab-secrets-")]), 3)

    def test_rejects_plaintext(self):
        result = self.run_export(
            framed(b'[{"key": "k", "value": "sentinel-value-5c1e"}]')
        )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.exports(), [])
        self.assertNotIn(b"sentinel", result.stdout + result.stderr)

    def test_rejects_a_header_with_no_body(self):
        self.assertEqual(self.run_export(framed(HEADER)).returncode, 1)
        self.assertEqual(self.exports(), [])

    def test_rejects_an_oversized_export(self):
        result = self.run_export(framed(HEADER + b"x" * (8 * 1024 * 1024)))
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.exports(), [])

    def test_a_cut_off_upload_keeps_the_days_good_export(self):
        self.run_export(framed(HEADER + b"complete"))
        [name] = self.exports()
        whole = HEADER + b"complete and longer"
        result = self.run_export(framed(whole)[:-5])
        self.assertEqual(result.returncode, 1)
        self.assertIn(b"export ended after", result.stderr)
        self.assertEqual((self.dir / name).read_bytes(), HEADER + b"complete")

    def test_rejects_a_wrong_digest(self):
        data = HEADER + b"body"
        result = self.run_export(framed(data, digest="0" * 64))
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.exports(), [])

    def test_rejects_extra_bytes(self):
        data = HEADER + b"body"
        result = self.run_export(framed(data) + b"more")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.exports(), [])

    def test_rejects_a_missing_frame(self):
        self.assertEqual(self.run_export(HEADER + b"body").returncode, 1)
        self.assertEqual(self.exports(), [])

    def test_rejects_any_other_command(self):
        result = self.run_export(framed(HEADER + b"body"), command="sh")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.exports(), [])

    def test_missing_directory_writes_nothing(self):
        result = self.run_export(
            framed(HEADER + b"body"), directory=self.dir / "absent"
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn(b"nothing was written", result.stderr)


if __name__ == "__main__":
    unittest.main()
