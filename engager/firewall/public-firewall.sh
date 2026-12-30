#!/usr/bin/env bash
# Stops containers on the `public` Docker network from opening connections to
# this host, the LAN, other Docker networks or the tailnet. See README.md.
#
#   sudo bash public-firewall.sh try [minutes]  apply now, undo by itself after 10 min
#   sudo bash public-firewall.sh keep           cancel the undo, apply at every boot
#   sudo bash public-firewall.sh status         show the rules and their counters
#   sudo bash public-firewall.sh uninstall      remove the rules and the boot unit
#
# apply and remove are what the units run.
set -euo pipefail

BRIDGE=br-public # set in network-infra.yaml
FWD=PUBLIC-FWD   # traffic through the host, hooked into Docker's DOCKER-USER
IN=PUBLIC-IN     # traffic to the host itself, hooked into INPUT
SELF=/usr/local/sbin/public-firewall
UNIT=public-firewall
UNDO=public-firewall-undo

PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
ipt() { iptables -w 10 "$@"; }
ip6t() { ip6tables -w 10 "$@"; }

remove() {
  local cmd hook
  for cmd in ipt ip6t; do
    for hook in "DOCKER-USER $FWD" "INPUT $IN"; do
      # shellcheck disable=SC2086
      set -- $hook
      while "$cmd" -D "$1" -i "$BRIDGE" -j "$2" 2>/dev/null; do :; done
      "$cmd" -F "$2" 2>/dev/null || true
      "$cmd" -X "$2" 2>/dev/null || true
    done
  done
}

apply() {
  remove
  # Docker keeps an existing DOCKER-USER chain and its rules, so creating it
  # first lets this run before Docker starts.
  ipt -N DOCKER-USER 2>/dev/null || true

  ipt -N "$FWD"
  # Replies, so the LAN can still open Plex and friends.
  ipt -A "$FWD" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  # Public containers to each other.
  ipt -A "$FWD" -o "$BRIDGE" -j RETURN
  local net
  for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16; do
    ipt -A "$FWD" -d "$net" -j REJECT
  done

  ipt -N "$IN"
  ipt -A "$IN" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  # Already open to the internet, and Plex advertises the LAN address.
  ipt -A "$IN" -p tcp -m multiport --dports 80,443,32400 -j RETURN
  ipt -A "$IN" -j REJECT

  # The network has no IPv6, but the host's link-local address answers on it.
  ip6t -N "$IN"
  ip6t -A "$IN" -j REJECT
  ip6t -I INPUT 1 -i "$BRIDGE" -j "$IN"

  ipt -I DOCKER-USER 1 -i "$BRIDGE" -j "$FWD"
  ipt -I INPUT 1 -i "$BRIDGE" -j "$IN"
}

status() {
  ipt -nvL INPUT
  ipt -nvL DOCKER-USER
  ipt -nvL "$FWD" 2>/dev/null || echo "$FWD: not loaded"
  ipt -nvL "$IN" 2>/dev/null || echo "$IN: not loaded"
  systemctl is-enabled "$UNIT.service" 2>/dev/null || echo "$UNIT.service: not installed"
  systemctl list-timers "$UNDO.timer" --no-pager 2>/dev/null || true
}

cancel_undo() {
  systemctl stop "$UNDO.timer" "$UNDO.service" 2>/dev/null || true
  systemctl reset-failed "$UNDO.service" 2>/dev/null || true
}

[[ "$(id -u)" -eq 0 ]] || die "run with sudo"

case "${1:-}" in
  apply) apply ;;
  remove) remove ;;
  status) status ;;
  try)
    minutes="${2:-10}"
    [[ "$minutes" =~ ^[1-9][0-9]*$ ]] || die "minutes must be a whole number"
    ip link show "$BRIDGE" >/dev/null 2>&1 \
      || die "no $BRIDGE bridge; deploy the compose change that names it first"
    echo "== rules before"
    iptables-save
    [[ "${BASH_SOURCE[0]}" -ef "$SELF" ]] || install -m 755 "${BASH_SOURCE[0]}" "$SELF"
    cancel_undo
    # Rules from an earlier try must not outlive it if scheduling fails here.
    remove
    # Scheduled before the rules load, so a mistake in them cannot stop it.
    # AccuracySec: timers may otherwise fire up to a minute late.
    systemd-run --quiet --collect --unit="$UNDO" --on-active="${minutes}min" \
      --timer-property=AccuracySec=1s "$SELF" remove
    apply
    echo "== applied; removed again in $minutes min unless you run: sudo public-firewall keep"
    ;;
  keep)
    [[ -x "$SELF" ]] || die "run try first"
    cat >"/etc/systemd/system/$UNIT.service" <<UNIT_EOF
[Unit]
Description=Keep public containers off the host and the LAN
# Ordering only: Docker still starts if this fails.
Before=docker.service
After=pve-firewall.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$SELF apply
ExecStop=$SELF remove

[Install]
WantedBy=multi-user.target
UNIT_EOF
    systemctl daemon-reload
    systemctl enable "$UNIT.service"
    systemctl restart "$UNIT.service"
    # Last, so a failure above still leaves the undo in place.
    cancel_undo
    echo "== kept; applied at every boot"
    ;;
  uninstall)
    cancel_undo
    systemctl disable --now "$UNIT.service" 2>/dev/null || true
    rm -f "/etc/systemd/system/$UNIT.service"
    systemctl daemon-reload
    remove
    rm -f "$SELF"
    echo "== removed"
    ;;
  *) die "usage: $0 try [minutes] | keep | status | uninstall" ;;
esac
