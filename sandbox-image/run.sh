#!/usr/bin/env bash
# Run mode (a machine for one run, on a fork of the golden volume), in two steps the entrypoint runs as the runner's
# user, giving up that user's root in between:
#   install  the runner install's system half (the session user, its sudoers rule) lived on the build machine's own
#            disk, which every machine gets fresh from the image, so the install runs again (with sudo); it also
#            brings the runner bundle up to what the worker serves now. The browser is already on the volume.
#   start    the runner runs once: claim, run, report, exit; the worker destroys the machine and its volume.
# With no step, both (an entrypoint that predates the split).
set -u
bootlog="$ROCKY_HOME/runner-boot.log"
step="${1:-all}"
if [ "$step" = install ] || [ "$step" = all ]; then
  {
    echo "[rocky] runner boot $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if bash /usr/local/lib/rocky/fetch-runner.sh; then
      ROCKY_SKIP_BROWSER=1 bash "$ROCKY_HOME/runner-bootstrap.sh" || echo "[rocky] the runner install failed; starting the runner already installed"
    else
      echo "[rocky] starting the runner already installed"
    fi
  } >> "$bootlog" 2>&1
  [ "$step" = install ] && exit 0
fi
[ -x "$ROCKY_HOME/bin/rocky-runner.sh" ] || { echo "[rocky] no runner is installed on this volume" | tee -a "$bootlog"; exit 1; }
exec "$ROCKY_HOME/bin/rocky-runner.sh" --once
