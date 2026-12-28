#!/usr/bin/env bash
# Run on the host (intimidator). Safe to re-run.
#
#   sudo bash intimidator/guest-backups/install.sh pihole   # backup job, into container 104
#   sudo bash intimidator/guest-backups/install.sh check    # hourly check, on the host
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PIHOLE_CT=104

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ "$(id -u)" -eq 0 ]] || die "run with sudo"

case "${1:-}" in
  pihole)
    pct config "$PIHOLE_CT" | grep -qx 'hostname: pihole' || die "container $PIHOLE_CT is not pihole"
    src="$SCRIPT_DIR/pihole"
    pct push "$PIHOLE_CT" "$src/pihole-backup" /usr/local/sbin/pihole-backup --perms 755
    pct push "$PIHOLE_CT" "$src/pihole-backup.service" /etc/systemd/system/pihole-backup.service --perms 644
    pct push "$PIHOLE_CT" "$src/pihole-backup.timer" /etc/systemd/system/pihole-backup.timer --perms 644
    pct exec "$PIHOLE_CT" -- systemctl daemon-reload
    pct exec "$PIHOLE_CT" -- systemctl enable --now pihole-backup.timer
    echo "installed; run one now with: sudo pct exec $PIHOLE_CT -- systemctl start pihole-backup.service"
    ;;
  check)
    install -m 755 "$SCRIPT_DIR/guest-backup-check" /usr/local/sbin/guest-backup-check
    install -m 644 "$SCRIPT_DIR/guests.conf" /etc/guest-backup-check.conf
    install -m 644 "$SCRIPT_DIR/guest-backup-check.service" "$SCRIPT_DIR/guest-backup-check.timer" /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now guest-backup-check.timer
    echo "installed; run one now with: sudo systemctl start guest-backup-check.service"
    ;;
  *) die "usage: install.sh pihole|check" ;;
esac
