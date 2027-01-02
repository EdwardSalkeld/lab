#!/usr/bin/env python3
"""Write this host's lab secrets from a bundle that fourth sends on stdin.

Run as the forced command of the lab-secrets SSH key. docs/lab-secrets.md
describes the request, the bundle and what the receiver guarantees. Output
reaches fourth's logs, so it only ever names files, variables, users and units,
never values or anything else taken from the bundle.
"""

import argparse
import fcntl
import grp
import json
import os
import pwd
import re
import secrets
import socket
import stat
import subprocess
import sys

COMMAND = "lab-secrets-receive"
MAX_BUNDLE = 1024 * 1024
DEFAULT_STORE = "/nix/store"
DEFAULT_CURRENT_SYSTEM = "/run/current-system"
DEFAULT_PROFILE = "/nix/var/nix/profiles/system"
DEFAULT_FETCH_ROOT = "/nix/var/nix/gcroots/lab-fetch-system"
SPEC = "etc/lab-secrets/spec.json"
DEFAULT_DIR = "/var/lib/lab-secrets"
DEFAULT_SYSTEMCTL = "/run/current-system/sw/bin/systemctl"
TEMP_PREFIX = ".lab-secrets-tmp-"

FILE_NAME = re.compile(r"[a-z0-9][a-z0-9.-]*")
VAR_NAME = re.compile(r"[A-Z_][A-Z0-9_]*")
BAD_CHARS = ("\n", "\r", "\0")
# A content file may span lines, but a carriage return would break a key that
# OpenSSH reads, and a NUL is never part of a text secret.
BAD_CONTENT_CHARS = ("\r", "\0")
# systemd's EnvironmentFile= unquotes, unescapes and trims unquoted values, and
# a trailing backslash joins the next line (and its secret) onto this one.
UNSAFE_CHARS = ("\\", '"', "'")


class Rejected(Exception):
    """A reason to refuse the bundle; its message holds names only."""


def no_duplicates(pairs):
    keys = [key for key, _ in pairs]
    if len(set(keys)) != len(keys):
        raise Rejected("bundle repeats a key")
    return dict(pairs)


class BadRequest(Exception):
    """The SSH command is not one the receiver accepts."""


def spec_path(command, hostname, store, current_system, nominated):
    """The spec comes from a Nix-built system on this host, never the caller.

    Its variables, owners and units decide what runs as which user, so a caller
    who could supply them could take over a service. Returns the spec's path,
    whether to prune undeclared files, and whether the system is staged.
    """
    words = command.split(" ")
    if words[0] != COMMAND or len(words) > 2:
        raise BadRequest("unsupported remote command")
    if len(words) == 1:
        system = current_system
    else:
        system = words[1]
        pattern = (
            re.escape(store)
            + r"/[a-z0-9]{32}-nixos-system-"
            + re.escape(hostname)
            + r"-[A-Za-z0-9.+_-]+"
        )
        if not re.fullmatch(pattern, system):
            raise BadRequest(
                f"unsupported remote command (not a system path for {hostname})"
            )
        if not os.path.isdir(system):
            raise Rejected(f"system {system} is not on this host")
        # Any local user can add a store path with a matching name, so only a
        # system that lab-fetch or a switch has vouched for is accepted.
        if os.path.realpath(system) not in {os.path.realpath(p) for p in nominated}:
            raise Rejected(
                f"system {system} is not the running, profile or last fetched system"
            )
    path = os.path.join(system, SPEC)
    if not os.path.isfile(path):
        raise Rejected(f"{path} does not exist")
    # A symlink could otherwise point the spec at a file someone else wrote.
    if os.path.commonpath([os.path.realpath(path), os.path.realpath(store)]) != (
        os.path.realpath(store)
    ):
        raise Rejected(f"{path} does not resolve inside {store}")
    staged = os.path.realpath(system) != os.path.realpath(current_system)
    return path, len(words) == 1, staged


def load_spec(path):
    try:
        with open(path, encoding="utf-8") as handle:
            spec = json.load(handle)["files"]
    except (OSError, ValueError, KeyError, TypeError):
        raise Rejected(f"cannot read {path}") from None
    for name, entry in spec.items():
        if not FILE_NAME.fullmatch(name):
            raise Rejected(f"spec has an invalid file name: {name}")
        if is_content(entry):
            if entry["env"]:
                raise Rejected(f"spec gives {name} both content and variables")
        elif not entry["env"] or not all(VAR_NAME.fullmatch(v) for v in entry["env"]):
            raise Rejected(f"spec has invalid variables for {name}")
    return spec


