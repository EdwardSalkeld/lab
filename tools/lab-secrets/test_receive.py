import grp
import json
import os
from pathlib import Path
import pwd
import stat
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("receive.py")
VALUES = {
    "API_TOKEN": "sentinel-token-7f3a",
    "DB_PASSWORD": "sentinel-password-91c2",
    "WEBHOOK": "sentinel-webhook-e44d",
}


def user_and_group():
    try:
        return (
            pwd.getpwuid(os.getuid()).pw_name,
            grp.getgrgid(os.getgid()).gr_name,
        )
    except KeyError:
        return None


class ReceiveTest(unittest.TestCase):
    def setUp(self):
        names = user_and_group()
        if names is None:
            self.skipTest("the test user or group has no name")
        self.owner, self.group = names
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.dir = self.root / "lab-secrets"
        self.dir.mkdir(mode=0o711)
        self.log = self.root / "systemctl.log"
        self.systemctl = self.root / "systemctl"
        self.systemctl.write_text(
            f"#!{sys.executable}\n"
            "import sys\n"
            f"open({str(self.log)!r}, 'a').write(' '.join(sys.argv[1:]) + '\\n')\n"
            "sys.exit(3 if sys.argv[-1] == 'broken.service' else 0)\n"
        )
        self.systemctl.chmod(0o755)
        self.write_spec(
            {
                "app.env": {
                    "env": {"API_TOKEN": "app_token", "DB_PASSWORD": "app_db"},
                    "mode": "0440",
                    "restartUnits": ["app.service", "shared.service"],
                },
                "hook.env": {
                    "env": {"WEBHOOK": "hook_url"},
                    "restartUnits": ["shared.service", "broken.service"],
                },
            }
        )

    def write_spec(self, files):
        spec = {
            name: {
                "owner": self.owner,
                "group": self.group,
                "mode": "0400",
                "restartUnits": [],
                **entry,
            }
            for name, entry in files.items()
        }
        self.spec = self.root / "spec.json"
        self.spec.write_text(json.dumps({"files": spec}))

    def bundle(self, **changes):
        files = {
            "app.env": {
                "API_TOKEN": VALUES["API_TOKEN"],
                "DB_PASSWORD": VALUES["DB_PASSWORD"],
            },
            "hook.env": {"WEBHOOK": VALUES["WEBHOOK"]},
        }
        files.update(changes)
        return json.dumps({"files": files}).encode()

    def run_receiver(self, stdin, command="lab-secrets-receive"):
        env = {k: v for k, v in os.environ.items() if k != "SSH_ORIGINAL_COMMAND"}
        if command is not None:
            env["SSH_ORIGINAL_COMMAND"] = command
        result = subprocess.run(
            [
                sys.executable,
                "-I",
                SCRIPT,
                "--spec",
                self.spec,
                "--dir",
                self.dir,
                "--systemctl",
                self.systemctl,
            ],
            input=stdin,
            env=env,
            capture_output=True,
            check=False,
        )
        output = (result.stdout + result.stderr).decode()
        for value in [*VALUES.values(), "sentinel"]:
            self.assertNotIn(value, output)
        return result.returncode, result.stdout.decode(), result.stderr.decode()

    def restarts(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def listing(self):
        return sorted(p.name for p in self.dir.iterdir())

    def assert_rejected(self, stdin, reason):
        rc, out, err = self.run_receiver(stdin)
        self.assertEqual(rc, 1, err)
        self.assertEqual(out, "")
        self.assertIn(reason, err)
        self.assertIn("nothing was written", err)
        self.assertEqual(self.listing(), [])
        self.assertEqual(self.restarts(), [])
        return err

    def test_writes_files_and_restarts_units(self):
        rc, out, err = self.run_receiver(self.bundle())
        self.assertEqual(rc, 1, "broken.service failing to restart sets rc 1")
        self.assertEqual(
            (self.dir / "app.env").read_text(),
            f"API_TOKEN={VALUES['API_TOKEN']}\nDB_PASSWORD={VALUES['DB_PASSWORD']}\n",
        )
        self.assertEqual(
            (self.dir / "hook.env").read_text(), f"WEBHOOK={VALUES['WEBHOOK']}\n"
        )
        app = (self.dir / "app.env").stat()
        self.assertEqual(stat.S_IMODE(app.st_mode), 0o440)
        self.assertEqual(stat.S_IMODE((self.dir / "hook.env").stat().st_mode), 0o400)
        self.assertEqual((app.st_uid, app.st_gid), (os.getuid(), os.getgid()))
        self.assertEqual(self.listing(), ["app.env", "hook.env"])
        self.assertEqual(
            self.restarts(),
            [
                "try-restart -- app.service",
                "try-restart -- broken.service",
                "try-restart -- shared.service",
            ],
        )
        self.assertIn("app.env: changed\n", out)
        self.assertIn("hook.env: changed\n", out)
        self.assertIn("restarted: app.service\n", out)
        self.assertIn("restarted: shared.service\n", out)
        self.assertIn("restart failed: broken.service", err)

    def test_second_run_is_unchanged(self):
        self.run_receiver(self.bundle())
        self.log.unlink()
        rc, out, _ = self.run_receiver(self.bundle())
        self.assertEqual(rc, 0)
        self.assertEqual(out, "app.env: unchanged\nhook.env: unchanged\n")
        self.assertEqual(self.restarts(), [])

    def test_changed_value_restarts_only_its_units(self):
        self.run_receiver(self.bundle())
        self.log.unlink()
        rc, out, _ = self.run_receiver(
            self.bundle(**{"app.env": {"API_TOKEN": "sentinel-2", "DB_PASSWORD": "x"}})
        )
        self.assertEqual(rc, 0)
        self.assertIn("app.env: changed\n", out)
        self.assertIn("hook.env: unchanged\n", out)
        self.assertEqual(
            self.restarts(),
            ["try-restart -- app.service", "try-restart -- shared.service"],
        )

    def test_wrong_mode_is_rewritten(self):
        self.run_receiver(self.bundle())
        (self.dir / "hook.env").chmod(0o644)
        _, out, _ = self.run_receiver(self.bundle())
        self.assertIn("hook.env: changed\n", out)
        self.assertEqual(stat.S_IMODE((self.dir / "hook.env").stat().st_mode), 0o400)

    def test_wrong_command_is_refused(self):
        for command in (None, "", "lab-secrets-receive extra", "lab-switch"):
            rc, _, err = self.run_receiver(self.bundle(), command)
            self.assertEqual(rc, 2, command)
            self.assertIn("unsupported remote command", err)
        self.assertEqual(self.listing(), [])

    def test_extra_file_rejected(self):
        err = self.assert_rejected(
            self.bundle(**{"sentinel-name.env": {"X": "y"}}), "1 undeclared file(s)"
        )
        self.assertNotIn("sentinel-name", err)

    def test_missing_file_rejected(self):
        bundle = json.loads(self.bundle())
        del bundle["files"]["hook.env"]
        self.assert_rejected(json.dumps(bundle).encode(), "missing file hook.env")

    def test_extra_variable_rejected(self):
        self.assert_rejected(
            self.bundle(**{"hook.env": {"WEBHOOK": "a", "sentinel_extra": "b"}}),
            "hook.env: 1 undeclared variable(s)",
        )

    def test_missing_variable_rejected(self):
        self.assert_rejected(
            self.bundle(**{"app.env": {"API_TOKEN": VALUES["API_TOKEN"]}}),
            "app.env: missing variable DB_PASSWORD",
        )

    def test_bad_values_rejected(self):
        for bad in ("sentinel\nX=1", "sentinel\r", "sentinel\0", 5, None):
            with self.subTest(bad=bad):
                self.assert_rejected(
                    self.bundle(**{"hook.env": {"WEBHOOK": bad}}), "hook.env: WEBHOOK"
                )

    def test_values_systemd_would_alter_rejected(self):
        cases = {
            "sentinel\\": "a backslash or quote",
            'sentinel"': "a backslash or quote",
            "sentinel'": "a backslash or quote",
            " sentinel": "leading or trailing whitespace",
            "sentinel\t": "leading or trailing whitespace",
        }
        for bad, reason in cases.items():
            with self.subTest(bad=bad):
                self.assert_rejected(
                    self.bundle(**{"hook.env": {"WEBHOOK": bad}}),
                    f"hook.env: WEBHOOK has {reason}",
                )

    def test_oversize_input_rejected(self):
        big = "sentinel" * (1024 * 1024 // 8)
        self.assert_rejected(
            self.bundle(**{"hook.env": {"WEBHOOK": big}}), "larger than 1048576 bytes"
        )

    def test_malformed_input_rejected(self):
        cases = {
            b"sentinel not json": "not valid UTF-8 JSON",
            b'"\xffsentinel"': "not valid UTF-8 JSON",
            b'{"files": {}, "sentinel": 1}': 'only a "files" key',
            b'{"files": {}, "files": {}}': "repeats a key",
            b"[]": 'only a "files" key',
            b'{"files": ["sentinel"]}': '"files" must be an object',
            self.bundle(**{"hook.env": "sentinel"}): "hook.env: must be an object",
        }
        for stdin, reason in cases.items():
            with self.subTest(reason=reason):
                self.assert_rejected(stdin, reason)

    def test_unknown_owner_rejected(self):
        self.write_spec(
            {
                "app.env": {"env": {"API_TOKEN": "a", "DB_PASSWORD": "b"}},
                "hook.env": {"env": {"WEBHOOK": "c"}, "owner": "lab-no-such-user"},
            }
        )
        self.assert_rejected(self.bundle(), "user lab-no-such-user does not exist")

    def test_rejection_leaves_existing_files_alone(self):
        self.run_receiver(self.bundle())
        before = {p.name: p.read_bytes() for p in self.dir.iterdir()}
        rc, _, _ = self.run_receiver(
            self.bundle(**{"hook.env": {"WEBHOOK": "sentinel\n"}})
        )
        self.assertEqual(rc, 1)
        self.assertEqual({p.name: p.read_bytes() for p in self.dir.iterdir()}, before)

    def test_undeclared_files_removed(self):
        (self.dir / "retired.env").write_text("OLD=sentinel\n")
        (self.dir / ".lab-secrets-tmp-0123456789abcdef").write_text("stale")
        (self.dir / "subdir").mkdir()
        _, out, _ = self.run_receiver(self.bundle())
        self.assertIn("removed: retired.env\n", out)
        self.assertIn("removed: .lab-secrets-tmp-0123456789abcdef\n", out)
        self.assertEqual(self.listing(), ["app.env", "hook.env", "subdir"])

    def test_symlinks_not_followed(self):
        outside = self.root / "outside"
        outside.write_text("keep\n")
        (self.dir / "hook.env").symlink_to(outside)
        (self.dir / "stray").symlink_to(outside)
        self.run_receiver(self.bundle())
        self.assertEqual(outside.read_text(), "keep\n")
        self.assertFalse((self.dir / "hook.env").is_symlink())
        self.assertEqual(
            (self.dir / "hook.env").read_text(), f"WEBHOOK={VALUES['WEBHOOK']}\n"
        )
        self.assertTrue((self.dir / "stray").is_symlink())

    def test_fifo_at_declared_name_replaced(self):
        os.mkfifo(self.dir / "hook.env")
        self.run_receiver(self.bundle())
        self.assertTrue((self.dir / "hook.env").is_file())

    def test_directory_symlink_refused(self):
        real = self.root / "real"
        real.mkdir()
        self.dir.rmdir()
        self.dir.symlink_to(real)
        rc, _, err = self.run_receiver(self.bundle())
        self.assertEqual(rc, 1)
        self.assertIn("cannot open", err)
        self.assertEqual(list(real.iterdir()), [])

    def test_no_temp_files_left(self):
        self.run_receiver(self.bundle())
        self.run_receiver(self.bundle(**{"hook.env": {"WEBHOOK": "other"}}))
        self.assertFalse([n for n in self.listing() if n.startswith(".")])


if __name__ == "__main__":
    unittest.main()
