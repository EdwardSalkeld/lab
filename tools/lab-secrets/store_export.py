#!/usr/bin/env python3
"""Keep the nightly encrypted export of the secrets store that fourth sends.

Run as the forced command of fourth's secrets key for Kite's
lab-secrets-export user. fourth encrypts the export with age before it leaves
fourth, so this only ever handles ciphertext. It checks that stdin looks like
an age file, writes it as lab-secrets-<UTC date>.age and keeps the newest
--keep exports. docs/lab-secrets.md describes the export.
"""

import argparse
import fcntl
import os
import re
import secrets
import sys
import time

COMMAND = "lab-secrets-store-export"
MAX_EXPORT = 8 * 1024 * 1024
# The binary age format's header line. An armored file would start with
# "-----BEGIN AGE ENCRYPTED FILE-----" instead; fourth sends binary.
AGE_HEADER = b"age-encryption.org/v1\n"
EXPORT_NAME = re.compile(r"lab-secrets-\d{4}-\d{2}-\d{2}\.age")
TEMP_PREFIX = ".lab-secrets-export-tmp-"


class Rejected(Exception):
    pass


def read_export(stdin):
    data = stdin.read(MAX_EXPORT + 1)
    if len(data) > MAX_EXPORT:
        raise Rejected(f"export is over {MAX_EXPORT} bytes")
    if not data.startswith(AGE_HEADER):
        raise Rejected("export is not an age-encrypted file")
    if len(data) == len(AGE_HEADER):
        raise Rejected("export has no body")
    return data


def write_export(dir_fd, name, data):
    temp = TEMP_PREFIX + secrets.token_hex(8)
    fd = os.open(
        temp,
        os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
        0o640,
        dir_fd=dir_fd,
    )
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.rename(temp, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except BaseException:
        try:
            os.unlink(temp, dir_fd=dir_fd)
        except OSError:
            pass
        raise
    os.fsync(dir_fd)


def prune(dir_fd, keep):
    """Remove all but the newest `keep` exports, and any leftover temp files."""
    names = os.listdir(dir_fd)
    exports = sorted(n for n in names if EXPORT_NAME.fullmatch(n))
    removed = exports[:-keep] if len(exports) > keep else []
    for name in removed + [n for n in names if n.startswith(TEMP_PREFIX)]:
        os.unlink(name, dir_fd=dir_fd)
    return len(exports) - len(removed), len(removed)


def store_export(directory, keep, now, stdin, out, err):
    if os.environ.get("SSH_ORIGINAL_COMMAND", "") != COMMAND:
        print(f"only {COMMAND} is allowed", file=err)
        return 2
    try:
        data = read_export(stdin)
        try:
            dir_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except OSError as error:
            raise Rejected(f"cannot open {directory} ({error.strerror})") from None
    except Rejected as rejected:
        print(f"rejected: {rejected}", file=err)
        print("nothing was written", file=err)
        return 1
    try:
        fcntl.flock(dir_fd, fcntl.LOCK_EX)
        name = time.strftime("lab-secrets-%Y-%m-%d.age", time.gmtime(now))
        write_export(dir_fd, name, data)
        kept, removed = prune(dir_fd, keep)
    finally:
        os.close(dir_fd)
    print(f"saved {name} ({len(data)} bytes); {kept} kept, {removed} removed", file=out)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dir", required=True)
    parser.add_argument("--keep", type=int, default=60)
    args = parser.parse_args()
    if args.keep < 1:
        parser.error("--keep must be at least 1")
    try:
        return store_export(
            args.dir, args.keep, time.time(), sys.stdin.buffer, sys.stdout, sys.stderr
        )
    except BaseException as error:  # noqa: BLE001
        # Only the type: a traceback could quote what fourth sent.
        print(f"internal error ({type(error).__name__})", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
