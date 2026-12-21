# Removes what sops-nix left on each host: its age key, and the decrypted
# secrets under /run until the next reboot. A switch that changes tmpfiles
# rules restarts systemd-tmpfiles-resetup, which runs with --remove, so this
# takes effect at the first switch without sops-nix.
# Delete this module once every host has switched.
{
  systemd.tmpfiles.rules = [
    "R /var/lib/sops-nix - - - - -"
    "R /run/secrets.d - - - - -"
    "r /run/secrets - - - - -"
    "r /run/secrets-for-users - - - - -"
  ];
}
