#!/usr/bin/env bash
# Checks what engager's containers can and cannot reach. Changes nothing and
# needs no root, only the docker group. Exits 1 if any check fails.
#
#   bash engager/firewall/test.sh            with the firewall on
#   bash engager/firewall/test.sh --before   without it: only what must work
set -uo pipefail

blocked=1
[[ "${1:-}" == "--before" ]] && blocked=0

LAN_IP="$(ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')"
ROUTER="$(ip -4 route show default | awk '{print $3; exit}')"
GATEWAY="$(docker network inspect public -f '{{(index .IPAM.Config 0).Gateway}}')"
ip_on() { docker inspect "$1" -f "{{.NetworkSettings.Networks.$2.IPAddress}}"; }

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
n=0
# check <description> <command...>: all run at once, results print in order.
check() {
  local desc="$1" file
  shift
  file="$out/$(printf '%03d' "$n")"
  n=$((n + 1))
  { if "$@" >/dev/null 2>&1 </dev/null; then echo "ok    $desc"; else echo "FAIL  $desc"; fi >"$file"; } &
}
get() { docker exec "$1" curl -fsS -m 15 -o /dev/null "$2"; }
# Any HTTP answer, a login page or 401 included.
answers() { docker exec "$1" curl -sS -k -m 15 -o /dev/null "$2"; }
# The probe must run and fail to connect; a missing nc is not a pass.
closed() { docker exec "$1" sh -c 'command -v nc >/dev/null && ! nc -z -w 3 "$1" "$2"' _ "$2" "$3"; }
# The same for images without nc: python3 must run and fail to connect.
closed_py() {
  docker exec "$1" python3 -c '
import socket, sys
s = socket.socket(); s.settimeout(3)
sys.exit(0 if s.connect_ex((sys.argv[1], int(sys.argv[2]))) else 1)' "$2" "$3"
}
healthy() {
  local bad
  bad="$(docker ps -a --format '{{.Names}} {{.Status}}' | grep -vE '^(kometa|socket-proxy) Up|^[^ ]+ Up .*\(healthy\)' || true)"
  [[ -z "$bad" ]]
}

check "every container is up and healthy" healthy

# What the public containers need.
check "plex -> internet (DNS and HTTPS)" answers plex https://plex.tv/
check "librespeed -> internet" get librespeed https://www.google.com/generate_204
check "traefik -> Cloudflare API (certificates)" docker exec traefik nc -z -w 5 api.cloudflare.com 443
check "traefik -> plex" docker exec traefik wget -qO /dev/null http://plex:32400/identity
check "traefik -> librespeed" docker exec traefik wget -qO /dev/null http://librespeed/
check "traefik -> ersatztv" docker exec traefik wget -qO /dev/null http://ersatztv:8409/iptv/channels.m3u
check "plex -> ersatztv tuner" get plex http://ersatztv:8409/discover.json
check "plex -> ersatztv guide" get plex http://ersatztv:8409/iptv/xmltv.xml
check "plex -> logos on the public address" get plex "https://ersatztv.engager.rooday.com/iptv/logos/gen?text=test"
check "plex -> itself on the LAN address" get plex "http://$LAN_IP:32400/identity"
check "ersatztv -> plex on the LAN address" docker exec ersatztv python3 -c "import urllib.request as u; u.urlopen('http://$LAN_IP:32400/identity', timeout=15)"
check "ersatztv -> internet" docker exec ersatztv python3 -c "import urllib.request as u; u.urlopen('https://www.google.com/generate_204', timeout=15)"
check "ersatztv -> Pocket ID" docker exec ersatztv python3 -c "import urllib.request as u; u.urlopen('https://id.rooday.com/.well-known/openid-configuration', timeout=15)"
# With the headers traefik-ts sends: Pocket ID refuses any other callback address.
check "ersatztv UI asks for a login" docker exec traefik sh -c 'wget -S -O /dev/null --header "X-Forwarded-Proto: https" --header "X-Forwarded-Host: ersatztv.engager.ts.rooday.com" http://ersatztv:8409/ 2>&1 | grep -q "Location: https://id.rooday.com/"'
check "tautulli -> plex" get tautulli http://plex:32400/identity
check "tautulli -> internet" get tautulli https://www.google.com/generate_204
check "traefik-ts -> ersatztv" docker exec traefik-ts wget -qO /dev/null http://ersatztv:8409/iptv/channels.m3u
check "traefik-ts -> tautulli" docker exec traefik-ts wget -qO /dev/null http://tautulli:8181/status
check "kometa -> plex" docker exec kometa python3 -c "import urllib.request as u; u.urlopen('http://plex:32400/identity', timeout=15)"
check "kometa -> tautulli" docker exec kometa python3 -c "import urllib.request as u; u.urlopen('http://tautulli:8181/status', timeout=15)"
check "PlexAutoLanguages -> plex" docker exec PlexAutoLanguages python3 -c "import urllib.request as u; u.urlopen('http://plex:32400/identity', timeout=15)"

