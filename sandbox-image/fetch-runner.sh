#!/usr/bin/env bash
# Download the runner install (bootstrap.sh) the worker serves into $ROCKY_HOME/runner-bootstrap.sh. Each attempt is a
# new curl process and so a new connection (curl's own --retry reuses an HTTP/2 connection that may have gone dead),
# and the script is written to a file first, so a transfer cut off half way never runs half of itself.
set -u
: "${ROCKY_HOME:?}" "${ROCKY_WORKER_URL:?}"
base="${ROCKY_WORKER_URL%/}"
for attempt in 1 2 3 4 5 6; do
  if curl -fsSL --connect-timeout 20 --max-time 60 -o "$ROCKY_HOME/runner-bootstrap.sh.new" "$base/runner/bootstrap.sh"; then
    mv -f "$ROCKY_HOME/runner-bootstrap.sh.new" "$ROCKY_HOME/runner-bootstrap.sh"
    exit 0
  fi
  [ "$attempt" = 6 ] || { echo "[rocky] runner install download failed (attempt $attempt of 6); retrying on a new connection"; sleep 5; }
done
echo "[rocky] could not download the runner install from $base"
exit 1
