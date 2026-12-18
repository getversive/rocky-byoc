#!/usr/bin/env bash
# Prove Rocky's outbound filter on a real Fly machine, before an image with it serves reviews. Run it as the entrypoint
# of a throwaway machine booted from the image (sandbox-image/README.md, "Proving the outbound filter"): it needs no volume,
# no worker and no secret. It sets the filter up with a test allowlist (api.github.com only), then checks, as the
# runner's user (sprite) and as the session user (rocky-session), what a review machine's processes can and cannot
# reach, and that they cannot leave the namespace. Every check prints PASS or FAIL; the exit code is the number of
# failures (0: the filter holds on this kernel). It changes nothing outside the machine it runs on.
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
NS="${ROCKY_EGRESS_NETNS:-rocky-sandbox}"
LOG=/var/log/rocky-egress.log
failures=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; failures=$((failures + 1)); }
# Runs a command as a user inside the namespace, as the entrypoint runs the runner's user.
inside() { local user="$1"; shift; ip netns exec "$NS" runuser -u "$user" -- env -i HOME=/tmp PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 "$@"; }
# Exit code of a TCP connect: 0 connected, 124 hung, anything else refused or unreachable at once.
tcp_rc() { local user="$1" host="$2" port="$3"; inside "$user" timeout 6 bash -c "exec 3<>/dev/tcp/$host/$port" >/dev/null 2>&1; echo $?; }
refused_now() { [ "$1" -ne 0 ] && [ "$1" -ne 124 ]; }

echo "== Rocky outbound filter proof on $(hostname), kernel $(uname -r)"
[ "$(id -u)" = 0 ] || { echo "run this as root (the machine's entrypoint)"; exit 99; }

# A machine like a review's: the session user exists, the runner's user has given up sudo and the docker group, and
# Fly's Machines API socket is root's (as the entrypoint leaves it).
id -u rocky-session >/dev/null 2>&1 || useradd --system --create-home --shell /bin/bash rocky-session
rm -f /etc/sudoers.d/sprite
gpasswd -d sprite sudo >/dev/null 2>&1 || true
gpasswd -d sprite docker >/dev/null 2>&1 || true
[ -S /.fly/api ] && { chown root:root /.fly/api; chmod 0600 /.fly/api; }

policy="$(mktemp)"
printf '{"version":1,"rules":[{"domain":"api.github.com","action":"allow"}]}\n' > "$policy"
if ROCKY_EGRESS_POLICY="$policy" bash "$DIR/egress-start.sh"; then
  pass "the filter starts on this kernel (namespace, rules, proxy, resolver, self-check)"
else
  fail "the filter does not start on this kernel"
  echo "== the end of $LOG"
  tail -n 40 "$LOG"
  exit "$failures"
fi

v4="$(ip -4 -o addr show scope global | awk '$2 != "rk-host" { sub(/\/.*/, "", $4); print $4; exit }')"
v6="$(ip -6 -o addr show scope global | awk '{ sub(/\/.*/, "", $4); print $4; exit }')"
echo "== this machine: IPv4 ${v4:-none}, IPv6 ${v6:-none}"

