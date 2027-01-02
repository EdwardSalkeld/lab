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
HOST = "testhost"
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
        self.store = self.root / "store"
        self.store.mkdir()
        self.current = self.root / "current-system"
        self.system = self.make_system("1")
        self.current.symlink_to(self.system)
        self.profile = self.root / "profile"
        self.profile.symlink_to(self.system)
        self.fetch_root = self.root / "lab-fetch-system"
        self.log = self.root / "systemctl.log"
        self.systemctl = self.root / "systemctl"
        self.systemctl.write_text(
            f"#!{sys.executable}\n"
            "import sys\n"
            f"open({str(self.log)!r}, 'a').write(' '.join(sys.argv[1:]) + '\\n')\n"
            "if sys.argv[-1] == 'new.service':\n"
            "    if sys.argv[1] == 'show':\n"
            "        print('not-found')\n"
            "        sys.exit(0)\n"
            "    sys.exit(5)\n"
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

    def make_system(self, tag, host=HOST, store=None):
        system = (store or self.store) / f"{tag * 32}-nixos-system-{host}-26.05"
        (system / "etc/lab-secrets").mkdir(parents=True)
        return system

    def fetched(self, system):
        """As lab-fetch leaves it: the system rooted at the fetch root."""
        self.fetch_root.unlink(missing_ok=True)
        self.fetch_root.symlink_to(system)
        return system

    def link_spec(self, system, target):
        link = system / "etc/lab-secrets/spec.json"
        link.unlink(missing_ok=True)
        link.symlink_to(target)

    def write_spec(self, files, system=None):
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
        # As on a host: the system's spec is a link to a file of its own in
        # the store.
        data = json.dumps({"files": spec})
        target = self.store / f"{len(list(self.store.iterdir())):032d}-spec.json"
        target.write_text(data)
        self.link_spec(system or self.system, target)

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
                "--hostname",
                HOST,
                "--store",
                self.store,
                "--current-system",
                self.current,
                "--profile",
                self.profile,
                "--fetch-root",
                self.fetch_root,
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

    def assert_rejected(self, stdin, reason, command="lab-secrets-receive"):
        rc, out, err = self.run_receiver(stdin, command)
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

    def test_system_path_uses_that_systems_spec(self):
        target = self.fetched(self.make_system("2"))
        self.write_spec({"hook.env": {"env": {"WEBHOOK": "hook_url"}}}, target)
        bundle = json.dumps({"files": {"hook.env": {"WEBHOOK": VALUES["WEBHOOK"]}}})
        rc, out, err = self.run_receiver(
            bundle.encode(), f"lab-secrets-receive {target}"
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(out, "hook.env: changed\n")
        self.assertEqual(self.listing(), ["hook.env"])
        # Without a path the running system's spec applies, and it declares both.
        rc, out, err = self.run_receiver(bundle.encode())
        self.assertEqual(rc, 1)
        self.assertEqual(out, "")
        self.assertIn("missing file app.env", err)
        self.assertEqual(self.listing(), ["hook.env"])

    def test_staged_push_defers_missing_unit_and_restarts_existing_unit(self):
        target = self.fetched(self.make_system("2"))
        self.write_spec(
            {
                "hook.env": {
                    "env": {"WEBHOOK": "hook_url"},
                    "restartUnits": ["new.service", "shared.service"],
                }
            },
            target,
        )
        bundle = json.dumps({"files": {"hook.env": {"WEBHOOK": VALUES["WEBHOOK"]}}})
        rc, out, err = self.run_receiver(
            bundle.encode(), f"lab-secrets-receive {target}"
        )
        self.assertEqual(rc, 0, err)
        self.assertIn("hook.env: changed", out)
        self.assertIn("restart deferred until switch: new.service", out)
        self.assertIn("restarted: shared.service", out)
        self.assertEqual(self.listing(), ["hook.env"])

    def test_named_push_to_running_system_reports_missing_unit(self):
        self.write_spec(
            {
                "hook.env": {
                    "env": {"WEBHOOK": "hook_url"},
                    "restartUnits": ["new.service"],
                }
            }
        )
        bundle = json.dumps({"files": {"hook.env": {"WEBHOOK": VALUES["WEBHOOK"]}}})
        rc, _, err = self.run_receiver(
            bundle.encode(), f"lab-secrets-receive {self.system}"
        )
        self.assertEqual(rc, 1, err)
        self.assertIn("restart failed: new.service (exit 5)", err)

    def test_system_path_must_belong_to_this_host_and_store(self):
        elsewhere = self.root / "elsewhere"
        elsewhere.mkdir()
        other_host = self.make_system("2", host="otherhost")
        outside = self.make_system("3", store=elsewhere)
        for system in (other_host, outside):
            self.write_spec({"hook.env": {"env": {"WEBHOOK": "x"}}}, system)
        for command in (
            f"lab-secrets-receive {other_host}",
            f"lab-secrets-receive {outside}",
            f"lab-secrets-receive /nix/store/{'4' * 32}-nixos-system-{HOST}-26.05",
            f"lab-secrets-receive {self.system}/../{self.system.name}",
            f"lab-secrets-receive {self.store}/{'5' * 31}-nixos-system-{HOST}-x",
            f"lab-secrets-receive {self.system} extra",
            f"lab-secrets-receive  {self.system}",
            f"lab-secrets-receive {self.system} ",
        ):
            with self.subTest(command=command):
                rc, _, err = self.run_receiver(self.bundle(), command)
                self.assertEqual(rc, 2, err)
                self.assertIn("unsupported remote command", err)
        self.assertEqual(self.listing(), [])
        self.assertEqual(self.restarts(), [])

    def test_system_path_spec_must_stay_in_the_store(self):
        outside = self.root / "spec.json"
        outside.write_text((self.system / "etc/lab-secrets/spec.json").read_text())
        target = self.fetched(self.make_system("2"))
        self.link_spec(target, outside)
        self.assert_rejected(
            self.bundle(), "does not resolve inside", f"lab-secrets-receive {target}"
        )
        # The running system's spec is held to the same rule.
        self.link_spec(self.system, outside)
        self.assert_rejected(self.bundle(), "does not resolve inside")

    def test_system_path_without_spec_rejected(self):
        target = self.fetched(self.make_system("2"))
        self.assert_rejected(
            self.bundle(), "does not exist", f"lab-secrets-receive {target}"
        )
        missing = self.store / f"{'6' * 32}-nixos-system-{HOST}-26.05"
        self.assert_rejected(
            self.bundle(), "is not on this host", f"lab-secrets-receive {missing}"
        )

    def test_system_path_must_be_running_profile_or_fetched(self):
        target = self.make_system("2")
        self.write_spec({"hook.env": {"env": {"WEBHOOK": "hook_url"}}}, target)
        bundle = json.dumps({"files": {"hook.env": {"WEBHOOK": VALUES["WEBHOOK"]}}})
        command = f"lab-secrets-receive {target}"
        self.assert_rejected(bundle.encode(), "last fetched system", command)
        self.fetched(self.make_system("3"))
        self.assert_rejected(bundle.encode(), "last fetched system", command)
        self.profile.unlink()
        self.profile.symlink_to(target)
        rc, out, err = self.run_receiver(bundle.encode(), command)
        self.assertEqual(rc, 0, err)
        self.assertEqual(out, "hook.env: changed\n")
        # The running system is always accepted, by path as well as without one.
        _, out, err = self.run_receiver(
            self.bundle(), f"lab-secrets-receive {self.system}"
        )
        self.assertNotIn("rejected", err)
        self.assertIn("app.env: changed\n", out)

    def test_system_path_push_keeps_undeclared_files(self):
        self.run_receiver(self.bundle())
        target = self.fetched(self.make_system("2"))
        self.write_spec({"hook.env": {"env": {"WEBHOOK": "hook_url"}}}, target)
        bundle = json.dumps({"files": {"hook.env": {"WEBHOOK": "other"}}})
        rc, out, err = self.run_receiver(
            bundle.encode(), f"lab-secrets-receive {target}"
        )
        self.assertEqual(rc, 0, err)
        self.assertNotIn("removed", out)
        # The running system still uses app.env until the switch.
        self.assertEqual(self.listing(), ["app.env", "hook.env"])
        self.current.unlink()
        self.current.symlink_to(target)
        _, out, _ = self.run_receiver(bundle.encode())
        self.assertIn("removed: app.env\n", out)
        self.assertEqual(self.listing(), ["hook.env"])

    def test_rejection_names_the_spec_it_checked(self):
        target = self.fetched(self.make_system("2"))
        self.write_spec({"hook.env": {"env": {"WEBHOOK": "hook_url"}}}, target)
        err = self.assert_rejected(
            self.bundle(), "1 undeclared file(s)", f"lab-secrets-receive {target}"
        )
        self.assertIn(f"checked against {target}/etc/lab-secrets/spec.json", err)
        bundle = json.dumps({"files": {"hook.env": {"WEBHOOK": "x"}}})
        err = self.assert_rejected(bundle.encode(), "missing file app.env")
        self.assertIn(f"checked against {self.current}/etc/lab-secrets", err)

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

    def test_empty_bundle_clears_a_host_that_declares_nothing(self):
        # fourth's timer sends this to a host whose last file was removed.
        self.write_spec({})
        (self.dir / "retired.env").write_text("OLD=sentinel\n")
        rc, out, err = self.run_receiver(b'{"files": {}}')
        self.assertEqual(rc, 0, err)
        self.assertEqual(out, "removed: retired.env\n")
        self.assertEqual(self.listing(), [])
        self.assertEqual(self.restarts(), [])

    def with_key_file(self):
        self.write_spec(
            {
                "hook.env": {"env": {"WEBHOOK": "hook_url"}},
                "id-key": {
                    "env": {},
                    "content": "ssh_key",
                    "mode": "0440",
                    "restartUnits": ["app.service"],
                },
            }
        )
        return {"hook.env": {"WEBHOOK": VALUES["WEBHOOK"]}}

    def key_bundle(self, key):
        files = self.with_key_file()
        files["id-key"] = key
        return json.dumps({"files": files}).encode()

    def test_content_file_written_whole_with_a_final_newline(self):
        key = "-----BEGIN sentinel KEY-----\nsentinel body\n-----END sentinel KEY-----"
        rc, out, err = self.run_receiver(self.key_bundle(key))
        self.assertEqual(rc, 0, err)
        self.assertEqual((self.dir / "id-key").read_text(), key + "\n")
        mode = stat.S_IMODE((self.dir / "id-key").stat().st_mode)
        self.assertEqual(mode, 0o440)
        self.assertIn("id-key: changed\n", out)
        self.assertEqual(self.restarts(), ["try-restart -- app.service"])

    def test_content_file_final_newline_not_doubled(self):
        self.run_receiver(self.key_bundle("sentinel\n"))
        self.assertEqual((self.dir / "id-key").read_text(), "sentinel\n")
        self.log.unlink()
        rc, out, _ = self.run_receiver(self.key_bundle("sentinel"))
        self.assertEqual(rc, 0)
        self.assertIn("id-key: unchanged\n", out)
        self.assertEqual(self.restarts(), [])

    def test_bad_content_rejected(self):
        cases = {
            "sentinel\r\nmore": "id-key: has a carriage return or NUL",
            "sentinel\0": "id-key: has a carriage return or NUL",
            "": "id-key: is empty",
            " \n\t": "id-key: is empty",
            5: "id-key: must be a string",
            None: "id-key: must be a string",
        }
        for bad, reason in cases.items():
            with self.subTest(bad=bad):
                self.assert_rejected(self.key_bundle(bad), reason)
        self.assert_rejected(
            self.key_bundle({"KEY": "sentinel"}), "id-key: must be a string"
        )

    def test_env_file_given_a_string_rejected(self):
        files = self.with_key_file()
        files["hook.env"] = "sentinel"
        files["id-key"] = "x"
        self.assert_rejected(
            json.dumps({"files": files}).encode(), "hook.env: must be an object"
        )

    def test_spec_with_content_and_variables_rejected(self):
        self.write_spec({"id-key": {"env": {"X": "x"}, "content": "ssh_key"}})
        self.assert_rejected(
            json.dumps({"files": {"id-key": "x"}}).encode(),
            "spec gives id-key both content and variables",
        )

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
