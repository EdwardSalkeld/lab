# What Kite's pull of Falcon's FreshRSS backups needs to know about the two
# hosts. All of it is public. The pull stays switched off while any is missing.
{
  # The first two fields of /etc/ssh/ssh_host_ed25519_key.pub on Falcon.
  falconHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEaJeEzOd5LfHJLRGlZDJws+nrFjcO+Su21NXED9/+au";
  # The first two fields of /var/lib/freshrss-backup-pull/id_ed25519.pub on
  # Kite. This key was generated on Kite before the first switch.
  kitePullKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK4Cvqp7uUDyl7RVK1jrmME0xLWbSPx9u7kIxmL0n942";
  # The output of `tailscale ip` on Kite, as strings. Falcon accepts the key
  # from these addresses only.
  kiteTailnetAddresses = [
    "100.77.23.72"
    "fd7a:115c:a1e0::8d33:174a"
  ];
}
