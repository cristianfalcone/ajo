#!/bin/sh
# Upstream gates on the patched release build: NG's tests.conf with zero errors,
# then the full pinned test262 run, where any error outside OUR canonical
# snapshot, or a changed or fixed one, fails. Upstream's test262_errors.txt has
# environment-dependent message text, so the run uses scripts/test262.errors.txt.
# Usage: sh scripts/upstream.sh (inside the prepared builder)
# Requires scripts/build.sh release (or all) and /root/test262 at the manifest pin.
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
TEST262=/root/test262
RUNNER=$WORK/build-release/run-test262
fail() { echo "[ajo] [error] upstream: $1" >&2; exit 1; }
[ -x "$RUNNER" ] || fail 'run-test262 missing; run scripts/build.sh first'
sh "$REPO/scripts/test262.sh" "$REPO/scripts/test262.should-pass.tsv" "$TEST262" > /dev/null
cd "$WORK/src"

if ! "$RUNNER" -c tests.conf > "$WORK/tests.log" 2>&1; then
	tail -20 "$WORK/tests.log" >&2
	fail "tests.conf runner failed; log: $WORK/tests.log"
fi
RESULT=$(grep -E '^Result:' "$WORK/tests.log" | tail -1)
case "$RESULT" in
	"Result: 0/"*) echo "[ajo] upstream tests.conf PASS: $RESULT" ;;
	*)
		grep -E 'error:' "$WORK/tests.log" | head -20 >&2
		fail "tests.conf errors: $RESULT; log: $WORK/tests.log"
		;;
esac

ln -sfn "$TEST262" test262
cp "$REPO/scripts/test262.errors.txt" test262_errors.txt
if ! "$RUNNER" -m -c test262.conf -a > "$WORK/test262.log" 2>&1; then
	grep -E 'unexpected error|Result:' "$WORK/test262.log" | head -20 >&2
	fail "test262 differs from the recorded known failures; log: $WORK/test262.log"
fi
RESULT=$(grep -E 'Result:' "$WORK/test262.log" | tail -1)
echo "[ajo] upstream test262 PASS (no new, changed or fixed errors): $RESULT"
