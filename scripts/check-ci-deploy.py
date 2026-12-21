#!/usr/bin/env python3
"""Exercise deployment refusal and recovery paths without changing a host."""

import json
import os
import re
from pathlib import Path
import subprocess
import tempfile


def output(*args):
    return subprocess.check_output(args, text=True).strip()


root = Path(__file__).resolve().parents[1]
context = json.loads(
    output(
        "nix",
        "eval",
        "--json",
        f"{root}#nixosConfigurations.partridge.config.users.users.root.openssh.authorizedKeys.keys",
        "--apply",
        # Root also has the lab-secrets receiver's key, so pick by comment.
        'keys: builtins.getContext (builtins.head (builtins.filter (k: builtins.match ".* fourth-deploy" k != null) keys))',
    )
)
remote_drv = next(iter(context))


def derivation(path):
    data = json.loads(output("nix", "derivation", "show", path))
    return next(iter(data.get("derivations", data).values()))


remote = derivation(remote_drv)
inputs = remote.get("inputDrvs", remote.get("inputs", {}).get("drvs", {}))
switch_drv = next(p for p in inputs if p.endswith("-lab-switch.drv"))
if not switch_drv.startswith("/"):
    switch_drv = "/nix/store/" + switch_drv
# Nixpkgs 26.11 builds writeShellScript with structured attributes.
switch_derivation = derivation(switch_drv)
switch = switch_derivation.get("structuredAttrs", switch_derivation["env"])["text"]
bootstrap = (root / "scripts/bootstrap-ci-deploy.sh").read_text()
expected = "/nix/store/" + "a" * 32 + "-nixos-system-partridge"
previous = "/nix/store/" + "b" * 32 + "-nixos-system-partridge"
sha = "c" * 40
config = json.loads(
    output(
        "nix",
        "eval",
        "--json",
        f"{root}#nixosConfigurations.partridge.config.alcachofa.remoteDeploy",
    )
)
cache = config["cacheName"]
key = config["cachePublicKey"]

