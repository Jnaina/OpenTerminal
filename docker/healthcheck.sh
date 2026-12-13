#!/usr/bin/env bash
# Healthy = web UI answers, API answers, and (when the VPN is on) the last WireGuard handshake is recent.
# WireGuard re-handshakes about every 2 minutes while traffic flows; a handshake older than VPN_HANDSHAKE_MAX
# seconds (default 300) means the tunnel is dead, so the container reports unhealthy.
set -u
curl -sf -o /dev/null "http://127.0.0.1:${WEB_PORT:-3000}/" || exit 1
curl -sf -o /dev/null http://127.0.0.1:4000/api/status || exit 1
if [ -e /run/vpn-enabled ]; then
  hs=$(wg show wg0 latest-handshakes 2>/dev/null | awk '{print $2; exit}')
  [ -n "${hs:-}" ] && [ "$hs" -gt 0 ] || exit 1
  [ $(( $(date +%s) - hs )) -le "${VPN_HANDSHAKE_MAX:-300}" ] || exit 1
fi
exit 0
