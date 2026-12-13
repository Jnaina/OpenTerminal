# OpenTerminal all-in-one image: web UI + API in one container, with an optional embedded WireGuard VPN.
#
# Mount your own WireGuard config at /vpn/wg0.conf (any *.conf in /vpn works) and every market-data request the
# API makes leaves through the tunnel. A kill switch blocks all other outbound traffic, so if the tunnel drops the
# data feed stops instead of falling back to your own connection. See docs/DOCKER-VPN.md.
#
#   docker build -f docker/Dockerfile -t openterminal-vpn .

# ---- build the API (Express + TypeScript) ----
FROM node:22-slim AS api-build
WORKDIR /app
COPY server/package.json server/
RUN npm install --prefix server
COPY server/tsconfig.json server/
COPY server/src server/src
RUN npm run build --prefix server && npm prune --omit=dev --prefix server

# ---- build the web UI (Next.js standalone) ----
FROM node:22-slim AS web-build
WORKDIR /app
COPY web/package.json ./
RUN npm install
COPY web/ ./
RUN npm run build

# ---- runtime ----
FROM node:22-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends wireguard-tools iproute2 iptables ca-certificates curl tini \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /opt/openterminal
COPY --from=api-build /app/server/dist ./api/dist
COPY --from=api-build /app/server/node_modules ./api/node_modules
COPY --from=api-build /app/server/package.json ./api/package.json
COPY --from=web-build /app/.next/standalone ./web
COPY --from=web-build /app/.next/static ./web/.next/static
COPY docker/entrypoint.sh docker/vpn-up.sh docker/healthcheck.sh /usr/local/bin/
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/vpn-up.sh /usr/local/bin/healthcheck.sh \
 && mkdir -p /data /vpn

ENV NODE_ENV=production \
    DATA_DIR=/data \
    API_KEY_FILE=/data/.api-key \
    VPN=auto \
    WEB_PORT=3000

VOLUME ["/data"]
EXPOSE 3000
HEALTHCHECK --interval=60s --timeout=10s --start-period=60s --retries=3 CMD ["/usr/local/bin/healthcheck.sh"]
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
