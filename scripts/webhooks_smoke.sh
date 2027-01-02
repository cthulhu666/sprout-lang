#!/usr/bin/env bash
# Gate: the webhook inspector over real sockets. Make a URL, send to it, read the request back,
# change the response and see it served. The suites test the handlers without sockets; this is the
# only check of the wiring in `webhooks/main.sprout` and of what goes over the wire.
#
# The server takes a port the OS picks and the script reads it from the log, because gates run in
# parallel. Design: docs/webhooks-v0.md §6.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SPROUT_WEBHOOKS_BIN:-$ROOT/build/webhooks}"

if [ ! -x "$BIN" ]; then
  echo "ERROR: $BIN not found; run: just webhooks-smoke" >&2
  exit 1
fi

WORK=$(mktemp -d /tmp/sprout_webhooks_XXXXXX)
PID=""
cleanup() {
  if [ -n "$PID" ]; then
    kill "$PID" 2>/dev/null
    wait "$PID" 2>/dev/null
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

WEBHOOKS_PORT=0 WEBHOOKS_TEMPLATES="$ROOT/webhooks/templates" "$BIN" >"$WORK/log" 2>&1 &
PID=$!

port=""
for _ in $(seq 1 100); do
  port=$(sed -n 's/.* listening port=\([0-9][0-9]*\)$/\1/p' "$WORK/log" | head -n 1)
  [ -n "$port" ] && break
  kill -0 "$PID" 2>/dev/null || break
  sleep 0.05
done
if [ -z "$port" ]; then
  echo "FAIL: expected 'listening port=N' in the log within 5 s, got:" >&2
  cat "$WORK/log" >&2
  exit 1
fi
base="http://127.0.0.1:$port"

fail=0

# One request. Sets `code`, and leaves the headers in $WORK/head and the body in $WORK/body.
request() {
  : >"$WORK/head"
  : >"$WORK/body"
  code=$(curl -sS --max-time 5 -D "$WORK/head" -o "$WORK/body" -w '%{http_code}' "$@")
}

expect() {
  local label="$1" want="$2" got="$3"
  if [ "$want" != "$got" ]; then
    echo "FAIL: $label: expected '$want', got '$got'" >&2
    fail=1
  fi
}

expect_in_body() {
  local label="$1" want="$2"
  if ! grep -qF -- "$want" "$WORK/body"; then
    echo "FAIL: $label: expected the body to hold '$want', got:" >&2
    head -c 2000 "$WORK/body" >&2
    echo >&2
    fail=1
  fi
}

expect_header() {
  local label="$1" want="$2"
  if ! tr -d '\r' <"$WORK/head" | grep -qixF -- "$want"; then
    echo "FAIL: $label: expected the header '$want', got:" >&2
    cat "$WORK/head" >&2
    fail=1
  fi
}

expect_guarded() {
  expect_header "$1" "content-security-policy: sandbox"
  expect_header "$1" "x-content-type-options: nosniff"
  expect_header "$1" "cache-control: no-store"
}

request "$base/"
expect "GET / status" 200 "$code"

request -I "$base/"
expect "HEAD / status" 200 "$code"

request -X POST "$base/new"
expect "POST /new status" 303 "$code"
id=$(tr -d '\r' <"$WORK/head" | sed -n 's|^location: /view/||p')
if [ -z "$id" ]; then
  echo "FAIL: POST /new: expected 'location: /view/<uuid>', got:" >&2
  cat "$WORK/head" >&2
  exit 1
fi

request -X PUT -H 'X-Tag: one' -H 'X-Tag: two' --data 'hello=1' "$base/$id/sub/path?q=1"
expect "capture status" 200 "$code"
expect "capture body" "" "$(cat "$WORK/body")"
expect_header "capture type" "content-type: text/plain; charset=utf-8"
expect_guarded "capture"

request "$base/view/$id"
expect "bin page status" 200 "$code"
expect_in_body "bin page links the request" "href=\"/view/$id/1\""
expect_in_body "bin page shows the URL" "http://127.0.0.1:$port/$id"

request "$base/view/$id/1"
expect "request page status" 200 "$code"
expect_in_body "request method and target" "PUT /$id/sub/path?q=1"
expect_in_body "first repeated header" "<td>one</td>"
expect_in_body "second repeated header" "<td>two</td>"
expect_in_body "request body" "hello=1"

request "$base/view/$id/latest"
expect "latest" '{"latest": 1}' "$(cat "$WORK/body")"

request --data-urlencode 'status=404' --data-urlencode 'content_type=text/html' \
  --data-urlencode 'body=<p>gone fishing</p>' "$base/view/$id/response"
expect "save response status" 303 "$code"

request "$base/$id"
expect "changed response status" 404 "$code"
expect "changed response body" "<p>gone fishing</p>" "$(cat "$WORK/body")"
expect_header "changed response type" "content-type: text/html"
expect_guarded "changed response"

request "$base/00000000-0000-4000-8000-000000000000"
expect "unknown URL status" 404 "$code"
expect_guarded "unknown URL"

# A capture URL is the only secret, so no target may reach the log.
if grep -qF -- "$id" "$WORK/log"; then
  echo "FAIL: expected no target in the log, got:" >&2
  grep -F -- "$id" "$WORK/log" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "webhooks-smoke: FAIL. Server log:" >&2
  cat "$WORK/log" >&2
  exit 1
fi
echo "webhooks-smoke: OK"
