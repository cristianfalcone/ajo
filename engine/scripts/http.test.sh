#!/bin/sh
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
for TOOL in ajoc ajo; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-http.XXXXXX)
PID=
cleanup() {
	if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
		if kill "$PID" 2>/dev/null; then if wait "$PID" 2>/dev/null; then :; fi; fi
	fi
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
equal() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" = "$2" ] || fail "$3"; }
request() { curl --max-time 5 "$@"; }
ARTIFACT="$TEMP/artifact" OUT="$TEMP/stdout" ERR="$TEMP/stderr"
"$WORK/bin/ajoc" "$REPO/tests/fixtures/p2/http.js" "$ARTIFACT" || fail 'fixture compile failed'
"$WORK/bin/ajo" "$ARTIFACT" > "$OUT" 2> "$ERR" & PID=$!
READY=0
for _ in $(seq 1 50); do
	if grep -qx 'listening' "$OUT" 2>/dev/null; then READY=1; break; fi
	kill -0 "$PID" 2>/dev/null || fail 'server exited before listening'
	sleep 0.1
done
equal "$READY" 1 'listening timeout'
URL=http://127.0.0.1:8123
CODE=$(request -sS -D "$TEMP/head" -o "$TEMP/body" -w '%{http_code}' -H 'X-Repeat: one' -H 'X-Repeat: two' "$URL/echo")
BODY=$(cat "$TEMP/body"); equal "$CODE" 200 'GET status'; equal "$BODY" 'GET /echo' 'GET body'
equal "$(grep -ic '^x-method: GET' "$TEMP/head")" 1 'GET method header'
equal "$(grep -ic '^x-target: /echo' "$TEMP/head")" 1 'GET target header'
equal "$(grep -ic '^x-repeat: ' "$TEMP/head")" 2 'GET repeated header'
equal "$(grep -ic '^x-repeat: one' "$TEMP/head")" 1 'GET first repeated value'
equal "$(grep -ic '^x-repeat: two' "$TEMP/head")" 1 'GET second repeated value'
printf 'length-body' > "$TEMP/input"
CODE=$(request -sS -o "$TEMP/body" -w '%{http_code}' --data-binary @"$TEMP/input" "$URL/echo")
BODY=$(cat "$TEMP/body"); equal "$CODE" 200 'Content-Length status'; equal "$BODY" 'length-body' 'Content-Length body'
printf 'chunk-body' | request -sS -H 'Transfer-Encoding: chunked' --data-binary @- -o "$TEMP/body" -w '%{http_code}' "$URL/echo" > "$TEMP/code"
CODE=$(cat "$TEMP/code"); BODY=$(cat "$TEMP/body"); equal "$CODE" 200 'chunked status'; equal "$BODY" 'chunk-body' 'chunked body'
CODE=$(printf 'body-over-sixteen-bytes' | request -sS -v --data-binary @- -D "$TEMP/head" -o "$TEMP/body" -w '%{http_code}' "$URL/big" 2> "$TEMP/verbose")
BODY=$(cat "$TEMP/body"); equal "$CODE" 413 'oversize status'; equal "$BODY" 'Payload Too Large' 'oversize body'
equal "$(grep -ic '^connection: close' "$TEMP/head")" 1 'oversize connection close'
CODE=$(request -sS -D "$TEMP/head" -o "$TEMP/body" -w '%{http_code}' "$URL/cookies")
BODY=$(cat "$TEMP/body"); equal "$CODE" 200 'cookies status'; equal "$BODY" cookies 'cookies body'
equal "$(grep -ic '^set-cookie: ' "$TEMP/head")" 2 'Set-Cookie count'
CODE=$(request -sS -I -D "$TEMP/head" -o /dev/null -w '%{http_code}' "$URL/head-me")
equal "$CODE" 200 'HEAD status'
equal "$(awk 'BEGIN{IGNORECASE=1} /^Content-Length:/{gsub("\r",""); print $2}' "$TEMP/head")" 10 'HEAD length'
request -s -I "$URL/head-me" --next -s "$URL/echo" -o "$TEMP/after-head" > /dev/null || fail 'HEAD keep-alive failed'
equal "$(cat "$TEMP/after-head")" 'GET /echo' 'framing after HEAD (stray body would corrupt it)'
CODE=$(request -sS -D "$TEMP/head" -o "$TEMP/body" -w '%{http_code}' "$URL/nobody204")
equal "$CODE" 204 '204 status'; equal "$(wc -c < "$TEMP/body" | tr -d ' ')" 0 '204 body'
if grep -qi '^content-length:' "$TEMP/head"; then fail '204 emitted Content-Length'; fi
CODE=$(request -sS -o "$TEMP/body" -w '%{http_code}' "$URL/boom")
BODY=$(cat "$TEMP/body"); equal "$CODE" 500 'throw status'; equal "$BODY" 'Internal Server Error' 'throw body'
request -sv "$URL/echo" --next --max-time 5 "$URL/echo" > "$TEMP/reuse-body" 2> "$TEMP/reuse-log" || fail 'keep-alive requests failed'
equal "$(cat "$TEMP/reuse-body")" 'GET /echoGET /echo' 'keep-alive bodies'
equal "$(grep -c '< HTTP/1.1 200' "$TEMP/reuse-log")" 2 'keep-alive statuses'
grep -qiE 're-?using existing.*connection' "$TEMP/reuse-log" || fail 'connection was not reused'
CODE=$(request -sS -o "$TEMP/body" -w '%{http_code}' "$URL/__quit"); BODY=$(cat "$TEMP/body")
equal "$CODE" 200 'quit status'; equal "$BODY" bye 'quit body'
EXITED=0
for _ in $(seq 1 50); do if ! kill -0 "$PID" 2>/dev/null; then EXITED=1; break; fi; sleep 0.1; done
equal "$EXITED" 1 'server exit timeout'
if ! wait "$PID"; then fail 'server exited nonzero'; fi
PID=
echo '[ajo] http PASS'
