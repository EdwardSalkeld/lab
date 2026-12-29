#!/usr/bin/env python3
"""Check fourth's fixed host allowlists and the nix-gc choices match the flake.

Also runs deploy/nix-switch.sh's secrets steps against stubbed ssh, git and sudo.
"""

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
flake_hosts = sorted(
    json.loads(
        subprocess.check_output(
            [
                "nix",
                "eval",
                "--json",
                f"{root}#nixosConfigurations",
                "--apply",
                "builtins.attrNames",
            ],
            text=True,
        )
    )
)
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def allowlist(script):
    match = re.search(r"^HOSTS=\(\n(.*?)^\)", script.read_text(), re.M | re.S)
    assert match, f"{script}: no HOSTS=( ... ) list"
    return match.group(1).split()


fqdns = allowlist(root / "deploy/nix-switch.sh")
check(
    sorted(f.split(".", 1)[0] for f in fqdns) == flake_hosts,
    f"deploy/nix-switch.sh HOSTS {fqdns} do not match the flake's {flake_hosts}",
)
check(
    allowlist(root / "deploy/nix-gc.sh") == fqdns,
    "deploy/nix-gc.sh HOSTS differ from deploy/nix-switch.sh",
)

for host in flake_hosts:
    wrapper = root / f"deploy/nix-gc-{host}.sh"
    check(
        wrapper.is_file()
        and os.access(wrapper, os.X_OK)
        and f'exec "$(dirname "$0")/nix-gc.sh" {host}\n' in wrapper.read_text(),
        f"{wrapper.relative_to(root)} is missing or does not run nix-gc.sh {host}",
    )

workflow = (root / ".github/workflows/nix-gc.yml").read_text()
options = re.search(r"^ +options:\n((?: +- .*\n)+)", workflow, re.M)
check(
    options is not None
    and sorted(re.findall(r"- (\S+)", options.group(1))) == flake_hosts,
    f"nix-gc.yml host options do not match the flake's {flake_hosts}",
)

store = "/nix/store/" + "a" * 32 + "-nixos-system-"
sha = "c" * 40
prefix = f"nix-switch {sha} lab-cache lab-cache.cachix.org-1:abc="
pairs = [f"{h}={store}{h}" for h in flake_hosts]

