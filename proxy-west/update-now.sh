#!/usr/bin/env bash
set -euo pipefail

unit="proxy-west-update.service"

if ! systemctl list-unit-files "$unit" >/dev/null 2>&1; then
  echo "$unit is not installed." >&2
  echo "Install it first: sudo bash proxy-west/systemd/install.sh" >&2
  exit 1
fi

# The timer skips a deploy when nothing changed; a manual run always deploys
# (pulls every image and recreates whatever changed).
sudo mkdir -p /var/lib/proxy-west-updater
sudo touch /var/lib/proxy-west-updater/force

echo "Starting $unit..."
status=0
# Type=oneshot, so systemctl start returns when the deploy finishes.
sudo systemctl start "$unit" || status=$?

echo
echo "Last log lines:"
sudo journalctl -u "$unit" --no-pager -n 20 || true

exit "$status"
