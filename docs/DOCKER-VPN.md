# OpenTerminal in one Docker container, with a built-in VPN

This fork packages OpenTerminal (web UI + API) as **one Docker image** with an **embedded WireGuard client**. You
supply your own VPN config; every market-data request the API makes then leaves through the tunnel instead of your
own internet connection.

The image is published on GitHub's container registry, so there is nothing to build:
**`ghcr.io/jnaina/openterminal-vpn`** (tags: `1.0.0`, `latest`). Images: <https://github.com/Jnaina/OpenTerminal/pkgs/container/openterminal-vpn>

Why: OpenTerminal polls free public endpoints (Nasdaq, Yahoo, TradingView, CoinGecko, Binance, FRED, …) as often as
every second while a tab is open. Run from home, that traffic can get your home IP throttled or blocked by those
sites. Through a VPN, any throttling lands on the VPN address instead, and you can switch servers at will.

## Quick start

With Docker Compose (just the compose file, no need to clone the repo):

```bash
mkdir openterminal && cd openterminal
curl -fsSLO https://raw.githubusercontent.com/Jnaina/OpenTerminal/vpn-image/docker-compose.vpn.yml
mkdir vpn && cp ~/Downloads/my-provider.conf vpn/wg0.conf    # your WireGuard config
docker compose -f docker-compose.vpn.yml up -d
docker logs openterminal | grep "tunnel up"                  # shows the VPN's public IP
```

Then open <http://localhost:3000>.

Without Compose:

```bash
mkdir -p vpn && cp ~/Downloads/my-provider.conf vpn/wg0.conf
docker run -d --name openterminal --cap-add NET_ADMIN \
  --sysctl net.ipv6.conf.all.disable_ipv6=1 --sysctl net.ipv4.conf.all.rp_filter=2 \
  -e VPN=required -v "$PWD/vpn:/vpn:ro" -v openterminal-data:/data \
  -p 127.0.0.1:3000:3000 --restart unless-stopped ghcr.io/jnaina/openterminal-vpn:1.0.0
```

### Updating

Pin a version (`:1.0.0`) for stability, or use `:latest` to follow new releases:

```bash
docker compose -f docker-compose.vpn.yml pull && docker compose -f docker-compose.vpn.yml up -d
```

Your portfolio and generated API key live in the `openterminal-data` volume and survive updates.

### Building from source instead

```bash
git clone https://github.com/Jnaina/OpenTerminal.git && cd OpenTerminal && git checkout vpn-image
docker build -f docker/Dockerfile -t openterminal-vpn .
```

Then use `openterminal-vpn` as the image name, or in `docker-compose.vpn.yml` swap the `image:` line for the
commented `build:` block and run `docker compose -f docker-compose.vpn.yml up -d --build`.

## The VPN config

Any standard WireGuard (`wg-quick`) config works: ProtonVPN, Mullvad, IVPN, AirVPN, Windscribe, or your own server.
Download it from your provider for the location you want the traffic to come from (for US market data, a US
server is a good choice), and put it in `./vpn/` as `wg0.conf` (the first `*.conf` there is used; `VPN_CONFIG` can
point to a specific file).

- IPv4 is tunnelled. IPv6 is disabled inside the container, so it cannot leak around the tunnel.
- The config's `DNS =` server is used (through the tunnel). Without one, `VPN_DNS` (default `1.1.1.1`) is used,
  also through the tunnel.
- A config without `PersistentKeepalive` gets 25 s, so an idle tunnel stays up.
- Use a separate key/config for this container. Most providers do not allow the same key on two connections.
- Keep the config private: it contains your WireGuard private key. Mount it read-only (`:ro`).

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `VPN` | `auto` | `auto`: use the tunnel if a config is mounted. `required`: refuse to start without a working tunnel. `off`: never use it |
| `VPN_CONFIG` | first `/vpn/*.conf` | Path of the config inside the container |
| `VPN_DNS` | `1.1.1.1` | DNS server if the config has none (queried through the tunnel) |
| `VPN_MTU` | `1420` | Tunnel MTU |
| `VPN_HANDSHAKE_MAX` | `300` | Seconds without a WireGuard handshake before the tunnel counts as dead and the container restarts |
| `VPN_LOCAL_NETWORKS` | — | Space-separated networks the container may still reach directly (rarely needed) |
| `WEB_PORT` | `3000` | Port of the web UI inside the container |
| `WEB_ORIGIN` | `http://localhost:3000` | The address you open the UI on |
| `API_KEY` | generated | Shared secret between UI and API; generated into `/data/.api-key` if unset |
| `SEC_EDGAR_CONTACT` | `OpenTerminal self-hosted` | SEC asks automated clients to name a contact (`Name email`) |
| `ANTHROPIC_API_KEY` | — | Enables the optional AI assistant |

Required container options: `--cap-add NET_ADMIN` (create the tunnel and firewall) and the two sysctls shown above.
The host kernel needs WireGuard support (built into Linux 5.6+; Docker Desktop on macOS/Windows includes it).

## How it works

```
browser ──► :3000 web UI (Next.js) ──► 127.0.0.1:4000 API (Express) ──► wg0 ──► VPN server ──► Nasdaq, Yahoo, …
                                                          │
                                         kill switch: no other way out
```

- Inside the container the API listens on localhost only; only the web UI port is published.
- `docker/vpn-up.sh` creates `wg0`, routes all traffic through it (except the VPN server itself), and sets the
  firewall's OUTPUT policy to DROP: new outbound connections may only leave through `wg0`. Replies to people using
  the web UI go back the way they came (connection marking), so the published port keeps working.
- If the tunnel cannot come up, the container exits instead of running unprotected (with `VPN=required`, or `auto`
  when a config is present). A watchdog restarts the container when the last handshake is older than
  `VPN_HANDSHAKE_MAX`; the `HEALTHCHECK` reports the same.
- Live TV in the UI and the TradingView chart widgets load in **your browser**, not through the container's VPN.

## Checking it

```bash
docker logs openterminal | grep vpn                          # "tunnel up … public IP x.x.x.x"
docker exec openterminal curl -s https://ipinfo.io/json      # should show the VPN's location
docker exec openterminal wg show                             # latest handshake, transfer counters
docker inspect -f '{{.State.Health.Status}}' openterminal    # healthy / unhealthy
```

## Security notes

- The web UI has no login: anyone who can reach the port has full access, including the portfolio. Publish it on
  `127.0.0.1`, a private network or Tailscale, not the open internet.
- Prices come from public, unofficial endpoints: treat them as delayed/indicative. Their terms are the providers';
  a VPN changes where requests come from, not what you are allowed to do with the data.
