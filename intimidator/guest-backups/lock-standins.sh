#!/usr/bin/env bash
# Run on the host, as root, by "install.sh harmony". Safe to re-run.
#
# Proxmox won't start a VM when a virtiofs folder is missing. So for each folder
# named here, make an empty, locked stand-in on the host's own disk, underneath
# the place where tank is mounted. It is hidden while tank is mounted. Without
# tank, the VM starts with empty folders that nobody, not even root, can write
# to, so nothing lands on the wrong disk.
#
# To remove one: chattr -i, then rmdir, through the same bind mount.
set -euo pipefail

[[ "$(id -u)" -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
(($#)) || { echo "usage: lock-standins.sh /mnt/tank/FOLDER..." >&2; exit 1; }

# In a private mount namespace: the host's mounts don't change.
if [[ -z "${STANDINS_PRIVATE:-}" ]]; then
  STANDINS_PRIVATE=1 exec unshare --mount --propagation private bash "$0" "$@"
fi

# A plain bind mount of / shows the root disk without the mounts on top of it.
root="$(mktemp -d)"
trap 'umount "$root" && rmdir "$root"' EXIT
mount --bind / "$root"

for path in "$@"; do
  [[ "$path" == /mnt/tank/* ]] || { echo "ERROR: $path is not under /mnt/tank" >&2; exit 1; }
  dir="$root$path"
  if [[ -d "$dir" && -n "$(ls -A "$dir")" ]]; then
    echo "ERROR: $path on the root disk is not empty; look at it first" >&2
    exit 1
  fi
  if [[ ! -d "$dir" ]]; then
    mkdir -p "$dir"
    chmod 555 "$dir"
  fi
  chattr +i "$dir"
  echo "locked stand-in for $path"
done
