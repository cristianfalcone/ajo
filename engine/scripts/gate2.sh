#!/bin/sh
# Gate 2: full test262 against the pinned checkout and OUR canonical known-fails
# snapshot. Upstream's test262_errors.txt has environment-dependent message
# text, so the gate uses scripts/test262.errors.txt; new or changed errors fail.
# Usage: sh scripts/gate2.sh (inside the prepared builder)
# Requires scripts/build.sh release and /root/test262 at the VENDOR pin.
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
TEST262=/root/test262
[ -x "$WORK/build-release/run-test262" ] || {
	echo "[ajo] [error] run-test262 missing; run scripts/build.sh first" >&2
	exit 1
}
sh "$REPO/scripts/test262.sh" "$TEST262" "$REPO/scripts/test262.should-pass.tsv" > /dev/null
[ -f "$REPO/scripts/test262.errors.txt" ] || {
	echo "[ajo] [error] scripts/test262.errors.txt missing; regenerate the snapshot" >&2
	exit 1
}
cd "$WORK/src"
ln -sfn "$TEST262" test262
cp "$REPO/scripts/test262.errors.txt" test262_errors.txt
if "$WORK/build-release/run-test262" -m -c test262.conf -E -a > "$WORK/gate2.log" 2>&1; then
	RESULT=$(grep -E 'Result:' "$WORK/gate2.log" | tail -1)
	echo "[ajo] gate2: $RESULT"
	echo "[ajo] gate2 PASS (no new errors vs recorded known-fails)"
else
	echo "[ajo] [error] gate2 FAIL: new test262 errors; log: $WORK/gate2.log" >&2
	grep -E 'unexpected error|Result:' "$WORK/gate2.log" | head -20 >&2
	exit 1
fi
