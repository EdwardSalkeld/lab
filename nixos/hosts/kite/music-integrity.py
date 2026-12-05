#!/usr/bin/env python3
"""Read Beets and Navidrome snapshots; emit an hourly log and Prometheus gauges."""

import argparse
import collections
import contextlib
import datetime
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import time


def read_db(path, query):
    uri = Path(path).resolve().as_uri() + "?mode=ro"
    with contextlib.closing(sqlite3.connect(uri, uri=True, timeout=10)) as db:
        return db.execute(query).fetchall()


def check(beets, navidrome, music_root, legacy_root):
    tracks = read_db(
        beets,
        """select i.album_id, cast(i.path as text), a.albumartist,
        a.album from items i join albums a on a.id=i.album_id""",
    )
    indexed = read_db(
        navidrome,
        """select path, album_id, missing, album_artist,
        album, title from media_file""",
    )
    if not tracks or not indexed:
        raise RuntimeError(
            "A library database returned no tracks; cannot check integrity"
        )
    nav = collections.defaultdict(list)
    missing = []
    for path, album_id, gone, artist, album, title in indexed:
        if gone:
            missing.append(
                {"artist": artist, "album": album, "title": title, "path": path}
            )
        else:
            nav[path].append(album_id)
    albums = collections.defaultdict(list)
    unmatched = []
    for album_id, path, artist, album in tracks:
        if path.startswith(legacy_root.rstrip("/") + "/"):
            path = path[len(legacy_root.rstrip("/")) + 1 :]
        elif path.startswith(music_root.rstrip("/") + "/"):
            path = path[len(music_root.rstrip("/")) + 1 :]
        elif path.startswith("/"):
            unmatched.append(path)
            continue
        matches = nav.get(path, [])
        if not matches:
            unmatched.append(path)
        albums[album_id].append((artist, album, matches))
    splits = []
    for album_id, entries in albums.items():
        ids = sorted({item for _, _, matches in entries for item in matches})
        if len(ids) > 1:
            splits.append(
                {
                    "beets_id": album_id,
                    "artist": entries[0][0],
                    "album": entries[0][1],
                    "navidrome_album_ids": ids,
                }
            )
    return {
        "missing": missing,
        "split": splits,
        "unmatched": unmatched,
        "beets_tracks": len(tracks),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--beets", required=True)
    parser.add_argument("--navidrome", required=True)
    parser.add_argument("--music-root", required=True)
    parser.add_argument("--legacy-root", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    out = Path(args.output)
    out.mkdir(parents=True, exist_ok=True)
    now = time.time()
    record = {
        "timestamp": datetime.datetime.fromtimestamp(
            now, datetime.timezone.utc
        ).isoformat()
    }
    try:
        result = check(args.beets, args.navidrome, args.music_root, args.legacy_root)
        record.update(result)
        record["status"] = "ok"
        success = 1
    except Exception as exc:
        record.update(status="error", error=str(exc))
        result = {"missing": [], "split": [], "unmatched": []}
        success = 0
    os.umask(0o077)
    with (out / "check.log").open("a", encoding="utf-8") as log:
        log.write(json.dumps(record, ensure_ascii=False) + "\n")
    print(json.dumps(record, ensure_ascii=False), flush=True)
    metrics = (
        f"music_library_integrity_success {success}\n"
        f"music_library_integrity_last_run_timestamp_seconds {now:.3f}\n"
        f"music_library_integrity_missing_files {len(result['missing'])}\n"
        f"music_library_integrity_split_albums {len(result['split'])}\n"
        f"music_library_integrity_unindexed_tracks {len(result['unmatched'])}\n"
    )
    fd, tmp = tempfile.mkstemp(prefix=".integrity-", dir=out)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(metrics)
        os.chmod(tmp, 0o644)
        os.replace(tmp, out / "integrity.prom")
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return 0 if success else 1


if __name__ == "__main__":
    sys.exit(main())
