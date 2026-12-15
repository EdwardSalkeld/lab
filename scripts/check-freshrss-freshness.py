#!/usr/bin/env python3
"""Check archive freshness uses creation time, not local arrival time."""

import datetime as dt
import pathlib
import subprocess
import tempfile

script = pathlib.Path(__file__).with_name("freshrss-freshness.sh")
now = dt.datetime.now(dt.timezone.utc)


def name(when):
    return when.strftime("state-%Y%m%dT%H%M%SZ.tar.gz")


with tempfile.TemporaryDirectory() as tmp:
    directory = pathlib.Path(tmp)

    def check(expected):
        result = subprocess.run(
            ["bash", str(script), tmp], capture_output=True, text=True, check=False
        )
        assert (result.returncode == 0) == expected, result.stderr

    check(False)
    stale = directory / name(now - dt.timedelta(days=9))
    stale.touch()  # A fresh local mtime must not make old data pass.
    check(False)
    future = directory / name(now + dt.timedelta(days=1))
    future.touch()
    (directory / "state-20261301T000000Z.tar.gz").touch()
    check(False)
    boundary = directory / name(now - dt.timedelta(days=8, seconds=5))
    boundary.touch()
    check(False)
    recent = directory / name(now - dt.timedelta(days=7))
    recent.touch()
    check(True)

print("FreshRSS freshness: empty, stale, future, invalid and recent archives checked")
