# intimidator deploy

Git is the source of truth. Renovate opens image-update PRs, and this systemd
timer deploys whatever lands on `main` to intimidator.

## What the timer does

Every 15 minutes (up to 2 minutes of jitter):

1. Fast-forwards `/home/rooday/docker-compose` to `origin/main` over anonymous
   HTTPS. Fetch/merge failures are warnings; the current checkout is deployed.
2. Re-syncs the installed units and script from the repo copy when they changed
   (the new version takes effect on the next run).
3. Validates `docker compose config` and fails if any `${VAR}` is unset (Compose
   itself only warns). Values come from `intimidator/.env`.
4. Stops here if nothing changed since the last good deploy: the git tree of
   `intimidator/` and the rendered compose config (which also covers `.env`)
   are hashed and compared with `/var/lib/intimidator-updater/last-deploy`. An
   unchanged run only pushes the Kuma heartbeat, so polling every 15 minutes
   does not pull every image from the registries each time. A deploy that
   failed, or whose image pulls did not all succeed, is retried after 6 hours
   (`RETRY_AFTER`), or sooner on a new commit or a manual run.
5. `docker compose pull`, retried once after 3 minutes (`PULL_RETRY_DELAY`) if
   any pull fails. If the retry fails too, the rest are pulled with
   `--ignore-pull-failures` and the deploy continues. Then one
   `docker compose up -d --remove-orphans` for the whole project, so
   `depends_on`/`restart: true` ordering is honoured. There is deliberately no
   `--wait`: kometa and recyclarr exit by design, so `--wait` would fail every
   run. If that `up` fails, Compose has usually left everything after the
   failing container in Created, so the script retries `docker compose up -d
   <service>` once per service (dependencies included, no `--no-deps`). Healthy
   services come back, and the run still fails, naming the services that
   would not start, including those whose dependency is broken. Pruning is
   skipped on a failed run.
6. Waits 15 s, then fails the run if any container with an `always` or
   `unless-stopped` restart policy is not running (one-shot jobs with
   `restart: "no"` are skipped), so a service that dies right after starting
   alerts instead of reporting a good deploy. It then waits (up to 10 min,
   `HEALTH_TIMEOUT`) while any healthcheck is still `starting`, and fails the
   run if any container is `unhealthy`, or still `starting` at the deadline.
7. Prunes images no container uses (running or stopped), unused networks and
   build cache. Containers are never removed, so one that died keeps its logs
   for debugging. Volumes are kept. Old versions are not kept locally; a
   rollback pulls the previous tag again.

A dirty `intimidator/` checkout — tracked, staged, or untracked files — is
refused (`ERROR: dirty intimidator worktree`), because deploying uncommitted
state defeats git-as-source-of-truth. Dirt elsewhere in the repo (for example
`engager/`) does not block an intimidator deploy. For a deliberate manual run,
set `ALLOW_DIRTY=1`; the timer never sets it.

## When it runs

Every **15 minutes**, at :07, :22, :37 and :52 (`OnCalendar=*:07/15`), plus up
to 2 minutes of jitter, with `Persistent=true` so a missed run catches up after
downtime. Check the next fire with `systemctl list-timers intimidator-update.timer`.

The schedule avoids the top of the hour on purpose: GHCR, which also serves
`lscr.io`, often returns `toomanyrequests` in the first minutes of the hour.

Most runs find nothing new and exit in seconds (step 4). When something
changed, it deploys within about 15 minutes of landing on `main`, at any hour,
so a container can be recreated during the day. To change the cadence, edit
`OnCalendar=` in `intimidator-update.timer` and re-run
`sudo bash ./intimidator/systemd/install.sh`.

## Requirements

- root (the service runs as root)
- Docker Compose v2.20+ (needed for `include:`; also covers the
  `depends_on.restart` field, which needs v2.17+)
- `git`, `flock`, `runuser`, `bash`
- an `.env` at `/home/rooday/docker-compose/intimidator/.env`
- the checkout at `/home/rooday/docker-compose`, owned by `rooday`

## Install

```bash
sudo bash ./intimidator/systemd/install.sh
```

`bash` is used explicitly because the Windows checkout has
`core.filemode=false` and does not record the executable bit; the script does
not rely on it.

It copies `update-containers.sh` to `/usr/local/lib/intimidator-updater/`,
installs the units to `/etc/systemd/system/`, runs `systemctl daemon-reload`,
and enables + starts `intimidator-update.timer` and `intimidator-health.timer`. Running it again is a no-op
when nothing changed.

