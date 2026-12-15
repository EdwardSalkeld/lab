# What Kite's pull of Falcon's FreshRSS backups needs to know about the two
# hosts. All of it is public. The pull stays switched off while any is missing.
{
  # The first two fields of /etc/ssh/ssh_host_ed25519_key.pub on Falcon.
  falconHostKey = null;
  # The first two fields of /var/lib/freshrss-backup-pull/id_ed25519.pub on
  # Kite, which makes the key the first time it is switched with the pull
  # enabled.
  kitePullKey = null;
  # The output of `tailscale ip` on Kite, as strings. Falcon accepts the key
  # from these addresses only.
  kiteTailnetAddresses = [ ];
}
