#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-rejection.XXXXXX)
PID=
cleanup() {
	if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
		if kill "$PID" 2>/dev/null; then if wait "$PID" 2>/dev/null; then :; fi; fi
	fi
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
for FIXTURE in reject reject-handled reject-pool; do
	"$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p4/$FIXTURE.js" "$TEMP/$FIXTURE" || fail "$FIXTURE compile failed"
done
STACK_FIXTURE="$REPO/tests/fixtures/p6/strip"
"$WORK/bin/ajo-engine-compiler" --input "$STACK_FIXTURE/descriptor.json" \
	--output "$TEMP/stripped-stack" || fail 'stripped stack fixture compile failed'
if timeout 10 "$WORK/bin/ajo-engine" "$TEMP/stripped-stack" > "$TEMP/stack.out" 2> "$TEMP/stack.err"; then
	fail 'stripped stack fixture exited zero'
else STACK_STATUS=$?; fi
[ -n "$STACK_STATUS" ] && [ "$STACK_STATUS" -eq 1 ] || fail 'stripped stack fixture did not exit 1 promptly'
printf '%s\n' 'function sourceProbe() {' '    [native code]' '}' > "$TEMP/stack.expected"
[ -s "$TEMP/stack.out" ] && cmp -s "$TEMP/stack.expected" "$TEMP/stack.out" || fail 'stripped Function.toString fallback mismatch'
grep -F 'unhandled promise rejection' "$TEMP/stack.err" >/dev/null || fail 'stripped rejection diagnostic missing'
grep -F 'stripped stack boom' "$TEMP/stack.err" >/dev/null || fail 'stripped rejection reason missing'
grep -E 'at deepestFrame \(deep.js:10:[0-9]+\)' "$TEMP/stack.err" >/dev/null || fail 'stripped deepest stack frame missing location'
grep -E 'at middleFrame \(deep.js:6:[0-9]+\)' "$TEMP/stack.err" >/dev/null || fail 'stripped middle stack frame missing location'
grep -E 'at scheduledFrame \(entry.js:5:[0-9]+\)' "$TEMP/stack.err" >/dev/null || fail 'stripped caller stack frame missing location'
if timeout 10 "$WORK/bin/ajo-engine" "$TEMP/reject" > "$TEMP/reject.out" 2> "$TEMP/reject.err"; then
	fail 'unhandled rejection exited zero'
else STATUS=$?; fi
[ -n "$STATUS" ] && [ "$STATUS" -eq 1 ] || fail 'unhandled rejection did not exit 1 promptly'
grep -F 'unhandled' "$TEMP/reject.err" >/dev/null || fail 'unhandled rejection diagnostic missing'
grep -F 'boom' "$TEMP/reject.err" >/dev/null || fail 'rejection reason missing'
timeout 10 "$WORK/bin/ajo-engine" "$TEMP/reject-handled" > "$TEMP/handled.out" 2> "$TEMP/handled.err" || fail 'handled rejection failed'
[ -s "$TEMP/handled.out" ] || fail 'handled rejection stdout was empty'
[ "$(cat "$TEMP/handled.out")" = ok ] || fail 'handled rejection stdout mismatch'
[ ! -s "$TEMP/handled.err" ] || fail 'handled rejection wrote stderr'
"$WORK/bin/ajo-engine" "$TEMP/reject-pool" > "$TEMP/pool.out" 2> "$TEMP/pool.err" & PID=$!
TRIES=0
while ! grep -qx ready "$TEMP/pool.out" 2>/dev/null; do
	if ! kill -0 "$PID" 2>/dev/null; then if wait "$PID" 2>/dev/null; then :; fi; fail 'pool fixture exited early'; fi
	[ "$TRIES" -lt 50 ] || fail 'pool fixture did not become ready'
	TRIES=$((TRIES + 1)); sleep 0.1
done
THREADS=$(ls -1 "/proc/$PID/task" | wc -l)
[ -n "$THREADS" ] && [ "$THREADS" -eq 5 ] || fail "shared pool used $THREADS threads, expected 5"
wait "$PID" || fail 'pool fixture failed'; PID=
[ ! -s "$TEMP/pool.err" ] || fail 'pool fixture wrote stderr'
echo '[ajo] rejection and shared-pool tests passed'
