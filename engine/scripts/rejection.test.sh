#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
if "$ENGINE" > "$TEMP/usage.out" 2> "$TEMP/usage.err"; then fail 'engine without an artifact exited zero'; else STATUS=$?; fi
equal "$STATUS" 1 'engine without an artifact exit status'
equal "$(cat "$TEMP/usage.err")" 'usage: ajo-engine <artifact-dir> [args...]' 'engine usage text'
[ ! -s "$TEMP/usage.out" ] || fail 'engine usage wrote stdout'
for FIXTURE in reject handled pool; do
	seal "$TEMP/$FIXTURE" runtime:net "rejection/$FIXTURE.js" || fail "$FIXTURE compile failed"
done
"$COMPILER" --input "$REPO/tests/fixtures/strip/descriptor.json" \
	--output "$TEMP/stripped-stack" || fail 'stripped stack fixture compile failed'
if timeout 10 "$ENGINE" "$TEMP/stripped-stack" > "$TEMP/stack.out" 2> "$TEMP/stack.err"; then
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
if timeout 10 "$ENGINE" "$TEMP/reject" > "$TEMP/reject.out" 2> "$TEMP/reject.err"; then
	fail 'unhandled rejection exited zero'
else STATUS=$?; fi
[ -n "$STATUS" ] && [ "$STATUS" -eq 1 ] || fail 'unhandled rejection did not exit 1 promptly'
grep -F 'unhandled' "$TEMP/reject.err" >/dev/null || fail 'unhandled rejection diagnostic missing'
grep -F 'boom' "$TEMP/reject.err" >/dev/null || fail 'rejection reason missing'
timeout 10 "$ENGINE" "$TEMP/handled" > "$TEMP/handled.out" 2> "$TEMP/handled.err" || fail 'handled rejection failed'
[ -s "$TEMP/handled.out" ] || fail 'handled rejection stdout was empty'
[ "$(cat "$TEMP/handled.out")" = ok ] || fail 'handled rejection stdout mismatch'
[ ! -s "$TEMP/handled.err" ] || fail 'handled rejection wrote stderr'
"$ENGINE" "$TEMP/pool" > "$TEMP/pool.out" 2> "$TEMP/pool.err" & PID=$!
wait_line "$TEMP/pool.out" ready "$PID" 'pool fixture'
THREADS=$(ls -1 "/proc/$PID/task" | wc -l)
[ -n "$THREADS" ] && [ "$THREADS" -eq 5 ] || fail "shared pool used $THREADS threads, expected 5"
wait "$PID" || fail 'pool fixture failed'
[ ! -s "$TEMP/pool.err" ] || fail 'pool fixture wrote stderr'
echo '[ajo] rejection and shared-pool tests passed'
