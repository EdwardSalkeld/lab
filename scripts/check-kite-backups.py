#!/usr/bin/env python3
"""Check enabled backup configuration, archive continuity and disk guards."""

import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
data = json.loads(
    subprocess.check_output(
        [
            "nix",
            "eval",
            "--json",
            f"{root}#nixosConfigurations.kite.config",
            "--apply",
            """
    cfg: {
      enabled = cfg.alcachofa.kite.backups.enable;
      backup = cfg.services.restic.backups.kite-full;
      prune = cfg.services.restic.backups.kite-full-prune;
      check = cfg.services.restic.backups.kite-full-check;
      unit = cfg.systemd.services.restic-backups-kite-full.unitConfig;
      bind = cfg.systemd.services.restic-backups-kite-full.serviceConfig.BindReadOnlyPaths;
      pruneGuard = cfg.systemd.services.restic-backups-kite-full-prune.unitConfig.ConditionPathExists;
      secrets = cfg.alcachofa.labSecrets.files."kite-backup.env".content;
    }
    """,
        ],
        text=True,
    )
)
assert data["enabled"]
backup = data["backup"]
assert backup["paths"] == ["/mnt/volumes"]
assert set(backup["extraBackupArgs"]) == {
    "--host=docker",
    "--tag=dataplan",
    "--verbose",
}
assert backup["exclude"] == ["*.tmp"]
assert not backup["initialize"] and backup["pruneOpts"] == []
assert data["bind"] == ["/data/full:/mnt/volumes"]
assert "/data" in data["unit"]["RequiresMountsFor"]
assert data["unit"]["AssertPathIsMountPoint"] == "/data"
prune = data["prune"]
assert set(prune["pruneOpts"]) == {
    "--host docker",
    "--path /mnt/volumes",
    "--tag dataplan",
    "--keep-last 3",
    "--keep-daily 7",
    "--keep-weekly 5",
    "--keep-monthly 12",
}
assert not prune["timerConfig"]["Persistent"]
assert data["pruneGuard"] == "/var/lib/kite-backup/verified"
assert data["check"]["checkOpts"] == ["--read-data-subset=10%"]
assert data["check"]["runCheck"]
for job, calendar in (
    (backup, "Mon *-*-* 06:30:00 Europe/London"),
    (prune, "Tue *-*-* 04:00:00 Europe/London"),
    (data["check"], "Wed *-*-* 05:15:00 Europe/London"),
):
    assert job["timerConfig"]["OnCalendar"] == calendar
    assert job["environmentFile"] == "/var/lib/lab-secrets/kite-backup.env"
assert data["secrets"] == "kite_backup_env"
print("Kite backup continuity, credentials, mount and retention guards passed")
