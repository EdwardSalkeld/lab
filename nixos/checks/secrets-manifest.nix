# fourth reads nixos/secrets-manifest.json from its checkout of main to decide
# which secrets to send to which host, so the checked-in copy must match what
# the hosts declare.
{
  pkgs,
  manifest,
  checkedIn,
}:
pkgs.runCommand "secrets-manifest-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
  jq -S . ${builtins.toFile "lab-secrets-manifest.json" (builtins.toJSON manifest)} > expected.json
  if ! diff -u ${checkedIn} expected.json; then
    echo 'nixos/secrets-manifest.json is out of date; run scripts/update-secrets-manifest.sh' >&2
    exit 1
  fi
  touch "$out"
''
