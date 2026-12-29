# Guest backups

Guests keep their live data on their own disk. Each night they write a finished
copy to a folder on `tank`, mounted from the host, and the nightly Duplicacy
run (`../duplicacy`) sends it to B2. Each guest sees only its own folder.

| Guest | Copy | When |
|---|---|---|
| 104 pihole | Teleporter zip: settings, lists, groups, clients | 01:15 |
| 105 minecraft | tar of `/opt/minecraft`, without logs and what Paper downloads itself | 01:20 |
| 100 spaceengineers (VM) | every world, the Workshop mods and the server cfg, as plain files, over Samba | 01:00 |
| 106 gmod | tar of the start scripts and, from `garrysmod`, `addons`, `cfg`, `data`, `settings`, `lua`, `gamemodes`, `maps` and `sv.db`; the Workshop addons as files in `workshop` | 01:20 |

The copies are in `/mnt/tank/guest-backups/<guest>` on the host, newest 3 kept.
GMod's `workshop` folder is one copy instead, and nothing in it is deleted: an
addon that disappears from the Workshop stays there.
They hold secrets: Pi-hole's password hash, the RCON password, GMod's Steam
token, Space Engineers' Remote API key.

Minecraft's saving is turned off for the moment of the copy. The game servers
stay up. Pi-hole's query history and downloaded blocklists, and GMod's game
files, are left out.

**Exception:** Harmony's uploaded files live on `tank` (`harmony-storage`), too
big for its own disk. The nightly backup reads them from a ZFS snapshot.
Harmony's own job writes its database copies to `harmony-backups` at 03:00.

## A missing mount must not stop the guest

- **Containers:** a normal Proxmox mount point (`mp0`) stops a container from
  starting when the host's folder is missing. So the mount is a raw LXC entry
  with `optional`: the container starts without it, the backup job refuses to
  run, and the check below alerts.
- **Harmony (VM):** Proxmox won't start a VM when a virtiofs folder is missing.
  `lock-standins.sh` puts empty, locked folders on the host's own disk,
  underneath where `tank` is mounted. Without `tank`, the VM starts with those,
  uploaded files are unavailable, and nothing can be written to the wrong disk.
- **Space Engineers (VM):** the share is used only during the backup, so
  nothing depends on it.

Once `tank` is back, restart the guest to get the mount again.

## Alerts

`guest-backup-check.timer` runs hourly on the host. It pushes DOWN to the Kuma
push monitor `guest backups`, saying why, when a dataset on `tank` is not
mounted or a newest copy is missing, empty or too old. `guests.conf` lists the
copies, Harmony's and Home Assistant's included.

The monitor has heartbeat interval 7200 s (two runs) and no retries. Its URL is
in `/etc/default/compose-updater`:

```
GUEST_BACKUP_PUSH_URL="https://status.rooday.com/api/push/<push-token>"
```

## Install

On the host. A merge alone installs nothing; re-run after changes. GUEST is
`pihole`, `minecraft` or `gmod`.

```bash
sudo bash intimidator/guest-backups/install.sh mount GUEST   # restarts the container if the mount is new
sudo bash intimidator/guest-backups/install.sh GUEST         # then make the first copy, with the command it prints
sudo bash intimidator/guest-backups/install.sh harmony
sudo bash intimidator/guest-backups/install.sh spaceengineers   # then see ../space-engineers/README.md
sudo bash intimidator/guest-backups/install.sh check         # last: it is DOWN until every copy exists
sudo systemctl start guest-backup-check.service
sudo journalctl -u guest-backup-check.service -n 5 --no-pager
```

## Restore

Take a copy from the folder above, or an older one from B2 (see Restore in
`../duplicacy/README.md`). Unpack it in a scratch folder first and look at it.

**Pi-hole.** In its web interface: Settings > Teleporter > import. Or in the
container, as root:

```bash
pihole-FTL --teleporter <file>.zip
chown -R pihole:pihole /etc/pihole
systemctl restart pihole-FTL
pihole updateGravity     # downloads the blocklists again
```

The import replaces the settings and lists. It skips `/etc/hosts` and the table
of known devices, although both are in the zip.

**Minecraft.** In the container, as root. Paper downloads its libraries again
on the first start. A new container also needs Java 25 (Temurin); the unit file and `rcon`
are in the tar.

```bash
systemctl stop minecraft
mv /opt/minecraft /opt/minecraft.broken
tar -xpf /mnt/backup/minecraft-<date>.tar -C /
systemctl daemon-reload && systemctl start minecraft
```

**GMod.** In the container, as root. On a new container, first install the
server with steamcmd into `/home/steam/gmod`, as user `steam`. The tar replaces
files but deletes none.

```bash
systemctl stop gmod
tar -xpf /mnt/backup/gmod-<date>.tar -C /
systemctl daemon-reload && systemctl start gmod
```

The server downloads its Workshop addons by itself. If one is gone from the
Workshop, copy its `workshop/<id>*.gma` into `garrysmod/addons`, readable by
user `steam`.

**Space Engineers.** See `../space-engineers/README.md`.
