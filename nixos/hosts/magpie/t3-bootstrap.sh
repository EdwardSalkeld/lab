set -euo pipefail
case "${SSH_ORIGINAL_COMMAND:-}" in
  inspect)
    lsblk -o NAME,PATH,SIZE,TYPE,SERIAL,FSTYPE,LABEL,MOUNTPOINTS
    systemctl show t3.service -p ActiveState -p SubState -p Result -p ExecMainStatus
    exit ;;
  setup|verify) ;;
  *) exit 64 ;;
esac

exec 9>/run/magpie-t3-bootstrap.lock
flock -n 9
disk=$(lsblk -dnpo PATH,TYPE,SERIAL | awk '$2=="disk" && $3=="magpie-t3" {print $1}')
[[ "$disk" =~ ^/dev/sd[a-z]+$ ]]
[[ $(blockdev --getsize64 "$disk") == 21474836480 ]]
[[ $(lsblk -nrpo NAME "$disk") == "$disk" ]]
if [[ "$SSH_ORIGINAL_COMMAND" == setup ]]; then
  signatures=$(wipefs --noheadings --output TYPE "$disk")
  if [[ -z "$signatures" ]]; then
    [[ -z "$(lsblk -nro MOUNTPOINTS "$disk")" ]]
    [[ ! -e /dev/disk/by-label/magpie-t3 ]]
    # Fail closed on unrecognised data, even without a filesystem signature.
    cmp -n 21474836480 "$disk" /dev/zero
    mkfs.ext4 -q -L magpie-t3 "$disk"
    udevadm settle
  fi
  [[ $(readlink -e /dev/disk/by-label/magpie-t3) == "$disk" ]]
  systemctl start srv-t3.mount
fi
[[ $(findmnt -nro SOURCE --mountpoint /srv/t3) == "$disk" ]]
[[ $(blkid -s LABEL -o value "$disk") == magpie-t3 ]]
if [[ "$SSH_ORIGINAL_COMMAND" == setup ]]; then
  [[ ! -L /srv/t3/home ]]
  install -d -m 0700 -o t3 -g t3 /srv/t3/home
  systemctl start t3.service
fi
systemctl is-active t3.service chatting-worker.service chatting-bbmb.service chatting-handler.service
df -h /srv/t3
curl -fsS --max-time 5 http://127.0.0.1:3773/api/auth/session | jq -e '.authenticated == false'
