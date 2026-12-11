#!/usr/bin/env bash
# Sign-in mode (ROCKY_MODE=login, Connect ChatGPT), as the runner's user without root: download the sign-in program the
# worker serves (/runner/rocky-login.js, built from packages/runner/src/login-main.ts) and run it. It installs the
# provider's CLI (ROCKY_LOGIN_PROVIDER in ~/.rocky/env; Codex: `codex login --device-auth`), and reports to the worker
# with the attempt's one-time token from ~/.rocky/env. A program that cannot be downloaded is reported here, so the
# member hears why at once.
set -u
: "${ROCKY_HOME:?}" "${ROCKY_WORKER_URL:?}"
base="${ROCKY_WORKER_URL%/}"
prog="$ROCKY_HOME/rocky-login.js"

# A value of ~/.rocky/env (the worker writes KEY='value' lines; the id and the token have no quotes in them).
env_value() { sed -n "s/^$1='\\(.*\\)'\$/\\1/p" "$ROCKY_HOME/env" 2>/dev/null | head -n 1; }

for attempt in 1 2 3 4 5 6; do
  if curl -fsSL --connect-timeout 20 --max-time 60 -o "$prog.new" "$base/runner/rocky-login.js"; then
    mv -f "$prog.new" "$prog"
    exec node "$prog" --env-file "$ROCKY_HOME/env"
  fi
  [ "$attempt" = 6 ] || { echo "[rocky] the sign-in program download failed (attempt $attempt of 6); retrying"; sleep 5; }
done

echo "[rocky] could not download the sign-in program from $base"
id="$(env_value ROCKY_LOGIN_ID)"
token="$(env_value ROCKY_LOGIN_TOKEN)"
if [ -n "$id" ] && [ -n "$token" ]; then
  # The token goes to curl on stdin, never on its command line, where any process on the machine could read it.
  printf 'header = "Authorization: Bearer %s"\n' "$token" | curl -fsS --config - --connect-timeout 20 --max-time 30 \
    -H 'Content-Type: application/json' \
    --data '{"status":"failed","failure":"program_unavailable","detail":"the sign-in machine could not download its program from the worker"}' \
    "$base/api/runner/logins/$id/result" >/dev/null || echo "[rocky] could not tell the worker either"
fi
exit 1
