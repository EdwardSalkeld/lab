# Runs a command with the spend ledger's agent token in its environment.
#
# The ledger and the Chatting handler already share the ingestion token, so both
# derive the agent token from it rather than keeping a second shared secret in
# the store. Rotating the ingestion token rotates this one too. The derivation
# must stay the same on both hosts, which is why it lives here.
#
# Usage: with-ledger-agent-token SOURCE_VARIABLE TARGET_VARIABLE COMMAND...
{ pkgs }:

pkgs.writeShellApplication {
  name = "with-ledger-agent-token";
  runtimeInputs = [ pkgs.coreutils ];
  text = ''
    source_variable="$1"
    target_variable="$2"
    shift 2
    # Without an ingestion token the variable stays unset, which leaves agent
    # access off. printf is a builtin, so the token is never an argument.
    if [ -n "''${!source_variable:-}" ]; then
      derived="$(printf 'spend-ledger agent token v1\n%s' "''${!source_variable}" | sha256sum)"
      export "$target_variable=''${derived%% *}"
      unset derived
    fi
    exec "$@"
  '';
}
