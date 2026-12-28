# Guest backups

Guests keep their live data on their own disk. Each night they write a finished
copy to a folder on `tank`, mounted from the host, and the nightly Duplicacy
run (`../duplicacy`) sends it to B2. Each guest sees only its own folder.

| Guest | Copy | Folder on the host | When |
|---|---|---|---|
| 104 pihole | Teleporter zip: settings, lists, groups, clients | `/mnt/tank/guest-backups/pihole` | 01:15, newest 3 kept |

Pi-hole's query history, downloaded blocklists, TLS certificate and Tailscale
identity are left out. The zip holds the web password's hash and device names.

## A missing mount must not stop the guest

A normal Proxmox mount point (`mp0`) stops a container from starting when the
host's folder is missing. So the mount is a raw LXC entry with `optional`: the
container starts without it, the backup job refuses to run, and the check below
alerts. Once `tank` is back, restart the container to get the mount again.

## Alerts

`guest-backup-check.timer` runs hourly on the host. It pushes DOWN to a Kuma
push monitor, saying why, when a dataset on `tank` is not mounted or a guest's
newest copy is missing, empty or over 26 hours old. `guests.conf` lists the
guests.

Create a push monitor named `guest backups` with heartbeat interval 7200 s (two
runs) and no retries, and put its URL in `/etc/default/compose-updater`:

```
GUEST_BACKUP_PUSH_URL="https://status.rooday.com/api/push/<push-token>"
```

## Install

On the host. A merge alone installs nothing; re-run `install.sh` after changes.

1. Add the mount to the container, then restart it (DNS is down meanwhile).
   The line must come before any `[snapshot]` section in the file.

   ```bash
   echo 'lxc.mount.entry: /mnt/tank/guest-backups/pihole mnt/backup none bind,optional,create=dir 0 0' | sudo tee -a /etc/pve/lxc/104.conf
   sudo pct reboot 104
   sudo pct exec 104 -- mountpoint /mnt/backup
   ```

2. Install the job and make the first copy:

   ```bash
   sudo bash intimidator/guest-backups/install.sh pihole
   sudo pct exec 104 -- systemctl start pihole-backup.service
   sudo ls -la /mnt/tank/guest-backups/pihole
   ```

3. Install the check and run it once:

   ```bash
   sudo bash intimidator/guest-backups/install.sh check
   sudo systemctl start guest-backup-check.service
   sudo journalctl -u guest-backup-check.service -n 5 --no-pager
   ```

## Restore Pi-hole

Take a zip from the folder above, or an older one from B2 (see Restore in
`../duplicacy/README.md`). In Pi-hole's web interface: Settings > Teleporter >
import. Or in the container, as root:

```bash
pihole-FTL --teleporter <file>.zip
chown -R pihole:pihole /etc/pihole
systemctl restart pihole-FTL
pihole updateGravity     # downloads the blocklists again
```

The import replaces the settings and lists. It skips `/etc/hosts` and the table
of known devices, although both are in the zip.