def is_content(entry):
    # Specs built before content files existed have no "content" key.
    return entry.get("content") is not None


def read_bundle(stream):
    data = stream.read(MAX_BUNDLE + 1)
    if len(data) > MAX_BUNDLE:
        raise Rejected(f"bundle is larger than {MAX_BUNDLE} bytes")
    try:
        bundle = json.loads(data.decode("utf-8"), object_pairs_hook=no_duplicates)
    except Rejected:
        raise
    except (UnicodeDecodeError, ValueError):
        # Decoder messages can quote the input, so only say what failed.
        raise Rejected("bundle is not valid UTF-8 JSON") from None
    if not isinstance(bundle, dict) or set(bundle) != {"files"}:
        raise Rejected('bundle must be an object with only a "files" key')
    if not isinstance(bundle["files"], dict):
        raise Rejected('bundle "files" must be an object')
    return bundle["files"]


def compare_names(kind, where, declared, given):
    """Names the declared side only: an unexpected key could be a value."""
    problems = [f"{where}missing {kind} {name}" for name in sorted(declared - given)]
    extra = len(given - declared)
    if extra:
        problems.append(f"{where}{extra} undeclared {kind}(s)")
    return problems


def validate(spec, files):
    problems = compare_names("file", "", set(spec), set(files))
    for name in sorted(set(spec) & set(files)):
        values = files[name]
        if is_content(spec[name]):
            if not isinstance(values, str):
                problems.append(f"{name}: must be a string")
            elif any(char in values for char in BAD_CONTENT_CHARS):
                problems.append(f"{name}: has a carriage return or NUL")
            elif not values.strip():
                problems.append(f"{name}: is empty")
            continue
        if not isinstance(values, dict):
            problems.append(f"{name}: must be an object of variables")
            continue
        declared = set(spec[name]["env"])
        problems += compare_names("variable", f"{name}: ", declared, set(values))
        for var in sorted(declared & set(values)):
            value = values[var]
            if not isinstance(value, str):
                problems.append(f"{name}: {var} must be a string")
            elif any(char in value for char in BAD_CHARS):
                problems.append(f"{name}: {var} has a newline, carriage return or NUL")
            elif any(char in value for char in UNSAFE_CHARS):
                problems.append(f"{name}: {var} has a backslash or quote")
            elif value != value.strip():
                problems.append(f"{name}: {var} has leading or trailing whitespace")
    for name in sorted(spec):
        entry = spec[name]
        try:
            pwd.getpwnam(entry["owner"])
        except KeyError:
            problems.append(f"{name}: user {entry['owner']} does not exist")
        try:
            grp.getgrnam(entry["group"])
        except KeyError:
            problems.append(f"{name}: group {entry['group']} does not exist")
    if problems:
        raise Rejected("; ".join(problems))


def render(entry, values):
    if is_content(entry):
        # Store values usually lose their final newline, and OpenSSH will not
        # read a private key without one.
        return (values if values.endswith("\n") else values + "\n").encode()
    return "".join(f"{var}={values[var]}\n" for var in sorted(values)).encode()


def current_matches(dir_fd, name, content, uid, gid, mode):
    try:
        # O_NONBLOCK so a FIFO left at the name cannot hang the receiver.
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return False
    with os.fdopen(fd, "rb") as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode):
            return False
        if (info.st_uid, info.st_gid, stat.S_IMODE(info.st_mode)) != (uid, gid, mode):
            return False
        return handle.read(len(content) + 1) == content