with tempfile.TemporaryDirectory(prefix="check-ci-deploy-") as directory:
    temp = Path(directory)
    log = temp / "calls"
    stub = temp / "stub"
    stub.write_text("""#!/usr/bin/env bash
name=${0##*/}
if [[ "$name" == systemd-cat ]]; then
  # The wrapped command logs its own call.
  printf 'systemd-cat %s %s\\n' "$1" "$2" >> "$TEST_LOG"
else
  printf '%s' "$name" >> "$TEST_LOG"
  printf ' %s' "$@" >> "$TEST_LOG"
  printf '\\n' >> "$TEST_LOG"
fi
case "$name" in
  nix)
    if [[ "$1" == eval && "$*" == *toplevel.outPath* ]]; then
      printf '%s\\n' "$TEST_PATH"
    fi
    ;;
  nix-store)
    [[ "${TEST_FETCH_FAIL:-0}" == 0 ]] || exit 1
    [[ "$*" != *--add-root* || "${TEST_PIN_FAIL:-0}" == 0 ]] || exit 1
    ;;
  nix-env) [[ "${TEST_PROFILE_FAIL:-0}" == 0 ]] || exit 1 ;;
  nixos-rebuild)
    echo "$TEST_LEAK"; echo "$TEST_LEAK" >&2
    # The old recovery command fails on flake-only hosts, as in production.
    [[ "$*" != *--rollback* ]] || exit 1
    [[ "${TEST_SWITCH_FAIL:-0}" == 0 ]] || exit 1
    ;;
  systemctl)
    if [[ "$1" == is-active ]]; then
      [[ "${TEST_HEALTH_FAIL:-0}" == 0 ]] || exit 1
      if [[ "${TEST_HEALTH_UNTIL_RECOVERY:-0}" == 1 ]]; then
        [[ "$(< "$TEST_LOG")" == *"restore switch"* ]] || exit 1
      fi
    elif [[ "$*" == "show --property=NFailedUnits --value" ]]; then
      echo 3
    elif [[ $# == 5 && "${*:1:4}" == \
        "show --property=ActiveState --property=SubState --property=Result" ]]; then
      printf 'ActiveState=failed\nSubState=failed\nResult=exit-code\n'
    elif [[ "$1" != start ]]; then
      # status, list-units and an unfiltered show print journal lines,
      # instance names, environments and command lines.
      echo "$TEST_LEAK"; echo "$TEST_LEAK" >&2
    fi
    ;;
  journalctl) echo "$TEST_LEAK"; echo "$TEST_LEAK" >&2 ;;
  systemd-cat)
    [[ "${TEST_JOURNAL_FAIL:-0}" == 0 ]] || exit 1
    shift 2
    exec "$@" > /dev/null 2>&1
    ;;
  curl)
    # Fail the first N requests, as a service that is still starting would.
    if [[ "${TEST_HTTP_FAIL:-0}" != 0 ]] ||
        (( $(grep -c '^curl' "$TEST_LOG") <= ${TEST_HTTP_FAILURES:-0} )); then
      echo "$TEST_CURL_ERROR" >&2
      exit 1
    fi
    ;;
  flock) [[ "${TEST_LOCK_FAIL:-0}" == 0 ]] || exit 1 ;;
  activate) [[ "${TEST_SWITCH_FAIL:-0}" == 0 ]] || exit 1 ;;
  restore)
    echo "$TEST_LEAK"; echo "$TEST_LEAK" >&2
    [[ "${TEST_RECOVERY_FAIL:-0}" == 0 ]] || exit 1
    ;;
  hostname) echo partridge ;;
  readlink)
    [[ "${TEST_READLINK_FAIL:-0}" == 0 ]] || exit 1
    if [[ "$*" == *profiles/system* ]]; then
      echo "${TEST_PROFILE:-$TEST_PREVIOUS}"
    else
      echo "$TEST_PREVIOUS"
    fi
    ;;
esac
""")
    stub.chmod(0o755)
    for name in (
        "nix",
        "nix-store",
        "nix-env",
        "nixos-rebuild",
        "systemctl",
        "systemd-cat",
        "journalctl",
        "curl",
        "flock",
        "activate",
        "restore",
        "hostname",
        "readlink",
    ):
        (temp / name).symlink_to(stub)
    scripts = {}
    for name, text in (("switch", switch), ("bootstrap", bootstrap)):
        text = text.replace("/run/current-system/sw/bin/", f"{temp}/")
        text = text.replace(
            '"$actual_path/bin/switch-to-configuration"', f'"{temp}/activate"'
        )
        text = text.replace(
            '"$previous/bin/switch-to-configuration"', f'"{temp}/activate"'
        )
        if name == "switch":
            # Replace Partridge's endpoints with one the stubbed curl can fail.
            text, count = re.subn(
                r"http_checks=\([^)]*\)",
                "http_checks=(http://127.0.0.1:9465/api/items)",
                text,
            )
            assert count == 1, "http_checks assignment not found"
            text = re.sub(r"/nix/store/[^/]+/bin/curl", str(temp / "curl"), text)
            text = text.replace(f'"{temp}/activate"', f'"{temp}/restore"')
            text = text.replace('"$previous/sw/bin/nix-env"', f'"{temp}/nix-env"')
            text = text.replace('"$previous/sw/bin/systemctl"', f'"{temp}/systemctl"')
            text = text.replace(
                '"$previous/sw/bin/systemd-cat"', f'"{temp}/systemd-cat"'
            )
            text = text.replace('"$previous/sw/bin/journalctl"', f'"{temp}/journalctl"')
            text = text.replace(
                "/run/lab-switch-recovery.XXXXXX", str(temp / "recovery.XXXXXX")
            )
        text = text.replace('"$EUID" != 0', "0 != 0")
        text = text.replace("/run/lock/lab-bootstrap.lock", str(temp / "lock"))
        text = text.replace("sleep 5", ":")
        variants = {name: text}
        if name == "switch":
            bare, count = re.subn(
                r"(?m)^(healthchecks|http_checks)=.*$", r"\1=()", text
            )
            assert count == 2, "health check assignments not found"
            variants["switch-unchecked"] = bare
        for variant, text in variants.items():
            scripts[variant] = temp / variant
            scripts[variant].write_text(text)
            subprocess.run(["bash", "-n", str(scripts[variant])], check=True)

    def run(name, args=(), request="", **overrides):
        log.write_text("")
        env = dict(
            os.environ,
            PATH=f"{temp}:{os.environ['PATH']}",
            TEST_LOG=str(log),
            TEST_PATH=expected,
            TEST_PREVIOUS=previous,
            TEST_LEAK=leak,
            TEST_CURL_ERROR=curl_error,
            SSH_ORIGINAL_COMMAND=request,
        )
        env.update(overrides)
        result = subprocess.run(
            ["bash", str(scripts[name]), *args], env=env, text=True, capture_output=True
        )
        assert not list(temp.glob("recovery.*")), "recovery root leaked"
        if name.startswith("switch"):
            # The deploy log is public: the switch's own output and anything
            # systemctl prints beyond a unit's state belong in the journal.
            assert leak not in result.stdout + result.stderr, (
                "host output in deploy log"
            )
            calls = log.read_text().splitlines()
            for index, call in enumerate(calls):
                assert call.startswith(switch_calls), call
                if (
                    call.startswith(("nixos-rebuild ", "restore "))
                    and "TEST_JOURNAL_FAIL" not in overrides
                ):
                    assert calls[index - 1] == "systemd-cat -t lab-switch", call
        return result, log.read_text()

    leak = "host journal line"
    curl_error = "curl: stub failure"
    switch_calls = (
        "readlink -e ",
        "nix eval ",
        "nix-store ",
        "nix-env --profile ",
        "systemd-cat -t lab-switch",
        "nixos-rebuild switch ",
        "restore switch",
        "systemctl is-active --quiet ",
        "systemctl start ",
        "systemctl show --property=",
        "curl ",
    )
    units = config["postSwitchHealthchecks"]
    unit_pointer = "and in Loki: journalctl -u <unit>"
    pointer = "and in Loki: journalctl -t lab-switch; journalctl -u <unit>"
    http_failing = "http check failing: http://127.0.0.1:9465/api/items"

    def unit_states(stderr):
        return re.findall(
            r"^unit (\S+): ActiveState=failed SubState=failed Result=exit-code$",
            stderr,
            re.MULTILINE,
        )

    pinned = f"lab-switch {sha} {cache} {key} {expected}"
    result, calls = run("switch", request=pinned)
    assert result.returncode == 0, result.stderr
    assert "--option max-jobs 0" in calls and "--option builders " in calls
    assert "--option require-sigs true" in calls
    assert f"nix-store --realise {expected}" in calls and "nix build" not in calls
    assert expected not in calls.splitlines()[0]  # evaluated flake, then path check
    assert "nixos-rebuild switch --flake github:EdwardSalkeld/lab/" in calls
    assert f"--realise {previous} --option builders  --option max-jobs 0" in calls
    assert calls.index("--add-root") < calls.index("nixos-rebuild switch")
    assert "restore switch" not in calls and "nix-env" not in calls
    assert calls.index("systemd-cat -t lab-switch") < calls.index(
        "nixos-rebuild switch"
    )
    assert pointer not in result.stderr and "unit " not in result.stderr
    assert (
        "curl --fail --silent --show-error --max-time 10 --output /dev/null http://127.0.0.1:9465/api/items"
        in calls
    )
    for request in (
        "",
        "lab-switch",
        "lab-switch bad test key path",
        pinned + " extra",
        f"lab-switch {sha} other {key} {expected}",
        f"lab-switch {sha} {cache} test.cachix.org-1:AAAA= {expected}",
    ):
        result, calls = run("switch", request=request)
        assert result.returncode != 0 and not calls, (request, calls)
    for overrides in ({"TEST_FETCH_FAIL": "1"}, {"TEST_PATH": previous}):
        result, calls = run("switch", request=pinned, **overrides)
        assert result.returncode != 0 and "nixos-rebuild" not in calls
    for overrides in ({"TEST_PIN_FAIL": "1"}, {"TEST_READLINK_FAIL": "1"}):
        result, calls = run("switch", request=pinned, **overrides)
        assert result.returncode != 0 and "nixos-rebuild" not in calls

    # A fetch validates, checks and realises the path as a switch does, roots
    # it for the secrets receiver, then stops: no rollback root, switch or
    # health check, even when the host already runs that system.
    fetch = f"lab-fetch {sha} {cache} {key} {expected}"
    fetch_root = (
        "nix-store --add-root /nix/var/nix/gcroots/lab-fetch-system --indirect"
        f" --realise {expected}"
    )
    for overrides in ({}, {"TEST_PREVIOUS": expected, "TEST_PROFILE": expected}):
        result, calls = run("switch", request=fetch, **overrides)
        assert result.returncode == 0, result.stderr
        assert "--option require-sigs true" in calls and "--option max-jobs 0" in calls
        assert f"nix-store --realise {expected}" in calls
        assert calls.splitlines()[0].startswith("nix eval ")
        assert calls.splitlines()[-1].startswith(fetch_root), calls
        assert calls.count("--add-root") == 1, calls
        for absent in ("readlink", "nixos-rebuild", "systemctl", "curl"):
            assert absent not in calls, (absent, calls)
    for overrides in (
        {"TEST_FETCH_FAIL": "1"},
        {"TEST_PATH": previous},
        {"TEST_PIN_FAIL": "1"},
    ):
        result, calls = run("switch", request=fetch, **overrides)
        assert result.returncode != 0 and "nixos-rebuild" not in calls
    for request in (
        fetch + " extra",
        f"lab-fetch {sha} other {key} {expected}",
        f"lab-fetches {sha} {cache} {key} {expected}",
    ):
        result, calls = run("switch", request=request)
        assert result.returncode != 0 and not calls, (request, calls)

    # A service that becomes ready within the polling window is not rolled back.
    result, calls = run("switch", request=pinned, TEST_HTTP_FAILURES="3")
    assert result.returncode == 0, result.stderr
    assert "restore switch" not in calls
    result, calls = run("switch", request=pinned, TEST_HTTP_FAILURES="18")
    assert result.returncode != 0 and calls.count("restore switch") == 1
    assert pointer in result.stderr
    # The report before the rollback names the check that polling saw fail,
    # without probing again while the rollback waits.
    assert result.stderr.count(http_failing) == 1
    assert calls.count("curl ") == 19
    assert result.stderr.count(curl_error) == 18

    # A journal that refuses the stream costs the output, not the switch.
    result, calls = run("switch", request=pinned, TEST_JOURNAL_FAIL="1")
    assert result.returncode == 0, result.stderr
    assert "nixos-rebuild switch" in calls and "restore switch" not in calls
    assert "journal unavailable" in result.stderr
    result, calls = run(
        "switch", request=pinned, TEST_JOURNAL_FAIL="1", TEST_SWITCH_FAIL="1"
    )
    assert result.returncode != 0 and calls.count("restore switch") == 1
    assert unit_pointer in result.stderr and "-t lab-switch" not in result.stderr

    # A host with no health checks reports a failed switch and where to look.
    result, calls = run("switch-unchecked", request=pinned)
    assert result.returncode == 0, result.stderr
    assert "journalctl" not in result.stderr and "systemctl" not in calls
    result, calls = run("switch-unchecked", request=pinned, TEST_SWITCH_FAIL="1")
    assert result.returncode != 0 and calls.count("restore switch") == 1
    assert result.stderr.count(pointer) == 1
    assert "systemctl" not in calls and "curl" not in calls

    # A host already running the requested system and booting into it skips
    # the fetch and switch but is still health checked.
    result, calls = run("switch", request=pinned, TEST_PREVIOUS=expected)
    assert result.returncode == 0, result.stderr
    assert "skipping the switch" in result.stdout
    assert "nix eval" not in calls and "nix-store" not in calls
    assert "nixos-rebuild" not in calls and "nix-env" not in calls
    assert "restore" not in calls and "systemctl start " not in calls
    assert "systemctl is-active" in calls and "curl " in calls
    result, calls = run(
        "switch", request=pinned, TEST_PREVIOUS=expected, TEST_HTTP_FAILURES="3"
    )
    assert result.returncode == 0, result.stderr
    assert "nixos-rebuild" not in calls and "systemctl start " not in calls
    result, calls = run(
        "switch", request=pinned, TEST_PREVIOUS=expected, TEST_HTTP_FAIL="1"
    )
    assert result.returncode != 0
    assert "nixos-rebuild" not in calls and "restore" not in calls
    assert "systemctl start " in calls
    assert "health checks still failing after service recovery" in result.stderr
    assert result.stderr.count(http_failing) == 1
    # No switch ran, so the pointer names only the unit journals.
    assert unit_pointer in result.stderr and "-t lab-switch" not in result.stderr
    assert not unit_states(result.stderr)
    # Polling shows curl's error; the final report probes once more, quietly.
    assert result.stderr.count(curl_error) == calls.count("curl ") - 1
    result, calls = run(
        "switch", request=pinned, TEST_PREVIOUS=expected, TEST_PROFILE=previous
    )
    assert result.returncode == 0, result.stderr
    assert "skipping the switch" not in result.stdout
    assert "nixos-rebuild switch" in calls
    result, calls = run(
        "switch",
        request=f"lab-switch {sha} other {key} {expected}",
        TEST_PREVIOUS=expected,
    )
    assert result.returncode != 0 and not calls

    restore_profile = f"nix-env --profile /nix/var/nix/profiles/system --set {previous}"
    for overrides in (
        {"TEST_SWITCH_FAIL": "1"},
        {"TEST_HEALTH_FAIL": "1"},
        {"TEST_HTTP_FAIL": "1"},
        {"TEST_HEALTH_UNTIL_RECOVERY": "1"},
        {"TEST_SWITCH_FAIL": "1", "TEST_HEALTH_FAIL": "1"},
        # Re-deploying the running closure when the profile has moved on must
        # still switch, and must not select an older generation.
        {"TEST_SWITCH_FAIL": "1", "TEST_PREVIOUS": expected, "TEST_PROFILE": previous},
    ):
        result, calls = run("switch", request=pinned, **overrides)
        prior = overrides.get("TEST_PREVIOUS", previous)
        profile = f"nix-env --profile /nix/var/nix/profiles/system --set {prior}"
        assert result.returncode != 0, result.stderr
        assert calls.count(profile) == 1 and calls.count("restore switch") == 1
        assert calls.index(profile) < calls.index("restore switch")
        assert "--rollback" not in calls and calls.count("nixos-rebuild") == 1
        assert result.stderr.count(pointer) == 1
        assert calls.count("systemd-cat -t lab-switch") == 4
        if "TEST_HEALTH_FAIL" in overrides:
            assert set(unit_states(result.stderr)) == set(units) and units
            assert "units in failed state on partridge: 3" in result.stderr
        elif "TEST_HEALTH_UNTIL_RECOVERY" in overrides:
            # Reported before the rollback, which then fixes the units.
            assert unit_states(result.stderr) == units and units
            assert "units in failed state" not in result.stderr
        else:
            assert not unit_states(result.stderr)
        if "TEST_HEALTH_FAIL" not in overrides and "TEST_HTTP_FAIL" not in overrides:
            assert "systemctl start " not in calls
        if "TEST_HTTP_FAIL" in overrides:
            assert "systemctl start " in calls
            assert "health checks still failing after service recovery" in result.stderr
            # Once before the rollback and once in the final report.
            assert result.stderr.count(http_failing) == 2
            assert result.stderr.count(curl_error) == calls.count("curl ") - 1
    for overrides, diagnostic in (
        ({"TEST_RECOVERY_FAIL": "1"}, "activating the previous system also failed"),
        ({"TEST_PROFILE_FAIL": "1"}, "restoring the previous system profile failed"),
    ):
        result, calls = run(
            "switch",
            request=pinned,
            TEST_SWITCH_FAIL="1",
            TEST_HEALTH_FAIL="1",
            **overrides,
        )
        assert result.returncode != 0 and diagnostic in result.stderr
        assert restore_profile in calls and calls.count("restore switch") == 1
        assert "systemctl start " in calls, "last-resort service recovery was skipped"

    args = ["partridge", sha, cache, key, expected]
    result, calls = run("bootstrap", ["switch", *args, previous], TEST_LOCK_FAIL="1")
    assert result.returncode != 0 and "nix-env" not in calls
    result, calls = run("bootstrap", ["plan", *args])
    assert result.returncode == 0, result.stderr
    assert "nix store diff-closures" in calls
    assert f"nix-store --realise {expected}" in calls and "nix build" not in calls
    assert "nix-env" not in calls and "activate" not in calls
    for overrides in ({"TEST_FETCH_FAIL": "1"}, {"TEST_PATH": previous}):
        result, calls = run("bootstrap", ["switch", *args, previous], **overrides)
        assert result.returncode != 0 and "nix-env" not in calls
    result, calls = run("bootstrap", ["switch", *args, expected])
    assert result.returncode != 0 and "nix-env" not in calls
    result, calls = run("bootstrap", ["switch", *args, previous])
    assert result.returncode == 0, result.stderr
    assert f"nix-env --profile /nix/var/nix/profiles/system --set {expected}" in calls
    assert "nixos-rebuild" not in calls
    result, calls = run("bootstrap", ["switch", *args, previous], TEST_SWITCH_FAIL="1")
    assert result.returncode != 0
    assert f"nix-env --profile /nix/var/nix/profiles/system --set {previous}" in calls

print("CI deployment fetch, refusal and recovery checks passed")
