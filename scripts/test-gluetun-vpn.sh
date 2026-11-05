#!/usr/bin/env bash
# Check that containers are really routed through gluetun. Read-only: it changes nothing.
#
#   scripts/test-gluetun-vpn.sh                       # tests transmission
#   scripts/test-gluetun-vpn.sh transmission shelfmark
#
# Exit code is the number of failed checks, so 0 means everything passed.
set -uo pipefail

FAILS=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); }
info() { printf '  info  %s\n' "$1"; }

# Print the public IP, or nothing on failure. VPN IPs are shared and often rate limited,
# so try several services and accept only a reply that looks like an IP address.
FETCH_IP='for u in https://ipinfo.io/ip https://api.ipify.org https://icanhazip.com; do
  r=$(curl -fs -m 10 "$u" 2>/dev/null || wget -qO- -T 10 "$u" 2>/dev/null)
  case "$r" in ""|*[!0-9a-fA-F:.]*) ;; *) echo "$r"; exit 0 ;; esac
done
exit 1'
ip_from() { docker exec "$1" sh -c "$FETCH_IP" 2>/dev/null; }

CONTAINERS=("$@")
[[ ${#CONTAINERS[@]} -eq 0 ]] && CONTAINERS=(transmission)

echo "gluetun"
GLUETUN_ID=$(docker inspect gluetun --format '{{.Id}}' 2>/dev/null)
HEALTH=$(docker inspect gluetun --format '{{.State.Health.Status}}' 2>/dev/null)
[[ $HEALTH == healthy ]] && pass "container is healthy" || fail "container health is '${HEALTH:-missing}'"

if [[ $(docker exec gluetun iptables -S OUTPUT 2>/dev/null) == *"-P OUTPUT DROP"* ]]; then
  pass "kill switch active (firewall drops outbound traffic by default)"
else
  fail "kill switch not confirmed (OUTPUT policy is not DROP)"
fi

HOST_IP=$(sh -c "$FETCH_IP" 2>/dev/null)
VPN_IP=$(ip_from gluetun)
if [[ -z $VPN_IP ]]; then
  fail "gluetun has no internet access"
elif [[ -z $HOST_IP ]]; then
  fail "could not read the host's public IP, so the VPN IP can't be compared"
elif [[ $VPN_IP == "$HOST_IP" ]]; then
  fail "VPN IP matches the host's public IP ($HOST_IP)"
else
  pass "VPN IP differs from the host's public IP"
  LOCATION=$(docker exec gluetun wget -qO- -T 15 https://ipinfo.io/json 2>/dev/null \
    | awk -F'"' '/"(city|country|org)"/ {printf "%s  ", $4}')
  info "exit: $VPN_IP  ${LOCATION:-(location lookup unavailable)}"
fi

for NAME in "${CONTAINERS[@]}"; do
  echo "$NAME"
  MODE=$(docker inspect "$NAME" --format '{{.HostConfig.NetworkMode}}' 2>/dev/null)
  if [[ -z $MODE ]]; then
    fail "container not found"
    continue
  fi
  [[ $MODE == "container:$GLUETUN_ID" ]] \
    && pass "uses the current gluetun network" \
    || fail "not on the current gluetun network (network mode: ${MODE:0:30}); recreate it"

  IP=$(ip_from "$NAME")
  if [[ -z $IP ]]; then
    fail "no internet access"
  elif [[ -n $VPN_IP && $IP == "$VPN_IP" ]]; then
    pass "public IP matches the VPN exit"
  else
    fail "public IP is $IP, expected the VPN exit ${VPN_IP:-unknown}"
  fi
done

# Find the host port gluetun publishes for a container port, then request the web UI on it.
check_ui() {
  local name=$1 port=$2 path=$3 host code
  host=$(docker port gluetun "$port/tcp" 2>/dev/null | head -1 | awk -F: '{print $NF}')
  if [[ -z $host ]]; then
    fail "$name web UI: gluetun does not publish container port $port"
    return
  fi
  code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "http://localhost:$host$path")
  # 401 and 409 mean Transmission answered and wants credentials or a session ID.
  case $code in
    2??|3??|401|409) pass "$name web UI answers on host port $host (HTTP $code)" ;;
    *) fail "$name web UI on host port $host returned HTTP $code" ;;
  esac
}

for NAME in "${CONTAINERS[@]}"; do
  case $NAME in
    transmission)
      echo "transmission extras"
      check_ui transmission 9091 /transmission/web/

      FORWARDED=$(docker exec gluetun cat /tmp/gluetun/forwarded_port 2>/dev/null)
      AUTH='-n "$(cat /run/secrets/transmission_user):$(cat /run/secrets/transmission_pass)"'
      PEER=$(docker exec transmission sh -c "transmission-remote $AUTH -si" 2>/dev/null \
        | awk -F': *' '/Listen port/ {print $2; exit}')
      if [[ -z $FORWARDED ]]; then
        fail "gluetun has no forwarded port yet"
      elif [[ $PEER == "$FORWARDED" ]]; then
        pass "peer port matches the forwarded port ($FORWARDED)"
      else
        fail "peer port is '${PEER:-unknown}', forwarded port is $FORWARDED; run scripts/gluetun-port-sync.sh"
      fi

      PORT_TEST=$(docker exec transmission sh -c "transmission-remote $AUTH -pt" 2>/dev/null)
      [[ $PORT_TEST == *Yes* ]] \
        && pass "peer port is open from the internet" \
        || fail "peer port test said: ${PORT_TEST:-no answer}"
      ;;
    shelfmark)
      echo "shelfmark extras"
      check_ui shelfmark 8084 /api/health
      ;;
  esac
done

echo
if [[ $FAILS -eq 0 ]]; then
  echo "All checks passed."
else
  echo "$FAILS check(s) failed."
fi
exit "$FAILS"