## Check for a newer installed version

```bash
bash ./intimidator/systemd/install.sh --check
```

Prints `up to date (v<hash>)`, or `update available: ...` and exits 1. The
version is a hash of the installed artefacts, so no hand-maintained version
number can go stale. The deploy service also runs `install.sh --if-changed`
itself, so a newer unit version in the repo is applied automatically.

## Run it now

```bash
bash ./intimidator/update-now.sh
```

This starts `intimidator-update.service`, waits for the oneshot to finish, and
prints the last 20 journal lines. It first creates
`/var/lib/intimidator-updater/force`, so this run deploys (pulls every image)
even when nothing changed, and retries a failed deploy straight away. The manual equivalent:

```bash
sudo systemctl start intimidator-update.service
journalctl -u intimidator-update -f
```

## Updates

Image updates come from Renovate. See [Updates](../../README.md#updates) in
the root README for what automerges and how to push an urgent update.

## Failure email

`intimidator-update.service` has `OnFailure=intimidator-update-notify.service`, which runs
`notify-failure.sh`: it mails the failed run's log (last 80 lines), the number
of running containers, and every container that is not running. Mail goes through
the local postfix, which relays via Amazon SES. Because the timer runs every 15
minutes, a failure that keeps recurring with the same error line (a dirty
worktree, an unset variable) is mailed once, then again only after 6 hours
(`REPEAT_AFTER`).

The addresses are host-local and never committed:

```bash
sudo tee /etc/default/compose-updater >/dev/null <<'EOF'
NOTIFY_FROM="Intimidator Docker Updater <intimidator@mail.rooday.com>"
NOTIFY_TO="Name <you@example.com>"
EOF
```

Without that file the hook logs a line and sends nothing. To send a test email
built from the last run's log: `sudo systemctl start intimidator-update-notify.service`.

## Health report

`intimidator-health.timer` runs `health-report.sh` every 5 minutes. It pushes to a
Kuma push monitor: DOWN, naming them, when a running container is unhealthy or
a container with an `always`/`unless-stopped` policy is not running, on two
runs in a row; UP otherwise. The first run that sees a problem pushes UP with
`first check, DOWN if it persists: ...`, so a blip shorter than 5 minutes
(gluetun reconnecting, say) does not alert. The message also lists what
autoheal restarted since the last run.
While `intimidator-update.service` is running it pushes UP without checking, since
the deploy recreates containers on purpose.

Create a push monitor named `intimidator health` with heartbeat interval 900 s (one
missed run is tolerated) and **retries 0**, and add its URL to
`/etc/default/compose-updater`. Retries must be 0: the script already
debounces, and Kuma 2 replaces a retried (PENDING) push with its own "No
heartbeat in the time window" at its next check, so the alert would lose the
container names. With retries 0, "No heartbeat" means the host or timer
stopped pushing.

```bash
KUMA_HEALTH_PUSH_URL="https://status.rooday.com/api/push/<health token>"
```

Without it the timer logs a line and pushes nothing. Run one report now:
`sudo systemctl start intimidator-health.service`, then
`journalctl -u intimidator-health -n 5`.

## Rollback

Revert the offending commit on `main`, then:

```bash
sudo systemctl start intimidator-update.service
```

A checkout-only rollback does not stick: the next run fast-forwards back to
`main`. The previous image was pruned, so the deploy pulls it again from
the registry.

## Uninstall

```bash
sudo bash ./intimidator/systemd/install.sh --uninstall
```

## Files

| Repo path | Installed path |
|-----------|----------------|
| `intimidator/systemd/update-containers.sh` | `/usr/local/lib/intimidator-updater/update-containers.sh` |
| `intimidator/systemd/intimidator-update.service` | `/etc/systemd/system/intimidator-update.service` |
| `intimidator/systemd/intimidator-update.timer` | `/etc/systemd/system/intimidator-update.timer` |
| `intimidator/systemd/notify-failure.sh` | `/usr/local/lib/intimidator-updater/notify-failure.sh` |
| `intimidator/systemd/intimidator-update-notify.service` | `/etc/systemd/system/intimidator-update-notify.service` |
| `intimidator/systemd/health-report.sh` | `/usr/local/lib/intimidator-updater/health-report.sh` |
| `intimidator/systemd/intimidator-health.service` | `/etc/systemd/system/intimidator-health.service` |
| `intimidator/systemd/intimidator-health.timer` | `/etc/systemd/system/intimidator-health.timer` |
