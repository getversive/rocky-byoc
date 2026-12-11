#!/usr/bin/env bash
# Entrypoint of Rocky's Fly Machines sandboxes (root). Rocky creates each machine with one volume mounted at /data and
# ROCKY_MODE set:
#   build  a golden volume: run the runner install and the profile bootstrap once (build.sh), then stay up so the
#          worker can read the result and stop the machine; the volume is kept and forked for runs.
#   run    a machine for one run, on a fork of the golden volume: the runner install (run.sh install), then the
#          runner's user gives up its passwordless sudo and the docker group, then the runner runs once (run.sh
#          start); when it exits the machine stops, and the worker destroys it and its volume.
#   login  a member's model account signed in by its provider's CLI with its device code sign-in (Connect ChatGPT;
#          login.sh). No volume, no repository, no Docker, and no root for anything after this script: the runner's
#          user gives up its sudo and the docker group before it runs. The worker destroys the machine when the
#          sign-in ends.
# Rocky passes files in the machine config under /etc/rocky (the runner's env with its token, the profile's env and
# bootstrap); they are moved into ~/.rocky for the runner's user, and the token's copy under /etc/rocky is removed.
set -uo pipefail
MODE="${ROCKY_MODE:-run}"
MOUNT="${ROCKY_MOUNT:-/data}"
export ROCKY_HOME="${ROCKY_HOME:-/home/sprite/.rocky}"
log() { echo "[rocky-fly] $(date -u +%H:%M:%S) $*"; }

# 1. The volume carries /home/sprite and Docker's data, so a fork carries the whole setup. A sign-in machine has
#    none: its /home/sprite is the image's own disk, and goes with the machine.
if [ "$MODE" != login ]; then
  if ! mountpoint -q "$MOUNT"; then
    log "no volume is mounted at $MOUNT; Rocky always creates machines with one"
    exit 1
  fi
  mkdir -p "$MOUNT/home/sprite" "$MOUNT/docker"
  if [ ! -e "$MOUNT/home/sprite/.rocky-volume" ]; then
    # A fresh volume: the skeleton files and ~/.cache belong to the user, not to root (a root-owned ~/.cache stopped
    # the first golden build at uv). Only on first boot, while the home holds nothing else: forks skip this.
    cp -a /etc/skel/. "$MOUNT/home/sprite/" 2>/dev/null || true
    install -d "$MOUNT/home/sprite/.cache"
    chown -R sprite:sprite "$MOUNT/home/sprite"
    date -u +%Y-%m-%dT%H:%M:%SZ > "$MOUNT/home/sprite/.rocky-volume"
  fi
  chown sprite:sprite "$MOUNT/home/sprite"
  # Docker makes /var/lib/docker on its first start; the bind needs the mount point now.
  mkdir -p /var/lib/docker
  mount --bind "$MOUNT/home/sprite" /home/sprite || { log "could not put /home/sprite on the volume"; exit 1; }
  mount --bind "$MOUNT/docker" /var/lib/docker || { log "could not put Docker's data on the volume"; exit 1; }
else
  install -d -o sprite -g sprite -m 0750 /home/sprite
fi

# Fly's Machines API socket inside the machine is root's: no process of the runner's, the session's or the
# repository's may manage the app's machines through it.
if [ -S /.fly/api ]; then chown root:root /.fly/api && chmod 0600 /.fly/api || log "WARNING: could not make /.fly/api root's only"; fi

# 2. What every boot needs on the image's own disk.
# Sticky: the session and the runner share it, and neither renames or replaces what the other keeps there.
install -d -o sprite -g rocky -m 3775 /tmp/rocky
install -d -o sprite -g sprite -m 0700 "$ROCKY_HOME"
if [ -f /etc/rocky/runner.env ]; then
  install -o sprite -g sprite -m 0600 /etc/rocky/runner.env "$ROCKY_HOME/env"
  rm -f /etc/rocky/runner.env
