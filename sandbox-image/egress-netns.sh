#!/usr/bin/env bash
# Rocky's outbound filter on a Fly machine: the sandbox network namespace (root, from egress-start.sh). Fly's kernel
# has no iptables owner match, so the filter never asks who sent a packet. Everything Rocky runs that is not root (the
# runner, the review session, the stack scripts and the app they start, a setup session's commands) runs in a network
# namespace of its own, whose only way out is a veth pair to this machine:
#   - inside: loopback (the app under test, its database, the browser) and a default route to the host end;
#   - on the host end, TCP to port 443 and 80, whatever the address, is sent on to the proxy (egress-proxy.mjs),
#     which connects only to hosts on the allowlist; DNS (UDP and TCP 53, whatever the address) to the proxy's
#     resolver, which answers only for names on the allowlist;
#   - everything else from the namespace is refused at once: other ports, UDP, this machine's own services, anything
#     routed on, and IPv6 altogether (the namespace has none), so Fly's private network (fdaa::/16: the org's other
#     machines, the Machines API at _api.internal) is out of reach.
# A process cannot leave a network namespace without CAP_SYS_ADMIN, which the runner's user gives up on a run machine
# (no sudo), and the session user never has. Root in the machine's own namespace is not filtered: the entrypoint,
# dockerd pulling images. Containers reach each other and this machine, never past it (DOCKER-USER).
#
#   egress-netns.sh            set the namespace and the rules up (idempotent)
#   egress-netns.sh --docker   after dockerd started: check that its rules left the namespace's and the containers' in place
#   egress-netns.sh --off      take the namespace and every rule of the filter down again
# Exits non-zero when anything cannot be set: the machine then runs without the filter, or starts nothing when the
# filter is required.
set -euo pipefail
NS="${ROCKY_EGRESS_NETNS:-rocky-sandbox}"
HOST_IF="${ROCKY_EGRESS_HOST_IF:-rk-host}"
NS_IF="${ROCKY_EGRESS_NS_IF:-rk-sandbox}"
HOST_IP="${ROCKY_EGRESS_HOST_IP:-10.237.0.1}"
NS_IP="${ROCKY_EGRESS_NS_IP:-10.237.0.2}"
TLS_PORT="${ROCKY_EGRESS_TLS_PORT:-15443}"
HTTP_PORT="${ROCKY_EGRESS_HTTP_PORT:-15080}"
DNS_PORT="${ROCKY_EGRESS_DNS_PORT:-15053}"
say() { echo "[rocky-egress] $*"; }
ipt() { iptables -w 10 "$@"; }
ip6t() { ip6tables -w 10 "$@"; }
in_ns() { ip netns exec "$NS" "$@"; }

# Containers never reach past this machine (replies to connections made into them still flow), and nothing from the
# namespace is routed through Docker's chains either.
docker_user() {
  local t="$1"
  "$t" -N DOCKER-USER 2>/dev/null || true
  "$t" -N ROCKY_CONTAINERS 2>/dev/null || "$t" -F ROCKY_CONTAINERS
  "$t" -A ROCKY_CONTAINERS -i "$HOST_IF" -j "${REFUSE[0]}"
  "$t" -A ROCKY_CONTAINERS -o "$HOST_IF" -j "${REFUSE[0]}"
  "$t" -A ROCKY_CONTAINERS -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  "$t" -A ROCKY_CONTAINERS -i docker0 -o docker0 -j RETURN
  "$t" -A ROCKY_CONTAINERS -i br-+ -o br-+ -j RETURN
  "$t" -A ROCKY_CONTAINERS -i docker0 -j "${REFUSE[0]}"
  "$t" -A ROCKY_CONTAINERS -i br-+ -j "${REFUSE[0]}"
  "$t" -C DOCKER-USER -j ROCKY_CONTAINERS 2>/dev/null || "$t" -I DOCKER-USER 1 -j ROCKY_CONTAINERS
  "$t" -C FORWARD -j DOCKER-USER 2>/dev/null || "$t" -I FORWARD 1 -j DOCKER-USER
}

if [ "${1:-}" = "--off" ]; then
  # A start that failed part-way may have left a chain, a jump, the veth pair or the namespace behind: none stays.
  for t in iptables ip6tables; do
    for spec in "nat PREROUTING ROCKY_SANDBOX_NAT" "filter INPUT ROCKY_SANDBOX_IN" "filter FORWARD ROCKY_SANDBOX_FWD"; do
      read -r table chain name <<< "$spec"
      while "$t" -w 10 -t "$table" -D "$chain" -i "$HOST_IF" -j "$name" 2>/dev/null; do :; done
      "$t" -w 10 -t "$table" -F "$name" 2>/dev/null || true
      "$t" -w 10 -t "$table" -X "$name" 2>/dev/null || true
    done
    while "$t" -w 10 -D DOCKER-USER -j ROCKY_CONTAINERS 2>/dev/null; do :; done
    "$t" -w 10 -F ROCKY_CONTAINERS 2>/dev/null || true
    "$t" -w 10 -X ROCKY_CONTAINERS 2>/dev/null || true
  done
  ip link del "$HOST_IF" 2>/dev/null || true
  ip netns del "$NS" 2>/dev/null || true
  rm -rf "/etc/netns/$NS"
  # What egress-start.sh left running for it: the process holding the namespace, and the proxy.
  [ -s /run/rocky-egress/anchor.pid ] && kill "$(cat /run/rocky-egress/anchor.pid)" 2>/dev/null
  pkill -u "${ROCKY_EGRESS_USER:-rocky-egress}" 2>/dev/null || true
  say "outbound filter off: no sandbox namespace, veth pair or ROCKY_ rules are left"
  exit 0
