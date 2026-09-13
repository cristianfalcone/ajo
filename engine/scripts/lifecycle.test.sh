#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-lifecycle.XXXXXX)
PID= CURL_PID=
cleanup() {
	for CHILD in "$CURL_PID" "$PID"; do
		if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then
			if kill "$CHILD" 2>/dev/null; then if wait "$CHILD" 2>/dev/null; then :; fi; fi
		fi
	done
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
equal() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" = "$2" ] || fail "$3"; }
count() { awk -v line="$2" '$0 == line { count++ } END { print count + 0 }' "$1"; }
wait_for() {
	for _ in $(seq 1 50); do
		if grep -qx "$2" "$1" 2>/dev/null; then return; fi
		kill -0 "$PID" 2>/dev/null || fail "$3: server exited"
		sleep 0.1
	done
	fail "$3: timeout"
}
ARTIFACT="$TEMP/artifact" OUT="$TEMP/stdout" ERR="$TEMP/stderr"
"$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p2/app.js" "$ARTIFACT" || fail 'fixture compile failed'
AJO_TEST_VAR=hello "$WORK/bin/ajo-engine" "$ARTIFACT" first second > "$OUT" 2> "$ERR" & PID=$!
wait_for "$OUT" listening 'clean startup'
equal "$(count "$OUT" 'root true')" 1 'app.root was not a present string'
equal "$(count "$OUT" 'env hello')" 1 'app.env did not return AJO_TEST_VAR'
equal "$(count "$OUT" 'argv first,second')" 1 'app.argv did not contain launch arguments'
equal "$(count "$OUT" 'data true')" 1 'app.data was not undefined without AJO_DATA'
equal "$(count "$OUT" 'hostname true')" 1 'app.hostname did not return a non-empty string'
equal "$(count "$OUT" 'uptime true')" 1 'app.uptimeSeconds did not return process uptime'
equal "$(count "$OUT" 'rss true')" 1 'app.rssBytes did not return current RSS'
curl --max-time 5 -sS -o "$TEMP/slow-body" -w '%{http_code}' http://127.0.0.1:8124/slow > "$TEMP/slow-code" 2> "$TEMP/slow-error" & CURL_PID=$!
wait_for "$OUT" 'slow start' 'slow request'
kill -TERM "$PID" || fail 'SIGTERM delivery failed'
if wait "$CURL_PID"; then :; else fail 'in-flight slow request failed during drain'; fi
CURL_PID=
equal "$(cat "$TEMP/slow-code")" 200 'in-flight slow request status'
equal "$(cat "$TEMP/slow-body")" 'slow ok' 'in-flight slow request body'
if wait "$PID"; then STATUS=0; else STATUS=$?; fi
PID=
equal "$STATUS" 0 'clean shutdown exit status'
equal "$(count "$OUT" 'shutdown ok')" 1 'shutdown callback did not run exactly once'
: > "$OUT"; : > "$ERR"
AJO_TEST_VAR=hello AJO_SHUTDOWN_MS=500 "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR" & PID=$!
wait_for "$OUT" listening 'deadline startup'
curl --max-time 5 -sS -N http://127.0.0.1:8124/stuck > "$TEMP/stuck-body" 2> "$TEMP/stuck-error" & CURL_PID=$!
wait_for "$OUT" 'stuck start' 'stuck SSE request'
kill -TERM "$PID" || fail 'deadline SIGTERM delivery failed'
EXITED=0
for _ in $(seq 1 30); do if ! kill -0 "$PID" 2>/dev/null; then EXITED=1; break; fi; sleep 0.1; done
equal "$EXITED" 1 'server exceeded shutdown deadline allowance'
if wait "$PID"; then STATUS=0; else STATUS=$?; fi
PID=
equal "$STATUS" 2 'shutdown deadline exit status'
equal "$(count "$ERR" '[ajo] [error] shutdown deadline exceeded')" 1 'shutdown deadline message'
# The forced deadline teardown is already proven by exit 2 + the deadline
# message above. The stuck SSE curl is not asserted on: an SSE stream is
# close-delimited, so a forced connection close is a clean EOF to curl and
# indistinguishable from a normal end. Just reap it.
wait "$CURL_PID" 2>/dev/null || true
CURL_PID=
equal "$(count "$OUT" 'shutdown ok')" 1 'deadline shutdown callback did not run exactly once'
if AJO_DATA="$TEMP/missing" "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then STATUS=0; else STATUS=$?; fi
equal "$STATUS" 1 'invalid AJO_DATA exit status'
equal "$(count "$ERR" '[ajo] [error] InternalError: AJO_DATA must name an existing directory')" 1 'invalid AJO_DATA message'
echo '[ajo] lifecycle PASS'
