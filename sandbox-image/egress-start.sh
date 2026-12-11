#!/usr/bin/env bash
# Start Rocky's outbound filter on a Fly machine (root, from the entrypoint, before anything that is not root runs):
# the sandbox network namespace and its rules (egress-netns.sh), the proxy and its resolver as their own user on the
# namespace's host end, then a check from inside the namespace that both work, using no traffic that leaves the
# machine. Exits non-zero when any of it fails; the entrypoint then takes the filter down and runs without it, or
# starts nothing when the workspace requires the filter (ROCKY_EGRESS_REQUIRED=1).
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
POLICY="${ROCKY_EGRESS_POLICY:-/etc/rocky/egress.json}"
LOG="${ROCKY_EGRESS_LOG:-/var/log/rocky-egress.log}"
RUN=/run/rocky-egress
USER_NAME="${ROCKY_EGRESS_USER:-rocky-egress}"
NS="${ROCKY_EGRESS_NETNS:-rocky-sandbox}"
HOST_IP="${ROCKY_EGRESS_HOST_IP:-10.237.0.1}"
say() { echo "[rocky-egress] $(date -u +%H:%M:%S) $*" | tee -a "$LOG" >&2; }
# A check as a user with no rights (nobody), inside the namespace.
as_nobody_inside() { ip netns exec "$NS" runuser -u nobody -- "$@"; }

touch "$LOG" && chown "$USER_NAME" "$LOG" && chmod 0644 "$LOG" || { echo "[rocky-egress] cannot write $LOG" >&2; exit 1; }
[ -s "$POLICY" ] || { say "no allowlist at $POLICY"; exit 1; }
id -u "$USER_NAME" >/dev/null 2>&1 || { say "the proxy's user $USER_NAME does not exist (an old image?)"; exit 1; }

bash "$DIR/egress-netns.sh" >> "$LOG" 2>&1 || { say "the sandbox namespace or its rules could not be set (see above)"; exit 1; }

# The proxy reads its own copy: /etc/rocky is root's only.
install -d -o "$USER_NAME" -g "$USER_NAME" -m 0750 "$RUN"
install -o root -g "$USER_NAME" -m 0640 "$POLICY" "$RUN/egress.json"
rm -f "$RUN/ready"

# A process that stays in the namespace, so the proxy can read the namespace's socket table and name the user behind a
# refused connection (/proc/<pid>/net/tcp lists the sockets of the namespace that process is in).
ip netns exec "$NS" sleep infinity </dev/null >/dev/null 2>&1 &
anchor=$!
echo "$anchor" > "$RUN/anchor.pid"

# The proxy, restarted if it stops; three quick exits in a row mean it cannot run, and the loop gives up.
(
  quick=0
  while [ "$quick" -lt 3 ]; do
    started=$(date +%s)
    runuser -u "$USER_NAME" -- node "$DIR/egress-proxy.mjs" --policy "$RUN/egress.json" --log "$LOG" --ready "$RUN/ready" --listen "$HOST_IP" --peer-net "/proc/$anchor/net"
    code=$?
    if [ $(( $(date +%s) - started )) -lt 10 ]; then quick=$((quick + 1)); else quick=0; fi
    echo "{\"ts\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"kind\":\"proxy_exited\",\"code\":$code}"
    sleep 1
  done
) </dev/null >> "$LOG" 2>&1 &  # the loop keeps nothing of the caller's open (a caller piping this script would wait)

for _ in $(seq 1 100); do
  [ -s "$RUN/ready" ] && break
  sleep 0.1
done
[ -s "$RUN/ready" ] || { say "the proxy did not start (see the fatal line above)"; exit 1; }

# Checks with traffic that never leaves the machine, from inside the namespace. An address reserved for documentation
# (192.0.2.1): port 443 must reach the proxy, port 8080 must be refused at once (0: it connected somewhere; 124: it
# hung, so nothing refused it).
if ! as_nobody_inside timeout 5 bash -c 'exec 3<>/dev/tcp/192.0.2.1/443' 2>/dev/null; then
  say "check failed: a connection to port 443 from the namespace did not reach the proxy"
  exit 1
fi
# On a kernel without the REJECT target a refused connection hangs instead (egress-netns.sh drops it): it must
# still not connect.
refused() { [ "$1" -ne 0 ] && { [ "$1" -ne 124 ] || [ "$(cat "$RUN/refusal" 2>/dev/null)" = drop ]; }; }
as_nobody_inside timeout 5 bash -c 'exec 3<>/dev/tcp/192.0.2.1/8080' 2>/dev/null
rc=$?
if ! refused "$rc"; then
  say "check failed: a connection to port 8080 from the namespace was not refused (exit $rc)"
  exit 1
fi
# Fly's private network is IPv6, and the namespace has none: its resolver's address must be unreachable at once.
as_nobody_inside timeout 5 bash -c 'exec 3<>/dev/tcp/fdaa::3/53' 2>/dev/null
rc=$?
if [ "$rc" -eq 0 ] || [ "$rc" -eq 124 ]; then
  say "check failed: the namespace reached an IPv6 address (exit $rc)"
  exit 1
fi
# A name on no allowlist is answered NXDOMAIN by the proxy's resolver itself, without asking anyone.
if ! as_nobody_inside timeout 8 node -e "require('node:dns').resolve4('rocky-egress-check.invalid', (e) => process.exit(e && e.code === 'ENOTFOUND' ? 0 : 1))" 2>/dev/null; then
  say "check failed: the namespace's DNS did not answer a name that is not allowed with NXDOMAIN"
  exit 1
fi
say "outbound filter on: $(grep -c '"domain"' "$RUN/egress.json") rules, in the namespace $NS"