fi

if [ "${1:-}" = "--docker" ]; then
  # dockerd puts its own jumps at the top of FORWARD when it starts: ours must still be there, and still refuse.
  ipt -C FORWARD -j DOCKER-USER 2>/dev/null || ipt -I FORWARD 1 -j DOCKER-USER
  ipt -C DOCKER-USER -j ROCKY_CONTAINERS 2>/dev/null || ipt -I DOCKER-USER 1 -j ROCKY_CONTAINERS
  refusal="$(cat /run/rocky-egress/refusal 2>/dev/null || echo reject)"
  target=REJECT
  [ "$refusal" = drop ] && target=DROP
  ipt -C ROCKY_CONTAINERS -i "$HOST_IF" -j "$target"
  ipt -C ROCKY_CONTAINERS -i docker0 -j "$target"
  ipt -C FORWARD -i "$HOST_IF" -j ROCKY_SANDBOX_FWD 2>/dev/null || ipt -I FORWARD 1 -i "$HOST_IF" -j ROCKY_SANDBOX_FWD
  say "after dockerd: nothing from the sandbox namespace or a container is routed off the machine"
  exit 0
fi

command -v ip >/dev/null 2>&1 || { say "no ip command (iproute2) on this image"; exit 1; }

# ---- the namespace ----
ip netns add "$NS" 2>/dev/null || ip netns list | grep -qw "$NS" || { say "cannot create the network namespace $NS"; exit 1; }
if ! ip link show "$HOST_IF" >/dev/null 2>&1; then
  ip link add "$HOST_IF" type veth peer name "$NS_IF" || { say "cannot create the veth pair (no veth support in this kernel?)"; exit 1; }
  ip link set "$NS_IF" netns "$NS"
fi
ip addr replace "$HOST_IP/30" dev "$HOST_IF"
ip link set "$HOST_IF" up
in_ns ip link set lo up
in_ns ip addr replace "$NS_IP/30" dev "$NS_IF"
in_ns ip link set "$NS_IF" up
in_ns ip route replace default via "$HOST_IP" dev "$NS_IF"
# No IPv6 in the namespace: no address, no route, and the kernel's IPv6 off there and on the host end of the pair. Where
# the kernel has no IPv6 at all there is nothing to turn off.
if [ -d /proc/sys/net/ipv6 ]; then
  in_ns sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1 net.ipv6.conf.lo.disable_ipv6=1 "net.ipv6.conf.$NS_IF.disable_ipv6=1" || { say "cannot turn IPv6 off in the namespace"; exit 1; }
  sysctl -qw "net.ipv6.conf.$HOST_IF.disable_ipv6=1" || { say "cannot turn IPv6 off on $HOST_IF"; exit 1; }
fi
# `ip netns exec` puts this file over /etc/resolv.conf for every process it starts: their DNS goes to the proxy.
install -d -m 0755 "/etc/netns/$NS"
printf 'nameserver %s\noptions timeout:2 attempts:2\n' "$HOST_IP" > "/etc/netns/$NS/resolv.conf"
chmod 0644 "/etc/netns/$NS/resolv.conf"

# What a refused packet gets: an immediate refusal (REJECT), or, on a kernel without that target, nothing (DROP: the
# client waits for its own timeout, and still gets nowhere). egress-start.sh's self-check reads which.
if ipt -N ROCKY_SANDBOX_PROBE 2>/dev/null && ipt -A ROCKY_SANDBOX_PROBE -j REJECT 2>/dev/null; then
  REFUSE_TCP=(REJECT --reject-with tcp-reset)
  REFUSE=(REJECT --reject-with icmp-admin-prohibited)
  refusal=reject
else
  REFUSE_TCP=(DROP)
  REFUSE=(DROP)
  refusal=drop
  say "this kernel has no REJECT target: refused packets are dropped"
fi
ipt -F ROCKY_SANDBOX_PROBE 2>/dev/null || true
ipt -X ROCKY_SANDBOX_PROBE 2>/dev/null || true
install -d -m 0755 /run/rocky-egress
echo "$refusal" > /run/rocky-egress/refusal

# Reject unsupported ports at the source, too. Hosts with forwarding disabled can
# drop packets before FORWARD sees them. Keep the host rules below as a second
# boundary, including DNAT of permitted traffic to the filtering proxies.
ns_filter() { in_ns iptables -w 10 "$@"; }
ns_filter -N ROCKY_OUT 2>/dev/null || ns_filter -F ROCKY_OUT
for port in 53 80 443; do
  ns_filter -A ROCKY_OUT -p tcp --dport "$port" -j RETURN