# The private side, which has no rules but shares two containers.
check "sonarr -> qbittorrent" answers sonarr http://gluetun:9091/
check "radarr -> qbittorrent" answers radarr http://gluetun:9091/
check "sonarr -> prowlarr" get sonarr http://prowlarr:9696/ping
check "radarr -> prowlarr" get radarr http://prowlarr:9696/ping
check "prowlarr -> sonarr" get prowlarr http://sonarr:8989/ping
check "prowlarr -> radarr" get prowlarr http://radarr:7878/ping
check "prowlarr -> flaresolverr" get prowlarr http://flaresolverr:8191/health
check "bazarr -> sonarr" get bazarr http://sonarr:8989/ping
check "bazarr -> radarr" get bazarr http://radarr:7878/ping
check "qbittorrent -> internet through the VPN" get qbittorrent https://www.google.com/generate_204
check "tailscale -> this host's SSH" docker exec tailscale nc -z -w 5 "$LAN_IP" 22

# From this host.
check "host -> plex port" curl -fsS -m 15 -o /dev/null http://127.0.0.1:32400/identity
check "host -> traefik port" curl -fsS -m 15 -o /dev/null --resolve "plex.engager.rooday.com:443:$LAN_IP" https://plex.engager.rooday.com/identity

if ((blocked)); then
  for port in 22 111 139 445 3128 8006 8989; do
    for ip in "$GATEWAY" "$LAN_IP"; do
      check "blocked: librespeed -> host $ip:$port" closed librespeed "$ip" "$port"
    done
  done
  check "blocked: traefik -> host SSH" closed traefik "$LAN_IP" 22
  check "blocked: librespeed -> router $ROUTER:80" closed librespeed "$ROUTER" 80
  check "blocked: librespeed -> router $ROUTER:443" closed librespeed "$ROUTER" 443
  check "blocked: librespeed -> sonarr" closed librespeed "$(ip_on sonarr private)" 8989
  check "blocked: librespeed -> flaresolverr" closed librespeed "$(ip_on flaresolverr private)" 8191
  # ip_on fails for the hyphen in tailnet-ui, hence index.
  ts_ui="$(docker inspect tailscale -f '{{(index .NetworkSettings.Networks "tailnet-ui").IPAddress}}')"
  for app in ersatztv tautulli; do
    check "blocked: $app -> host SSH" closed_py "$app" "$LAN_IP" 22
    check "blocked: $app -> Proxmox" closed_py "$app" "$LAN_IP" 8006
    check "blocked: $app -> router $ROUTER:80" closed_py "$app" "$ROUTER" 80
    check "blocked: $app -> sonarr" closed_py "$app" "$(ip_on sonarr private)" 8989
    check "blocked: $app -> flaresolverr" closed_py "$app" "$(ip_on flaresolverr private)" 8191
    check "blocked: $app -> traefik-ts" closed_py "$app" "$ts_ui" 443
  done
fi

wait
cat "$out"/*
fails="$(cat "$out"/* | grep -c '^FAIL')"
echo "== $n checks, $fails failed"
((fails == 0))
