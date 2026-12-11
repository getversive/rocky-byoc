#!/usr/bin/env bash
# Build mode (a golden volume): the runner install and the profile's bootstrap, as a sprite's bootstrap service runs
# them, logged to $ROCKY_HOME/bootstrap.log with the exit code in $ROCKY_HOME/bootstrap.exit, which the worker reads
# through Fly's exec API. Runs as `sprite`. The repository token (GH_TOKEN) is in this process's environment only.
set -u
mkdir -p "$ROCKY_HOME"
rm -f "$ROCKY_HOME/bootstrap.exit"
(
  set -e
  if [ -f "$ROCKY_HOME/profile.env" ]; then set -a; . "$ROCKY_HOME/profile.env"; set +a; fi
  echo "[rocky] runner bootstrap from ${ROCKY_WORKER_URL%/}"
  bash /usr/local/lib/rocky/fetch-runner.sh
  bash "$ROCKY_HOME/runner-bootstrap.sh"
  echo "[rocky] profile bootstrap"
  bash "$ROCKY_HOME/profile-bootstrap.sh"
) > "$ROCKY_HOME/bootstrap.log" 2>&1
code=$?
# Everything the bootstrap wrote is on the volume before the worker is told it is done.
sync
echo "$code" > "$ROCKY_HOME/bootstrap.exit"
sync
exit "$code"
