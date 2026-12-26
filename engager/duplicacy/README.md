# engager backup

Duplicacy backs up the whole host (repository root `/`) to Backblaze B2 as
the storage named `backblaze`. `engager-backup.timer` runs duplicacy-util
(backup, prune, check) daily at 02:00 host time plus up to 30 minutes of
jitter, clear of the deploy timer at 04:30. duplicacy-util emails only when a run is skipped or fails.

`/usr/local/bin/duplicacy-util` is the build from the
[ROODAY/duplicacy-util](https://github.com/ROODAY/duplicacy-util) fork
(`-version` prints `<dev>`); upstream's binary sends mail that Amazon SES
rejects.

## Snapshots

Databases copied while they are being written to can be corrupt when restored.
So the backup reads `/mnt/plex`, `/home`, `/root`, `/srv`, `/opt` and `/var` from
snapshots, which restore like a disk after a power cut: SQLite recovers from
that by itself.
`snapshots.conf` lists the volumes. `/etc` and `/usr/local` are read live.

1. Duplicacy's `pre-backup` script (`backup-snapshot start`) makes the LVM
   snapshots and mounts them over the normal paths, in a mount namespace
   that only the backup unit sees. Paths in the backup stay the same, and
   nothing is stored twice.
2. `post-backup` (`backup-snapshot stop`) deletes them, before prune and check.

No snapshot is kept. Leftovers are also deleted when the unit ends for any
reason, at boot, and before the next run. Only snapshots with this job's own
name are touched (`duplicacy-nightly-*`).

If a snapshot can't be made, there is **no backup** that night: duplicacy-util
emails, and Uptime Kuma gets no ping. It also refuses when a thin pool is over
80% full (data or metadata) or the volume group is short of space, and stops a
running backup when a pool passes 90%. The reason is in
`/etc/duplicacy-util/log/engager.log`, or the journal for the 90% stop.

`sudo duplicacy backup` by hand is refused, because it would run outside the
unit. Start the service instead.

## Files
## Files

| Repo path | Host path | Installed by |
|-----------|-----------|--------------|
| `engager/duplicacy/filters` | `/.duplicacy/filters` | `install.sh` |
| `engager/duplicacy/backup-snapshot` | `/usr/local/sbin/backup-snapshot` | `install.sh` |
| `engager/duplicacy/snapshots.conf` | `/etc/backup-snapshot.conf` | `install.sh` |
| `engager/duplicacy/engager.yaml` | `/etc/duplicacy-util/engager.yaml` | `install.sh` |
| `engager/duplicacy/duplicacy-util.yaml.example` | `/etc/duplicacy-util/duplicacy-util.yaml` | you (SES SMTP credentials) |

Host-local, never committed: `/.duplicacy/preferences` (B2 key and storage
password), `/etc/duplicacy-util/duplicacy-util.yaml`, and
`BACKUP_PUSH_URL` in `/etc/default/compose-updater`.

## Install

Needs Duplicacy and the duplicacy-util fork in `/usr/local/bin`, an
initialised `/.duplicacy`, and `/etc/duplicacy-util/duplicacy-util.yaml`.
Put the Kuma push URL in `/etc/default/compose-updater`:

```
BACKUP_PUSH_URL="https://status.rooday.com/api/push/<push-token>"
```

```bash
sudo bash engager/duplicacy/install.sh
```

Re-run `install.sh` after changing anything in this folder; a merge alone
installs nothing. The push
goes to the **engager backup** monitor in Uptime Kuma, only after a successful run.

## Run it now

```bash
sudo systemctl start engager-backup.service     # blocks until the run finishes
sudo journalctl -u engager-backup.service -n 20 --no-pager
systemctl list-timers engager-backup.timer
```

## Restore

Restore to an empty scratch folder first, never over live data. As root:

```bash
mkdir -p /var/tmp/restore && cd /var/tmp/restore
grep '"id"\|"storage"' /.duplicacy/preferences     # snapshot id and storage URL
duplicacy init -e <snapshot-id> <storage-url>       # asks for the B2 key and password
duplicacy list                                      # pick a revision
duplicacy restore -r <revision> -- '+home/rooday/docker-compose/engager/data/sonarr/*' '+home/' '+home/rooday/' '+home/rooday/docker-compose/' '+home/rooday/docker-compose/engager/' '+home/rooday/docker-compose/engager/data/' '-*'
```

Keep each database's files together: SQLite's `-wal` file belongs to its
`.db`. Check it with `sqlite3 <file> 'PRAGMA integrity_check;'`. Then stop
the app, move its live folder aside, and move the restored one into place.
Delete the scratch folder afterwards.