fi
[ -f /etc/rocky/profile.env ] && install -o sprite -g sprite -m 0600 /etc/rocky/profile.env "$ROCKY_HOME/profile.env"
[ -f /etc/rocky/profile-bootstrap.sh ] && install -o sprite -g sprite -m 0700 /etc/rocky/profile-bootstrap.sh "$ROCKY_HOME/profile-bootstrap.sh"

# A machine that cannot enforce its outbound filter starts nothing: it says why where the worker reads (the build's
# exit code and log, or ~/.rocky/boot.failed for a run machine) and waits to be destroyed.
refuse_to_start() {
  local why="$1"
  log "$why; nothing else starts on this machine"
  local tail_lines
  tail_lines="$(tail -n 15 /var/log/rocky-egress.log 2>/dev/null || true)"
  case "$MODE" in
    build)
      { echo "[rocky] $why"; echo "$tail_lines"; } >> "$ROCKY_HOME/bootstrap.log"
      echo 97 > "$ROCKY_HOME/bootstrap.exit"
      chown sprite:sprite "$ROCKY_HOME/bootstrap.log" "$ROCKY_HOME/bootstrap.exit" 2>/dev/null || true
      ;;
    *)
      { echo "[rocky] $why"; echo "$tail_lines"; } >> "$ROCKY_HOME/runner-boot.log"
      echo "$why: $(echo "$tail_lines" | tail -n 3 | tr '\n' ' ')" > "$ROCKY_HOME/boot.failed"
      chown sprite:sprite "$ROCKY_HOME/runner-boot.log" "$ROCKY_HOME/boot.failed" 2>/dev/null || true
      ;;
  esac
  exec sleep infinity
}

# 2b. The outbound filter, before anything that is not root runs (egress-start.sh, egress-netns.sh): everything the
#     runner's user runs (the runner install, the golden build, the runner, the session, the stack scripts and the app
#     under test) runs in the sandbox network namespace, which reaches what the machine's allowlist allows
#     (/etc/rocky/egress.json) and nothing else: no other port, no IPv6, not Fly's private network. Root's own work
#     here (this script, dockerd) is not filtered. A machine whose filter cannot start runs without it and says so,
#     in its boot log and in /run/rocky/egress, which the runner reports to the worker; with ROCKY_EGRESS_REQUIRED=1
#     (the workspace's setting) it starts nothing instead.
EGRESS_ON=1
EGRESS_STATE=on
if ! bash /usr/local/lib/rocky/egress-start.sh; then
  if [ "${ROCKY_EGRESS_REQUIRED:-0}" = "1" ]; then
    refuse_to_start "the outbound filter could not be set up (see /var/log/rocky-egress.log)"
  fi
  log "WARNING: the outbound filter could not be set up (see /var/log/rocky-egress.log); this machine runs without it"
  bash /usr/local/lib/rocky/egress-netns.sh --off >> /var/log/rocky-egress.log 2>&1 || log "WARNING: removing the filter's partial setup failed (see /var/log/rocky-egress.log)"
  EGRESS_ON=0
  EGRESS_STATE=off
fi
# Whether this machine enforces its allowlist, for everyone on it to read (the runner reports it; a setup session's
# facts say it).
install -d -m 0755 /run/rocky
echo "$EGRESS_STATE" > /run/rocky/egress
chmod 0644 /run/rocky/egress

