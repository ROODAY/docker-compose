#!/usr/bin/env bash
# Run on the host (intimidator). Safe to re-run.
#
#   sudo bash intimidator/guest-backups/install.sh mount GUEST   # folder + mount; restarts the container
#   sudo bash intimidator/guest-backups/install.sh GUEST         # backup job, into the container
#   sudo bash intimidator/guest-backups/install.sh harmony       # stand-ins, so the VM starts without tank
#   sudo bash intimidator/guest-backups/install.sh check         # hourly check, on the host
#
# GUEST is pihole, minecraft or gmod.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BACKUPS=/mnt/tank/guest-backups

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ "$(id -u)" -eq 0 ]] || die "run with sudo"

# Sets ct to the guest's container ID, after checking that it is that guest.
find_ct() {
  case "$1" in
    pihole) ct=104 ;;
    minecraft) ct=105 ;;
    gmod) ct=106 ;;
    *) die "usage: install.sh mount GUEST | GUEST | harmony | check" ;;
  esac
  local config
  config="$(pct config "$ct")"
  grep -qx "hostname: $1" <<<"$config" || die "container $ct is not $1"
}

add_mount() {
  local conf="/etc/pve/lxc/$ct.conf"
  [[ "$(findmnt -no SOURCE "$BACKUPS")" == tank/guest-backups ]] || die "$BACKUPS is not mounted"
  # A line added after a [section] would belong to a snapshot, not to the container.
  if grep -q '^\[' "$conf"; then die "$conf has sections; add the mount by hand, above them"; fi
  # 100000 is root in an unprivileged container.
  install -d -m 700 -o 100000 -g 100000 "$BACKUPS/$1"
  if grep -qF "$BACKUPS/$1 " "$conf"; then
    echo "$conf already has the mount"
  else
    echo "lxc.mount.entry: $BACKUPS/$1 mnt/backup none bind,optional,create=dir 0 0" >>"$conf"
  fi
  if [[ "$(pct status "$ct")" == "status: running" ]] && ! pct exec "$ct" -- mountpoint -q /mnt/backup; then
    pct reboot "$ct"
    sleep 10
  fi
  pct exec "$ct" -- mountpoint /mnt/backup
}

# push FILE DESTINATION MODE
push() { pct push "$ct" "$SCRIPT_DIR/$1" "$2" --perms "$3"; }

enable_job() {
  pct exec "$ct" -- systemctl daemon-reload
  pct exec "$ct" -- systemctl enable --now "$1.timer"
  echo "installed; run one now with: sudo pct exec $ct -- systemctl start $1.service"
}

case "${1:-}" in
  mount)
    find_ct "${2:-}"
    add_mount "$2"
    ;;
  pihole)
    find_ct pihole
    push pihole/pihole-backup /usr/local/sbin/pihole-backup 755
    push pihole/pihole-backup.service /etc/systemd/system/pihole-backup.service 644
    push pihole/pihole-backup.timer /etc/systemd/system/pihole-backup.timer 644
    enable_job pihole-backup
    ;;
  minecraft | gmod)
    find_ct "$1"
    push game/game-backup /usr/local/sbin/game-backup 755
    push game/game-backup.service /etc/systemd/system/game-backup.service 644
    push game/game-backup.timer /etc/systemd/system/game-backup.timer 644
    if [[ "$1" == minecraft ]]; then
      pct exec "$ct" -- mkdir -p /etc/systemd/system/game-backup.service.d
      push game/minecraft-save-on.conf /etc/systemd/system/game-backup.service.d/save-on.conf 644
    fi
    enable_job game-backup
    ;;
  harmony)
    bash "$SCRIPT_DIR/lock-standins.sh" /mnt/tank/harmony-backups /mnt/tank/harmony-storage
    ;;
  check)
    install -m 755 "$SCRIPT_DIR/guest-backup-check" /usr/local/sbin/guest-backup-check
    install -m 644 "$SCRIPT_DIR/guests.conf" /etc/guest-backup-check.conf
    install -m 644 "$SCRIPT_DIR/guest-backup-check.service" "$SCRIPT_DIR/guest-backup-check.timer" /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now guest-backup-check.timer
    echo "installed; run one now with: sudo systemctl start guest-backup-check.service"
    ;;
  *) die "usage: install.sh mount GUEST | GUEST | harmony | check" ;;
esac
