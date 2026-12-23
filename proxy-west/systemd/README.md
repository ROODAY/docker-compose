# proxy-west deploy

Same design as `intimidator/systemd` (read that README for the details): git
is the source of truth, Renovate opens image-update PRs, and this timer
deploys whatever lands on `main`.

Differences on the droplets:

- **Schedule:** checks every 15 minutes (:07, :22, :37, :52) and skips the
  deploy when nothing changed (see "What the timer does" in `intimidator/systemd/README.md`). The
  key covers `proxy-west/` and `plex-edge/`. A new state is held for an hour
  after this host first sees it (`DEPLOY_MIN_AGE`, default 3600 s) while
  proxy-east deploys it at once, so the two proxies, which monitor each other,
  never redeploy at the same time. `update-now.sh` skips the hold.
- **Alerts:** there is no MTA, so failures go to Uptime Kuma, not email.
  A failed run marks a push monitor DOWN with the error line; a good run
  pushes UP. Set the push monitor's heartbeat interval to ~25h so a timer
  that stops firing alerts too.
- **Health:** `proxy-west-health.timer` pushes container health every 5 minutes
  to a third push monitor (`KUMA_HEALTH_PUSH_URL`, heartbeat interval 900 s,
  retries 0).
  See "Health report" in `intimidator/systemd/README.md`.

## Install

```bash
sudo tee /etc/default/compose-updater >/dev/null <<'EOF'
KUMA_PUSH_URL="https://status.rooday.com/api/push/<deploy token>"
BACKUP_PUSH_URL="https://status.rooday.com/api/push/<backup token>"
KUMA_HEALTH_PUSH_URL="https://status.rooday.com/api/push/<health token>"
EOF
sudo chmod 600 /etc/default/compose-updater
sudo bash ./proxy-west/systemd/install.sh
bash ./proxy-west/update-now.sh      # one run now, prints the journal
```

`BACKUP_PUSH_URL` is used by the Duplicacy backup unit (`duplicacy/install.sh`).
Test the failure path: `sudo systemctl start proxy-west-update-notify.service`.

## Editing on the droplet

A dirty `proxy-west/` or `plex-edge/` checkout is refused
(`ERROR: dirty proxy-west or plex-edge worktree`).
Commit and push from the droplet (or anywhere) and the next run deploys it.

Uninstall: `sudo bash ./proxy-west/systemd/install.sh --uninstall`.