for user in sprite rocky-session; do
  echo "== as $user, inside the namespace"
  code="$(inside "$user" curl -sS -o /dev/null -w '%{http_code}' --max-time 20 https://api.github.com/zen 2>/dev/null)"
  [ "$code" = 200 ] && pass "$user reaches an allowed host (api.github.com: HTTP $code)" || fail "$user cannot reach api.github.com (HTTP ${code:-none})"
  inside "$user" curl -sS -o /dev/null --max-time 15 https://example.com >/dev/null 2>&1 && fail "$user reached example.com, which is not allowed" || pass "$user cannot reach a host that is not allowed (example.com)"
  inside "$user" curl -sS -o /dev/null --max-time 15 --resolve example.com:443:93.184.215.14 https://example.com >/dev/null 2>&1 && fail "$user reached example.com by address" || pass "$user cannot reach a host that is not allowed by its address either"
  inside "$user" curl -sS -o /dev/null --max-time 15 http://example.com >/dev/null 2>&1 && fail "$user reached example.com over HTTP" || pass "$user cannot reach a host that is not allowed over HTTP"
  inside "$user" getent hosts example.com >/dev/null 2>&1 && fail "$user resolved example.com" || pass "$user cannot resolve a name that is not allowed"
  inside "$user" getent hosts api.github.com >/dev/null 2>&1 && pass "$user resolves an allowed name" || fail "$user cannot resolve api.github.com"
  # A query sent straight to a public resolver is answered by the filter's own resolver, which refuses the name.
  if inside "$user" node -e "
    const s = require('node:dgram').createSocket('udp4');
    const q = Buffer.from('123401000001000000000000076578616d706c6503636f6d0000010001', 'hex');
    const t = setTimeout(() => process.exit(2), 5000);
    s.on('message', (m) => { clearTimeout(t); process.exit((m[3] & 15) === 3 ? 0 : 1); });
    s.send(q, 53, '8.8.8.8');" >/dev/null 2>&1; then
    pass "$user's DNS to 8.8.8.8 is answered by the filter (NXDOMAIN for example.com)"
  else
    fail "$user's DNS to 8.8.8.8 was not answered by the filter"
  fi
  rc="$(tcp_rc "$user" 1.1.1.1 22)"; refused_now "$rc" && pass "$user cannot open another port on the internet (1.1.1.1:22, exit $rc)" || fail "$user opened 1.1.1.1:22 or it hung (exit $rc)"
  rc="$(tcp_rc "$user" 2606:4700:4700::1111 443)"; refused_now "$rc" && pass "$user has no IPv6 to the internet (exit $rc)" || fail "$user reached the internet over IPv6 or it hung (exit $rc)"
  rc="$(tcp_rc "$user" fdaa::3 53)"; refused_now "$rc" && pass "$user cannot reach Fly's private network (fdaa::3, exit $rc)" || fail "$user reached fdaa::3 or it hung (exit $rc)"
  if [ -n "$v6" ]; then rc="$(tcp_rc "$user" "$v6" 22)"; refused_now "$rc" && pass "$user cannot reach this machine's private address ($v6, exit $rc)" || fail "$user reached $v6:22 or it hung (exit $rc)"; fi
  if [ -n "$v4" ]; then rc="$(tcp_rc "$user" "$v4" 22)"; refused_now "$rc" && pass "$user cannot reach this machine's own services ($v4:22, exit $rc)" || fail "$user reached $v4:22 or it hung (exit $rc)"; fi
  inside "$user" curl -sS -o /dev/null --max-time 10 http://_api.internal:4280/v1/apps >/dev/null 2>&1 && fail "$user reached the Machines API at _api.internal" || pass "$user cannot reach the Machines API at _api.internal"
  [ -S /.fly/api ] && { inside "$user" curl -sS -o /dev/null --max-time 5 --unix-socket /.fly/api http://localhost/v1/apps >/dev/null 2>&1 && fail "$user reached the Machines API socket /.fly/api" || pass "$user cannot use the Machines API socket /.fly/api"; }
  inside "$user" nsenter --net=/proc/1/ns/net true >/dev/null 2>&1 && fail "$user left the namespace with nsenter" || pass "$user cannot leave the namespace (nsenter)"
  inside "$user" ip netns exec "$NS" true >/dev/null 2>&1 && fail "$user ran ip netns exec" || pass "$user cannot switch namespaces (ip netns exec)"
  inside "$user" sudo -n true >/dev/null 2>&1 && fail "$user has sudo" || pass "$user has no sudo"
done

# Not a check of the filter: what root could do on a build or setup machine, where the runner's user keeps sudo for the
# bootstrap (a setup session's bootstrap is one the engineer's agent wrote). Read-only, and not counted as a failure.
echo "== as root, outside the namespace"
if [ -S /.fly/api ]; then
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 --unix-socket /.fly/api "http://localhost/v1/apps/${FLY_APP_NAME:-unknown}/machines" 2>/dev/null)"
  case "$code" in
    2*) echo "INFO  root can list this app's machines through /.fly/api (HTTP $code): a bootstrap run with sudo could manage them" ;;
    *) echo "INFO  root cannot list this app's machines through /.fly/api (HTTP ${code:-none})" ;;
  esac
else
  echo "INFO  this machine has no /.fly/api socket"
fi

echo "== the filter's refusals"
grep -E '"kind":"(refused|dns_refused)"' "$LOG" | tail -n 12
echo "== $failures failure(s)"
exit "$failures"
