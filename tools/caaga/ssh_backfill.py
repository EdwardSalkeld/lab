"""Forced SSH command for the one-off weather archive import."""

import fcntl
import os
import re
from datetime import datetime
from pathlib import Path

import backfill
import psycopg2
from collect import fetch

CACHE = Path("/var/lib/caaga-backfill")


def run(command):
    match = re.fullmatch(r"(preview|apply) (2024|2025|2026)", command)
    if not match and command != "status":
        raise SystemExit("Expected status, preview YEAR or apply YEAR (2024-2026)")
    with (CACHE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if match:
            action, year = match.groups()
            path = CACHE / f"{year}.html"
            if not path.exists():
                if action != "preview":
                    raise SystemExit("Preview this year first")
                page = fetch(f"/year-{year}.html")
                path.write_text(page)
            rows = backfill.daily_rows(
                path.read_text(), int(year), datetime.now(backfill.LONDON).date()
            )
            print(f"{len(rows)} days from {rows[0][0]} to {rows[-1][0]}")
            if action == "preview":
                return
        with (
            psycopg2.connect("dbname=caaga host=/run/postgresql") as db,
            db.cursor() as cur,
        ):
            if match:
                print(f"Inserted {backfill.save(cur, rows)} days")
            cur.execute("SELECT to_regclass('public.daily_archive')")
            if cur.fetchone()[0] is None:
                print("No archive yet")
                return
            cur.execute(
                "SELECT count(*), min(local_date), max(local_date) FROM daily_archive"
            )
            count, first, last = cur.fetchone()
            print(f"Archive: {count} days from {first} to {last}")


if __name__ == "__main__":
    run(os.environ.get("SSH_ORIGINAL_COMMAND", ""))
