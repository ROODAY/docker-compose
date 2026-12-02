#!/usr/bin/env bash
# Push this host's container health to its Uptime Kuma push monitor. Started
# every 5 minutes by the host's -health.timer.
#
# DOWN, naming them, when a container is unhealthy or a container that should
# stay up (restart policy always/unless-stopped) is not running on two runs in
# a row; UP otherwise (with a note on the first run that sees it).
# The message also names containers autoheal restarted since the last run, so
# a flapping container shows in the monitor's history even while it is UP. A
# host or timer that stops pushing goes DOWN on its own, once the monitor's
# heartbeat interval passes.
#
# The push URL is host-local, in /etc/default/compose-updater:
#   KUMA_HEALTH_PUSH_URL="https://status.rooday.com/api/push/<health token>"
#
# usage: health-report.sh <deploy unit>
#   While the deploy unit is running, containers are being recreated on
#   purpose, so the run pushes UP with a note instead of a false DOWN.
set -euo pipefail

DEPLOY_UNIT="${1:?usage: health-report.sh <deploy unit>}"
CONFIG="${NOTIFY_CONFIG:-/etc/default/compose-updater}"
STATE_FILE="${STATE_DIRECTORY:-/tmp}/last-run"
PROBLEMS_FILE="${STATE_DIRECTORY:-/tmp}/last-problems"

log() { printf '%s\n' "$*" >&2; }

if [[ -r "$CONFIG" ]]; then
  # shellcheck source=/dev/null
  . "$CONFIG"
fi
if [[ -z "${KUMA_HEALTH_PUSH_URL:-}" ]]; then
  log "KUMA_HEALTH_PUSH_URL is unset in $CONFIG; not reporting"
  exit 0
fi

push() {
  curl -fsS --max-time 20 --retry 3 --retry-delay 5 --retry-connrefused -G "$KUMA_HEALTH_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=$2" >/dev/null
}

# A running oneshot is "activating", not "active".
if [[ "$(systemctl show -p ActiveState --value "$DEPLOY_UNIT" 2>/dev/null)" == activating ]]; then
  push up "deploy in progress; not checked"
  exit 0
fi

now="$(date +%s)"
since="$(cat "$STATE_FILE" 2>/dev/null || echo $((now - 300)))"

unhealthy=()
stopped=()
running=0
while read -r name policy status health; do
  name="${name#/}"
  if [[ "$status" == running ]]; then
    running=$((running + 1))
    # Only running ones: a stopped container keeps its last health status.
    if [[ "$health" == unhealthy ]]; then unhealthy+=("$name"); fi
  fi
  case "$policy" in
    always|unless-stopped) [[ "$status" == running ]] || stopped+=("$name ($status)") ;;
  esac
done < <(docker ps -aq | xargs -r docker inspect -f \
  '{{.Name}} {{.HostConfig.RestartPolicy.Name}} {{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}')

# What autoheal restarted since the last run, from its log. Not `docker
# events`: the daemon keeps only the last 256 events, and healthcheck execs
# alone fill that in under a minute.
healed=()
while read -r name; do
  if [[ -n "$name" ]]; then healed+=("$name"); fi
done < <(docker logs --since "$since" --until "$now" autoheal 2>&1 \
  | sed -n 's|.*Container /\([^ ]*\) (.*found to be unhealthy.*|\1|p' | sort -u)

parts=()
((${#unhealthy[@]} == 0)) || parts+=("unhealthy: ${unhealthy[*]}")
((${#stopped[@]} == 0)) || parts+=("not running: ${stopped[*]}")
((${#healed[@]} == 0)) || parts+=("restarted by autoheal: ${healed[*]}")

# A problem goes DOWN only when the previous run saw the same container too,
# so a blip shorter than one interval (gluetun reconnecting) stays UP with a
# note. The debounce is here rather than in the monitor's retries: Kuma 2
# replaces a non-UP push with its own "No heartbeat in the time window" at the
# next check, so a retried DOWN would alert without saying why.
problems=()
for p in "${unhealthy[@]}" "${stopped[@]}"; do problems+=("${p%% *}"); done
seen_before=0
for p in "${problems[@]}"; do
  if grep -qxF -- "$p" "$PROBLEMS_FILE" 2>/dev/null; then seen_before=1; fi
done
printf '%s\n' "${problems[@]}" >"$PROBLEMS_FILE"

status=up
msg="ok: $running running"
if ((${#parts[@]})); then
  msg="${parts[0]}"
  for part in "${parts[@]:1}"; do msg+="; $part"; done
fi
if ((${#problems[@]})); then
  if ((seen_before)); then
    status=down
  else
    msg="first check, DOWN if it persists: $msg"
  fi
fi

log "$status: $msg"
push "$status" "$msg"
# Only after a successful push, so a failed push is covered by the next run.
printf '%s\n' "$now" >"$STATE_FILE"
