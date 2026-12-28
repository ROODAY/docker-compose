# docker-compose

My docker compose files, organized by server. `plex-edge/` is the Plex
routing shared by the `proxy-*` droplets (latency DNS + relays; see its README).

## Health

Every long-running container has a healthcheck, either from its image or in
compose. The exceptions are a few that have nothing to probe, such as kometa;
a comment in the compose file says so. Three things act on the result:

- **autoheal** (one per host, in `network-infra.yaml` or the proxy's compose
  file) restarts a container labelled `autoheal=true` once it turns
  unhealthy. Docker itself only restarts containers that exit. It reaches
  Docker through `socket-proxy`, which allows only listing and restarting
  containers. Databases are not labelled. Neither are tailscale and gluetun,
  which reconnect on their own. Instead, the containers sharing their network
  namespace (traefik-ts, uptime-kuma, qbittorrent) check that they are still
  in the live namespace. If not, autoheal restarts them back into it.
- **The deploy** fails if a container is still unhealthy after `up`, so a bad
  update alerts. See step 5 in `<host>/systemd/README.md`.
- **`<host>-health.timer`** pushes UP or DOWN, with the names of the bad
  containers, to a Kuma push monitor every 5 minutes. This covers containers
  that Kuma's URL monitors cannot reach: databases, VPN, GPU services.

## Updates

Git is the source of truth. Each host runs a systemd timer every 15 minutes
that fast-forwards to `main` and, when the host's files or config changed,
pulls and runs `docker compose up -d`. Host details live in
`<host>/systemd/README.md`.

[Renovate](https://docs.renovatebot.com/) proposes image updates. It runs as
the Mend GitHub app, configured in `renovate.json`. The Dependency Dashboard
issue lists everything pending and has a checkbox that triggers a run.

**Automerge.** Minor, patch and digest updates on every host are committed
straight to `main` with no PR, and the next timer run deploys them. Patch and
digest updates go out on the next Renovate run, since that is where security
fixes usually land; minor updates wait until the release is 3 days old.

Exceptions, which arrive as PRs instead:

- Apps whose minors run one-way database migrations (immich, forgejo, ghost,
  mysql, actual, tandoor, grampsweb): patch automerges, minor is a PR.
- traefik and tailscale (ingress) never automerge.
- Velvet never automerges: back up its data before merging.
- immich never automerges while `intimidator/immich/ort.py` patches its
  machine-learning image.
- Major versions are always PRs, and Renovate is disabled outright for
  database majors and the immich postgres image.

Images whose registry reports no publish date skip the 3-day wait.

**Urgent update.** There are no security PRs for container images, so this
step is manual:

1. Get the new version onto `main`: merge its PR, tick it in the Dependency
   Dashboard if it is a minor still waiting out the 3 days, or edit the tag
   yourself.
2. Deploy it now instead of waiting for the timer: `bash ./<host>/update-now.sh`.

**Rollback.** `git revert` the update commit and push, then run
`update-now.sh`, which pulls the previous image again (old images are
pruned after each deploy). Some apps
migrate their database on start (ghost, grampsweb, tandoor), and for
those you may also need to restore their data from the nightly Duplicacy
backup.
