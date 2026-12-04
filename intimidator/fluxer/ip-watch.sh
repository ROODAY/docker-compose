#!/bin/sh
# Restart TARGET_CONTAINER when the host's public IPv4 address changes, so
# LiveKit inside it re-detects the address it advertises to callers.
# The first lookup only records the address. A failed lookup is skipped, and
# a failed restart is retried on the next check.
set -u
target=${TARGET_CONTAINER:?}
interval=${CHECK_INTERVAL:-300}
last=""

while :; do
  ip=$(curl -fsS --max-time 15 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p')
  if [ -z "$ip" ]; then
    echo "$(date -Iseconds) could not look up the public IP; will retry"
  elif [ -z "$last" ]; then
    echo "$(date -Iseconds) public IP is $ip"
    last=$ip
  elif [ "$ip" != "$last" ]; then
    echo "$(date -Iseconds) public IP changed $last -> $ip; restarting $target"
    # No ?t=: Docker then waits the container's own stop_grace_period.
    if curl -fsS --max-time 300 -X POST "http://socket-proxy:2375/containers/$target/restart"; then
      echo "$(date -Iseconds) restarted $target"
      last=$ip
    else
      echo "$(date -Iseconds) restart of $target failed; will retry"
    fi
  fi
  sleep "$interval"
done
