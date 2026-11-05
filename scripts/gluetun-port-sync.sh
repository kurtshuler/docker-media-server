#!/usr/bin/env bash
# Sync the PIA forwarded port from gluetun into Transmission (and slskd once it exists).
set -euo pipefail
STATE=/home/kurt/docker/appdata/gluetun/last_forwarded_port
P=$(docker exec gluetun cat /tmp/gluetun/forwarded_port 2>/dev/null || true)
[[ "$P" =~ ^[0-9]+$ ]] || { echo "no forwarded port yet"; exit 0; }
LAST=$(cat "$STATE" 2>/dev/null || echo 0)
[[ "$P" == "$LAST" ]] && exit 0
docker exec transmission sh -c "transmission-remote -n \$(cat /run/secrets/transmission_user):\$(cat /run/secrets/transmission_pass) -p $P" >/dev/null
# slskd hook, enable after slskd is deployed (needs an admin API key):
# curl -sS -X PATCH -H "X-API-Key: $(cat /home/kurt/docker/secrets/slskd_api_key)" \
#   -H "Content-Type: application/json" -d "{\"soulseek\":{\"listenPort\":$P}}" \
#   http://localhost:5030/api/v0/options
echo "$P" > "$STATE"
logger -t gluetun-port-sync "forwarded port changed $LAST -> $P"
