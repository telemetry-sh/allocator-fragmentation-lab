#!/bin/sh
set -eu

log_file="$(mktemp)"
response_file="$(mktemp)"
server_pid=""

cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rm -f "$log_file" "$response_file"
}
trap cleanup EXIT INT TERM

PORT=0 ./build/allocator-fragmentation-lab >"$log_file" 2>&1 &
server_pid=$!

attempt=0
while [ "$attempt" -lt 50 ]; do
  if grep -q '"url"' "$log_file"; then
    break
  fi
  sleep 0.1
  attempt=$((attempt + 1))
done

port="$(sed -n 's/.*127\.0\.0\.1:\([0-9][0-9]*\).*/\1/p' "$log_file" | head -n 1)"
test -n "$port"

test "$(curl -fsS "http://127.0.0.1:$port/healthz")" = "ok"
curl -fsS "http://127.0.0.1:$port/" | grep -q "RSS STAYED HIGH"
curl -fsS "http://127.0.0.1:$port/styles.css" | grep -q -- "--danger"
curl -fsS \
  "http://127.0.0.1:$port/api/simulate?worker_processes=999&run_seconds=10" \
  >"$response_file"
jq -e \
  '.config.workerProcesses == 64 and .config.runSeconds == 10 and (.strategies | length) == 4' \
  "$response_file" >/dev/null
jq -e \
  '.strategies[] | select(.policy == "mixed_lifetime_heap") | .metrics.peakFragmentationPercent > 0' \
  "$response_file" >/dev/null

status="$(curl -sS -o "$response_file" -w '%{http_code}' \
  -X POST "http://127.0.0.1:$port/api/simulate")"
test "$status" = "405"
jq -e '.error == "method not allowed"' "$response_file" >/dev/null

status="$(curl -sS -o "$response_file" -w '%{http_code}' \
  "http://127.0.0.1:$port/nope")"
test "$status" = "404"

if HOST=not-an-address PORT=0 ./build/allocator-fragmentation-lab >/dev/null 2>&1; then
  echo "server accepted an invalid HOST" >&2
  exit 1
fi

echo "server_test: all assertions passed"
