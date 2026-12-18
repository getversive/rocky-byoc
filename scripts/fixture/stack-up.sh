set -eu
test -f index.html
python3 -m http.server 3001 --bind 127.0.0.1 >/tmp/rocky-smoke.log 2>&1 &
for i in {1..20}; do
  if curl -fsS http://127.0.0.1:3001/ 2>/dev/null | grep -q 'Each seat costs'; then
    exit 0
  fi
  sleep 1
done
exit 1
