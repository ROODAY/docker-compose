# Fluxer

Self-hosted Fluxer (Discord-style chat with voice and video) at
`https://fluxer.rooday.com`, defined in [`../fluxer.yaml`](../fluxer.yaml).
Operator docs: <https://docs.fluxer.com/operator/>.

## How it's wired

- **Web, API, gateway:** the public traefik terminates TLS for
  `fluxer.rooday.com` and forwards to `http://fluxer:8080` (Fluxer's proxy
  mode). The DNS record is DNS-only (grey cloud), kept current by
  `cloudflare-ddns` (`${BASE_DOCKER_VOLUME_PATH}/cloudflare-ddns/ddns.config.json`,
  not in git).
- **Voice and video:** 7883/tcp and 7884/udp, straight to the host. Harmony's
  LiveKit (VM 109) keeps the default 7881/7882.
- **Changing public IP:** `fluxer-ip-watch` ([`ip-watch.sh`](ip-watch.sh))
  restarts Fluxer when the public IPv4 changes, because LiveKit only detects
  it at startup.
- **Data:** `${BASE_DOCKER_VOLUME_PATH}/fluxer`, owned by 65532:65532.
  Fluxer writes a consistent archive to `backups/` nightly at 01:00 (keeps 7)
  and before every upgrade (keeps 3). Duplicacy picks them up at 02:00.

## First deploy

1. Create the data folder:
   `sudo install -d -o 65532 -g 65532 /mnt/docker/fluxer`
2. On the router, forward **7883/tcp** and **7884/udp** to intimidator.
3. Deploy, then wait for `docker ps` to show `fluxer` as healthy.
4. Get a setup token and open `https://fluxer.rooday.com` to run the wizard
   and create the admin account:
   `docker compose exec fluxer fluxerd setup-token`
   - The username vs email sign-in choice is **permanent** once the first
     account exists. For email, set up SMTP in the admin panel (Instance
     Config → Email delivery) with the SES credentials, sender
     `fluxer@mail.rooday.com`.
   - Sign-ups start invite-only (Instance Config → Registration Controls).
5. Test a voice call from outside the LAN (e.g. a phone on mobile data).

## Operations

- **Upgrade:** Renovate bumps the date tag. Any release can jump to any newer
  one; Fluxer backs up before migrating. Downgrade only by restore.
- **Manual backup:**
  `docker compose exec -T fluxer fluxerd backup --out - > fluxer-$(date +%F).tar.zst`
- **Restore:** stop the container, then
  `docker run --rm -i -e FLUXER_DOMAIN=fluxer.rooday.com -v /mnt/docker/fluxer:/var/lib/fluxer ghcr.io/fluxerapp/fluxer:<tag> restore - < backup.tar.zst`
  onto the same release or newer.
- **Lost password:** `docker compose exec fluxer fluxerd users reset-link <name>`
  gives a one-hour link (refused on an email instance that sends mail; the
  user resets from the sign-in page instead).
- **Stopping:** never `docker rm -f` or `docker kill` it; PostgreSQL needs its
  130 s to shut down.