with tempfile.TemporaryDirectory(prefix="check-host-lists-") as directory:
    temp = Path(directory)
    log = temp / "calls"
    manifest = temp / "manifest.json"
    stubs = {
        "ssh": """if [[ "$*" == *" lab-switch "* || "$*" == *" lab-fetch "* ]]; then
  [[ " $* " == *" -o ConnectTimeout=15 "* &&
     " $* " == *" -o ServerAliveInterval=15 "* &&
     " $* " == *" -o ServerAliveCountMax=3 "* ]] || exit 99
fi
if [[ "$*" == *"root@falcon."*" lab-switch "* && -n "${TEST_SWITCH_FAIL:-}" ]]; then
  exit 255
fi
[[ "$*" != *lab-fetch*kite* || -z "${TEST_FETCH_FAIL:-}" ]]""",
        "git": """case "$1" in
  cat-file) [[ -n "${TEST_MANIFEST:-}" ]] ;;
  show) cat "$TEST_MANIFEST" ;;
esac""",
        "sudo": """if [[ "$*" == *" -l "* ]]; then
  [[ -z "${TEST_SUDO_REFUSE:-}" ]]
else
  [[ -z "${TEST_PUSH_FAIL:-}" ]]
fi""",
    }
    for name, body in stubs.items():
        stub = temp / name
        stub.write_text(
            f'#!/usr/bin/env bash\nprintf \'{name} %s\\n\' "$*" >> "$TEST_LOG"\n{body}\n'
        )
        stub.chmod(0o755)

    def run(script, command="", *args, **overrides):
        log.write_text("")
        result = subprocess.run(
            [root / "deploy" / script, *args],
            env={
                **os.environ,
                "PATH": f"{temp}:{os.environ['PATH']}",
                "TEST_LOG": str(log),
                "ONWARD_SSH_KEY": "key",
                "SSH_ORIGINAL_COMMAND": command,
                **overrides,
            },
            capture_output=True,
            text=True,
        )
        calls = log.read_text().splitlines()
        if overrides:
            return result.returncode, calls
        return result.returncode, [line for line in calls if line.startswith("ssh ")]

    rc, ssh = run("nix-switch.sh", " ".join([prefix, *reversed(pairs)]))
    check(rc == 0, f"nix-switch.sh rejected a request for every host: {rc}")
    check(
        len(ssh) == len(fqdns)
        and all(
            f"root@{fqdn} lab-switch {sha}" in got
            and got.endswith(f"{store}{fqdn.split('.', 1)[0]}")
            for fqdn, got in zip(fqdns, ssh)
        ),
        f"nix-switch.sh did not switch each host to its own path: {ssh}",
    )

    refused = {
        "missing host": pairs[1:],
        "repeated host": [*pairs, pairs[0]],
        "unknown host": [*pairs, f"wren={store}wren"],
        "bad path": [*pairs[1:], f"{flake_hosts[0]}=/tmp/x"],
        "positional paths": [f"{store}{h}" for h in flake_hosts],
    }
    for case, request in refused.items():
        rc, ssh = run("nix-switch.sh", " ".join([prefix, *request]))
        check(rc == 2 and not ssh, f"nix-switch.sh accepted {case}: rc={rc} {ssh}")

    # Hosts that declare secrets fetch their new system and get its secrets
    # before any host switches. Nothing stops the switches.
    request = " ".join([prefix, *pairs])
    secret_hosts = flake_hosts[1::2]
    manifest.write_text(
        json.dumps(
            {
                host: {"files": {"a.env": {"env": {"A": "a"}}}}
                if host in secret_hosts
                else {"files": {}}
                for host in flake_hosts
            }
        )
    )
    push = "sudo -n -u secrets /opt/lab-secrets/push --sha " + sha
    sudo_check = "sudo -n -l -u secrets /opt/lab-secrets/push"

    def fetches(calls):
        return [re.findall(r"root@([^.]+)", c)[0] for c in calls if " lab-fetch " in c]

    def switches(calls):
        return [c for c in calls if " lab-switch " in c]

    def targets(hosts):
        return "".join(f" --target {h}={store}{h}" for h in hosts)

    rc, calls = run("nix-switch.sh", request, TEST_SWITCH_FAIL="1")
    check(
        rc == 1 and len(switches(calls)) == len(fqdns),
        f"nix-switch.sh did not continue after losing SSH to Falcon: rc={rc} {calls}",
    )

    rc, calls = run("nix-switch.sh", request, TEST_MANIFEST=str(manifest))
    check(
        rc == 0
        and [c for c in calls if not c.startswith("git ")]
        == [
            sudo_check,
            *(c for c in calls if " lab-fetch " in c),
            push + targets(secret_hosts),
            *switches(calls),
        ]
        and fetches(calls) == secret_hosts
        and len(switches(calls)) == len(fqdns)
        and all(f" lab-fetch {sha} lab-cache " in c for c in calls if "fetch" in c),
        f"nix-switch.sh did not fetch, push and then switch: rc={rc} {calls}",
    )

    rc, calls = run(
        "nix-switch.sh", request, TEST_MANIFEST=str(manifest), TEST_FETCH_FAIL="1"
    )
    pushed = [h for h in secret_hosts if h != "kite"]
    check(
        rc == 1
        and push + targets(pushed) in calls
        and len(switches(calls)) == len(fqdns),
        f"nix-switch.sh mishandled a failed fetch: rc={rc} {calls}",
    )

    rc, calls = run(
        "nix-switch.sh", request, TEST_MANIFEST=str(manifest), TEST_PUSH_FAIL="1"
    )
    check(
        rc == 1 and len(switches(calls)) == len(fqdns),
        f"nix-switch.sh mishandled a failed push: rc={rc} {calls}",
    )

    rc, calls = run(
        "nix-switch.sh", request, TEST_MANIFEST=str(manifest), TEST_SUDO_REFUSE="1"
    )
    check(
        rc == 0
        and not fetches(calls)
        and not any(c.startswith(push) for c in calls)
        and len(switches(calls)) == len(fqdns),
        f"nix-switch.sh mishandled a missing push command: rc={rc} {calls}",
    )

    none_declared = temp / "none.json"
    none_declared.write_text(json.dumps({h: {"files": {}} for h in flake_hosts}))
    malformed = temp / "malformed.json"
    malformed.write_text("[]")
    for case, overrides, want_rc in (
        ("no manifest", {"TEST_MANIFEST": ""}, 0),
        ("no declared files", {"TEST_MANIFEST": str(none_declared)}, 0),
        ("malformed manifest", {"TEST_MANIFEST": str(malformed)}, 1),
    ):
        rc, calls = run("nix-switch.sh", request, **overrides)
        check(
            rc == want_rc
            and not any(c.startswith("sudo ") for c in calls)
            and not fetches(calls)
            and len(switches(calls)) == len(fqdns),
            f"nix-switch.sh with {case}: rc={rc} {calls}",
        )

    for fqdn in fqdns:
        host = fqdn.split(".", 1)[0]
        if not os.access(root / f"deploy/nix-gc-{host}.sh", os.X_OK):
            continue
        rc, ssh = run(f"nix-gc-{host}.sh")
        check(
            rc == 0 and ssh and ssh[0].endswith(f"root@{fqdn} nix-gc"),
            f"nix-gc-{host}.sh did not collect on {fqdn}: rc={rc} {ssh}",
        )
    rc, ssh = run("nix-gc.sh", "", "wren")
    check(rc == 2 and not ssh, f"nix-gc.sh accepted an unknown host: {ssh}")

if failures:
    raise SystemExit("\n".join(failures))
print(f"host lists match the flake: {' '.join(flake_hosts)}")