# 3. Docker, with its data on the volume (a profile's images pulled during the build are in every fork). A sign-in
#    machine runs no containers.
if [ "$MODE" != login ]; then
  dockerd --config-file /etc/docker/daemon.json > /var/log/dockerd.log 2>&1 &
  for _ in $(seq 1 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
  if docker info >/dev/null 2>&1; then
    log "docker is up"
    # Containers stay inside the machine: dockerd must not have taken FORWARD around the filter's DOCKER-USER rules.
    [ "$EGRESS_ON" = 0 ] || bash /usr/local/lib/rocky/egress-netns.sh --docker >> /var/log/rocky-egress.log 2>&1 || refuse_to_start "the outbound filter's forwarding rules are missing after dockerd started"
  else
    log "dockerd did not come up (see /var/log/dockerd.log)"
  fi
fi

# 4. The rest runs as the runner's user, with a clean environment, in the sandbox namespace when the filter is on. The
#    session user stays out of the docker group (ROCKY_SESSION_DOCKER=0): that group is root-equivalent, and sessions
#    have never had Docker.
in_sandbox() {
  if [ "$EGRESS_ON" = 1 ]; then ip netns exec rocky-sandbox "$@"; else "$@"; fi
}
as_sprite() {
  in_sandbox runuser -u sprite -- env -i HOME=/home/sprite USER=sprite LOGNAME=sprite SHELL=/bin/bash LANG=C.UTF-8 \
    PATH="/home/sprite/.npm-global/bin:/home/sprite/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    NPM_CONFIG_PREFIX=/home/sprite/.npm-global ROCKY_HOME="$ROCKY_HOME" ROCKY_WORKER_URL="${ROCKY_WORKER_URL:-}" \
    ROCKY_SESSION_DOCKER=0 ROCKY_EGRESS="$EGRESS_STATE" "$@"
}

case "$MODE" in
  build)
    log "building the golden volume"
    as_sprite GH_TOKEN="${GH_TOKEN:-}" GITHUB_TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}" bash /usr/local/lib/rocky/build.sh
    log "build finished with exit code $(cat "$ROCKY_HOME/bootstrap.exit" 2>/dev/null || echo '?'); waiting for the worker"
    exec sleep infinity
    ;;
  run)
    log "installing the runner"
    as_sprite bash /usr/local/lib/rocky/run.sh install
    # Start declarative service presets (e.g. ROCKY_SERVICES="postgres,redis") before dropping root.
    if [ -n "${ROCKY_SERVICES:-}" ]; then
      IFS=',' read -ra _rocky_svcs <<< "$ROCKY_SERVICES"
      for _svc in "${_rocky_svcs[@]}"; do
        case "$_svc" in
          postgres) service postgresql start >/dev/null 2>&1 && log "started service preset: postgres" || log "service preset postgres not installed" ;;
          redis) service redis-server start >/dev/null 2>&1 && log "started service preset: redis" || log "service preset redis not installed" ;;
        esac
      done
    fi
    # The install needed root (the session user and its sudoers rule); nothing after it does. The stack scripts and
    # the app are the repository's code: the runner's user gives up passwordless sudo (and the docker group unless the
    # profile opted into ROCKY_CONTAINERS=1; the session user itself never gets docker). The runner checks sudo drop itself.
    rm -f /etc/sudoers.d/sprite
    gpasswd -d sprite sudo >/dev/null 2>&1 || true
    if [ "${ROCKY_CONTAINERS:-0}" != "1" ]; then
      gpasswd -d sprite docker >/dev/null 2>&1 || true
    else
      log "ROCKY_CONTAINERS=1: keeping docker access for stack_up (containers constrained by DOCKER-USER egress rules)"
    fi
    log "starting the runner for one run, without root"
    as_sprite bash /usr/local/lib/rocky/run.sh start
    code=$?
    log "the runner exited ($code)"
    sync
    exit "$code"
    ;;
  login)
    # Nothing on this machine needs root after this script: the runner's user gives up passwordless sudo and the
    # docker group before the sign-in program runs, and the program and the provider's CLI run in the sandbox
    # namespace, whose allowlist (the worker writes it) is the provider's sign-in hosts, npm's registry and the worker.
    rm -f /etc/sudoers.d/sprite
    gpasswd -d sprite sudo >/dev/null 2>&1 || true
    gpasswd -d sprite docker >/dev/null 2>&1 || true
    log "signing a member in, without root"
    as_sprite bash /usr/local/lib/rocky/login.sh
    code=$?
    log "the sign-in ended ($code)"
    exit "$code"
    ;;
  *)
    log "unknown ROCKY_MODE $MODE"
    exit 1
    ;;
esac