done
ns_filter -A ROCKY_OUT -p udp --dport 53 -j RETURN
ns_filter -A ROCKY_OUT -p tcp -j "${REFUSE_TCP[@]}"
ns_filter -A ROCKY_OUT -j "${REFUSE[@]}"
ns_filter -C OUTPUT -o "$NS_IF" -j ROCKY_OUT 2>/dev/null || ns_filter -I OUTPUT 1 -o "$NS_IF" -j ROCKY_OUT

# ---- IPv4 on the host end ----
# DNAT (the target Docker's published ports use, so a kernel that runs Docker has it) to the proxy's address.
ipt -t nat -N ROCKY_SANDBOX_NAT 2>/dev/null || ipt -t nat -F ROCKY_SANDBOX_NAT
ipt -t nat -A ROCKY_SANDBOX_NAT -p tcp --dport 443 -j DNAT --to-destination "$HOST_IP:$TLS_PORT"
ipt -t nat -A ROCKY_SANDBOX_NAT -p tcp --dport 80 -j DNAT --to-destination "$HOST_IP:$HTTP_PORT"
ipt -t nat -A ROCKY_SANDBOX_NAT -p udp --dport 53 -j DNAT --to-destination "$HOST_IP:$DNS_PORT"
ipt -t nat -A ROCKY_SANDBOX_NAT -p tcp --dport 53 -j DNAT --to-destination "$HOST_IP:$DNS_PORT"
ipt -t nat -C PREROUTING -i "$HOST_IF" -j ROCKY_SANDBOX_NAT 2>/dev/null || ipt -t nat -I PREROUTING 1 -i "$HOST_IF" -j ROCKY_SANDBOX_NAT

# What reaches this machine from the namespace: the proxy's three ports, and replies; nothing else on any address.
ipt -N ROCKY_SANDBOX_IN 2>/dev/null || ipt -F ROCKY_SANDBOX_IN
ipt -A ROCKY_SANDBOX_IN -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ipt -A ROCKY_SANDBOX_IN -d "$HOST_IP" -p tcp --dport "$TLS_PORT" -j ACCEPT
ipt -A ROCKY_SANDBOX_IN -d "$HOST_IP" -p tcp --dport "$HTTP_PORT" -j ACCEPT
ipt -A ROCKY_SANDBOX_IN -d "$HOST_IP" -p tcp --dport "$DNS_PORT" -j ACCEPT
ipt -A ROCKY_SANDBOX_IN -d "$HOST_IP" -p udp --dport "$DNS_PORT" -j ACCEPT
ipt -A ROCKY_SANDBOX_IN -p tcp -j "${REFUSE_TCP[@]}"
ipt -A ROCKY_SANDBOX_IN -j "${REFUSE[@]}"
ipt -C INPUT -i "$HOST_IF" -j ROCKY_SANDBOX_IN 2>/dev/null || ipt -I INPUT 1 -i "$HOST_IF" -j ROCKY_SANDBOX_IN

# Nothing from the namespace is routed anywhere (there is no NAT for it either, so no reply could come back).
ipt -N ROCKY_SANDBOX_FWD 2>/dev/null || ipt -F ROCKY_SANDBOX_FWD
ipt -A ROCKY_SANDBOX_FWD -p tcp -j "${REFUSE_TCP[@]}"
ipt -A ROCKY_SANDBOX_FWD -j "${REFUSE[@]}"
ipt -C FORWARD -i "$HOST_IF" -j ROCKY_SANDBOX_FWD 2>/dev/null || ipt -I FORWARD 1 -i "$HOST_IF" -j ROCKY_SANDBOX_FWD
docker_user ipt

# ---- IPv6 on the host end ----
# The namespace has none; should a link-local packet still arrive on the pair, it goes nowhere.
if [ -d /proc/sys/net/ipv6 ] && ip6t -L INPUT -n >/dev/null 2>&1; then
  ip6t -N ROCKY_SANDBOX_IN 2>/dev/null || ip6t -F ROCKY_SANDBOX_IN
  ip6t -A ROCKY_SANDBOX_IN -j DROP
  ip6t -C INPUT -i "$HOST_IF" -j ROCKY_SANDBOX_IN 2>/dev/null || ip6t -I INPUT 1 -i "$HOST_IF" -j ROCKY_SANDBOX_IN
  ip6t -N ROCKY_SANDBOX_FWD 2>/dev/null || ip6t -F ROCKY_SANDBOX_FWD
  ip6t -A ROCKY_SANDBOX_FWD -j DROP
  ip6t -C FORWARD -i "$HOST_IF" -j ROCKY_SANDBOX_FWD 2>/dev/null || ip6t -I FORWARD 1 -i "$HOST_IF" -j ROCKY_SANDBOX_FWD
  docker_user ip6t 2>/dev/null || say "IPv6: no container rules (Docker uses no IPv6 here)"
fi

say "sandbox namespace $NS: $NS_IP via $HOST_IP; TCP 443/80 to the proxy, DNS to its resolver, everything else refused ($refusal), no IPv6"