def write_atomically(dir_fd, name, content, uid, gid, mode):
    temp = TEMP_PREFIX + secrets.token_hex(8)
    fd = os.open(
        temp,
        os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
        0o600,
        dir_fd=dir_fd,
    )
    try:
        try:
            os.fchown(fd, uid, gid)
            os.fchmod(fd, mode)
            view = memoryview(content)
            while view:
                view = view[os.write(fd, view) :]
            os.fsync(fd)
        finally:
            os.close(fd)
        # rename replaces a symlink at the name rather than following it.
        os.rename(temp, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except BaseException:
        try:
            os.unlink(temp, dir_fd=dir_fd)
        except OSError:
            pass
        raise


def remove_undeclared(dir_fd, declared):
    removed = []
    with os.scandir(dir_fd) as entries:
        names = sorted(
            entry.name
            for entry in entries
            if entry.name not in declared and entry.is_file(follow_symlinks=False)
        )
    for name in names:
        os.unlink(name, dir_fd=dir_fd)
        removed.append(name)
    return removed


def receive(
    hostname, store, current_system, nominated, directory, systemctl, stdin, out, err
):
    try:
        path, prune, staged = spec_path(
            os.environ.get("SSH_ORIGINAL_COMMAND", ""),
            hostname,
            store,
            current_system,
            [current_system, *nominated],
        )
    except BadRequest as bad:
        print(bad, file=err)
        return 2
    except Rejected as rejected:
        print(f"rejected: {rejected}", file=err)
        print("nothing was written", file=err)
        return 1
    try:
        spec = load_spec(path)
        files = read_bundle(stdin)
        validate(spec, files)
        try:
            dir_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except OSError as error:
            raise Rejected(f"cannot open {directory} ({error.strerror})") from None
    except Rejected as rejected:
        print(f"rejected: {rejected}", file=err)
        # The bundle comes from fourth's manifest, so a host whose system lags
        # or leads that manifest shows up here as missing or undeclared names.
        print(f"checked against {path}", file=err)
        print("nothing was written", file=err)
        return 1

    rc = 0
    restart = set()
    try:
        # Overlapping runs would delete each other's temp files as undeclared.
        fcntl.flock(dir_fd, fcntl.LOCK_EX)
        for name in sorted(spec):
            entry = spec[name]
            content = render(entry, files[name])
            uid = pwd.getpwnam(entry["owner"]).pw_uid
            gid = grp.getgrnam(entry["group"]).gr_gid
            mode = int(entry["mode"], 8)
            if current_matches(dir_fd, name, content, uid, gid, mode):
                print(f"{name}: unchanged", file=out)
                continue
            try:
                write_atomically(dir_fd, name, content, uid, gid, mode)
            except OSError as error:
                print(f"{name}: write failed ({error.strerror})", file=err)
                rc = 1
                continue
            print(f"{name}: changed", file=out)
            restart.update(entry["restartUnits"])
        # Changed files must still get their restarts: the next run would see
        # them as unchanged and never restart their units.
        try:
            os.fsync(dir_fd)
            # A push for a system not yet switched to leaves the running
            # system's files, so a rolled-back switch still finds them.
            if prune:
                for name in remove_undeclared(dir_fd, set(spec)):
                    print(f"removed: {name}", file=out)
        except OSError as error:
            print(f"removing undeclared files failed ({error.strerror})", file=err)
            rc = 1
    finally:
        os.close(dir_fd)

    for unit in sorted(restart):
        result = subprocess.run(
            [systemctl, "try-restart", "--", unit],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if result.returncode == 0:
            print(f"restarted: {unit}", file=out)
            continue
        if staged:
            # A new unit will first be loaded by the switch after this push.
            state = subprocess.run(
                [systemctl, "show", "--property=LoadState", "--value", "--", unit],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if state.returncode == 0 and state.stdout.strip() == b"not-found":
                print(f"restart deferred until switch: {unit}", file=out)
                continue
        print(f"restart failed: {unit} (exit {result.returncode})", file=err)
        rc = 1
    return rc


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hostname", default=socket.gethostname())
    parser.add_argument("--store", default=DEFAULT_STORE)
    parser.add_argument("--current-system", default=DEFAULT_CURRENT_SYSTEM)
    parser.add_argument("--profile", default=DEFAULT_PROFILE)
    parser.add_argument("--fetch-root", default=DEFAULT_FETCH_ROOT)
    parser.add_argument("--dir", default=DEFAULT_DIR)
    parser.add_argument("--systemctl", default=DEFAULT_SYSTEMCTL)
    args = parser.parse_args()
    try:
        return receive(
            args.hostname,
            args.store,
            args.current_system,
            [args.profile, args.fetch_root],
            args.dir,
            args.systemctl,
            sys.stdin.buffer,
            sys.stdout,
            sys.stderr,
        )
    except BaseException as error:
        # A traceback or exception message could quote the bundle.
        print(f"internal error ({type(error).__name__})", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
