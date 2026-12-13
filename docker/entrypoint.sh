#!/usr/bin/env bash
# OpenTerminal all-in-one entrypoint: (optional) VPN, then the API on localhost, then the web UI.
#   VPN=auto      use the tunnel if a config is mounted in /vpn, otherwise run without (default)
#   VPN=required  refuse to start without a working tunnel (recommended once you rely on it)
#   VPN=off       never start the tunnel
set -euo pipefail
log() { echo "[openterminal] $*"; }

case "${VPN:-auto}" in
  off) log "VPN disabled (VPN=off): market data uses this host's own connection" ;;
  auto|required)
    if ls /vpn/*.conf >/dev/null 2>&1 || [ -n "${VPN_CONFIG:-}" ]; then
      /usr/local/bin/vpn-up.sh || { log "VPN failed to start - exiting (restart policy will retry)"; exit 1; }
      touch /run/vpn-enabled
    elif [ "${VPN:-auto}" = required ]; then
      log "VPN=required but no WireGuard config in /vpn - exiting"; exit 1
    else
      log "no VPN config in /vpn: market data uses this host's own connection"
    fi ;;
  *) log "unknown VPN=$VPN (use auto, required or off)"; exit 1 ;;
esac

# API: localhost only inside the container; the web UI is the only thing exposed.
export API_HOST=127.0.0.1 API_PORT=4000
export WEB_ORIGIN="${WEB_ORIGIN:-http://localhost:${WEB_PORT}}"
export SEC_EDGAR_CONTACT="${SEC_EDGAR_CONTACT:-OpenTerminal self-hosted}"
(cd /opt/openterminal/api && exec node dist/index.js) &
API_PID=$!
for i in $(seq 1 30); do
  curl -sf http://127.0.0.1:4000/api/status >/dev/null && break
  kill -0 $API_PID 2>/dev/null || { log "API exited during start-up"; exit 1; }
  sleep 1
done

# Web UI.
export API_URL=http://127.0.0.1:4000 HOSTNAME=0.0.0.0 PORT="${WEB_PORT}"
(cd /opt/openterminal/web && exec node server.js) &
WEB_PID=$!
log "web UI on port ${WEB_PORT}"

# VPN watchdog: if the last handshake is older than VPN_HANDSHAKE_MAX seconds (default 300), the tunnel is dead -
# exit so the restart policy reconnects. (Docker's HEALTHCHECK only reports; it never restarts a container.)
WATCH_PID=
if [ -e /run/vpn-enabled ]; then
  ( while sleep 60; do
      hs=$(wg show wg0 latest-handshakes 2>/dev/null | awk '{print $2; exit}')
      if [ -z "${hs:-}" ] || [ "$hs" -eq 0 ] || [ $(( $(date +%s) - hs )) -gt "${VPN_HANDSHAKE_MAX:-300}" ]; then
        log "VPN handshake is stale - restarting"; exit 1
      fi
    done ) &
  WATCH_PID=$!
fi

# If any of them stops, stop the container so the restart policy brings everything back cleanly.
trap 'kill $API_PID $WEB_PID $WATCH_PID 2>/dev/null; exit 0' TERM INT
wait -n $API_PID $WEB_PID $WATCH_PID
log "a process exited - stopping"
kill $API_PID $WEB_PID $WATCH_PID 2>/dev/null || true
exit 1
