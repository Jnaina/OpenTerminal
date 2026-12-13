#!/usr/bin/env bash
# Bring up the embedded WireGuard tunnel from the user's config and install the kill switch.
#
# - Reads the first *.conf in /vpn (or $VPN_CONFIG). Standard wg-quick format, e.g. a ProtonVPN, Mullvad, IVPN,
#   AirVPN or self-hosted WireGuard config. IPv4 is tunnelled; IPv6 is blocked inside the container.
# - Routes: all traffic -> wg0, except the VPN server itself (via the original gateway) and replies to connections
#   that came IN on the container's own interface (so the web UI stays reachable on the published port).
# - Kill switch (iptables OUTPUT policy DROP): new outbound connections may only leave through wg0.
# - DNS: the config's DNS server (reached through the tunnel), else $VPN_DNS (default 1.1.1.1, also via the tunnel).
set -euo pipefail
log() { echo "[vpn] $*"; }

CONF="${VPN_CONFIG:-}"
[ -n "$CONF" ] || CONF=$(ls /vpn/*.conf 2>/dev/null | head -1 || true)
[ -n "$CONF" ] && [ -r "$CONF" ] || { log "no WireGuard config found in /vpn"; exit 3; }
log "using $(basename "$CONF")"

# Parse the bits wg(8) does not understand (wg-quick extensions).
ADDR=$(awk -F= 'tolower($1)~/^ *address *$/{print $2}' "$CONF" | tr ',' '\n' | tr -d ' ' | grep -E '^[0-9.]+/[0-9]+$' | head -1 || true)
DNS=$(awk -F= 'tolower($1)~/^ *dns *$/{print $2}' "$CONF" | tr ',' '\n' | tr -d ' ' | grep -E '^[0-9.]+$' | head -1 || true)
ENDPOINT=$(awk -F= 'tolower($1)~/^ *endpoint *$/{print $2}' "$CONF" | tr -d ' ' | head -1 || true)
EP_HOST=${ENDPOINT%:*}; EP_PORT=${ENDPOINT##*:}
[ -n "$ADDR" ] || { log "config has no IPv4 Address"; exit 3; }
[ -n "$EP_HOST" ] && [ -n "$EP_PORT" ] || { log "config has no Endpoint"; exit 3; }
if ! [[ $EP_HOST =~ ^[0-9.]+$ ]]; then        # hostname endpoint: resolve once, before the kill switch is up
  EP_IP=$(getent ahostsv4 "$EP_HOST" | awk '{print $1; exit}')
  [ -n "$EP_IP" ] || { log "cannot resolve endpoint $EP_HOST"; exit 3; }
else
  EP_IP=$EP_HOST
fi

DEV=$(ip -4 route show default | awk '{print $5; exit}')
GW=$(ip -4 route show default | awk '{print $3; exit}')
[ -n "$DEV" ] && [ -n "$GW" ] || { log "no default route in the container"; exit 3; }

# Strip wg-quick-only keys and IPv6 peers routes so `wg setconf` accepts the file.
TMP=$(mktemp)
grep -viE '^ *(address|dns|mtu|table|preup|postup|predown|postdown|saveconfig) *=' "$CONF" \
  | sed -E 's/^( *AllowedIPs *= *).*/\10.0.0.0\/0/I' > "$TMP"

ip link del wg0 2>/dev/null || true
if ! ip link add wg0 type wireguard 2>/dev/null; then
  log "the host kernel has no WireGuard support (needs Linux 5.6+ or the wireguard module)"; rm -f "$TMP"; exit 4
fi
wg setconf wg0 "$TMP"; rm -f "$TMP"
ip -4 address add "$ADDR" dev wg0
#   keep the tunnel alive while idle, so the handshake watchdog never mistakes "quiet" for "dead"
for peer in $(wg show wg0 peers); do
  ka=$(wg show wg0 persistent-keepalive | awk -v p="$peer" '$1==p{print $2}')
  [ "$ka" = off ] && wg set wg0 peer "$peer" persistent-keepalive 25
done
ip link set mtu "${VPN_MTU:-1420}" up dev wg0

# Routing.
ip route add "$EP_IP/32" via "$GW" dev "$DEV"
ip route replace default dev wg0
#   fallback default (metric 1000) so replies to web-UI clients still route while the tunnel is down; the kill
#   switch below only lets marked replies through it, never new outbound connections
ip route add default via "$GW" dev "$DEV" metric 1000
#   replies to inbound connections (the published web port) go back the way they came
ip route replace default via "$GW" dev "$DEV" table 100
ip rule add fwmark 0x1 table 100 priority 100 2>/dev/null || true
iptables -t mangle -A PREROUTING -i "$DEV" -m conntrack --ctstate NEW -j CONNMARK --set-mark 0x1
iptables -t mangle -A OUTPUT -m connmark --mark 0x1 -j CONNMARK --restore-mark

# Kill switch.
iptables -P OUTPUT DROP
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -o wg0 -j ACCEPT
iptables -A OUTPUT -o "$DEV" -d "$EP_IP" -p udp --dport "$EP_PORT" -j ACCEPT
iptables -A OUTPUT -o "$DEV" -m mark --mark 0x1 -j ACCEPT          # replies to web-UI clients only
for net in ${VPN_LOCAL_NETWORKS:-}; do                              # optional extra local destinations
  iptables -A OUTPUT -o "$DEV" -d "$net" -j ACCEPT
  ip route replace "$net" via "$GW" dev "$DEV"
done
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -P OUTPUT DROP 2>/dev/null || true
  ip6tables -A OUTPUT -o lo -j ACCEPT 2>/dev/null || true
fi

# DNS through the tunnel (Docker's embedded resolver would leak queries out of the host's own connection).
echo "nameserver ${DNS:-${VPN_DNS:-1.1.1.1}}" > /etc/resolv.conf

# Wait for the first handshake.
for i in $(seq 1 20); do
  hs=$(wg show wg0 latest-handshakes | awk '{print $2; exit}')
  [ "${hs:-0}" -gt 0 ] && break
  sleep 1
done
hs=$(wg show wg0 latest-handshakes | awk '{print $2; exit}')
[ "${hs:-0}" -gt 0 ] || { log "no handshake with $EP_IP:$EP_PORT after 20 s (wrong key or server down?)"; exit 5; }
IP=$(curl -s --max-time 10 https://ipinfo.io/ip || true)
log "tunnel up: wg0 $ADDR via $EP_IP:$EP_PORT, public IP ${IP:-unknown}"
