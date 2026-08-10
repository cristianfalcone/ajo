#!/bin/sh
# Gate 2: full test262 against the pinned checkout and OUR canonical known-fails
# snapshot. Upstream's test262_errors.txt has environment-dependent message
# text, so the gate uses scripts/test262.errors.txt; new or changed errors fail.
# Rationale: docs/decisions.md: canonical-test262-snapshot.
# Usage: wsl.exe -d ajo-builder -- sh /work/ajo-js/scripts/gate2.sh
# Requires scripts/build.sh release and /root/test262 at the VENDOR pin.
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
[ -x "$WORK/build-release/run-test262" ] || {
	echo "[ajo] [error] run-test262 missing; run scripts/build.sh first" >&2
	exit 1
}
[ -d /root/test262/test ] || {
	echo "[ajo] [error] /root/test262 missing; fetch the pinned checkout" >&2
	exit 1
}
[ -f "$REPO/scripts/test262.errors.txt" ] || {
	echo "[ajo] [error] scripts/test262.errors.txt missing; regenerate the snapshot" >&2
	exit 1
}
cd "$WORK/src"
ln -sfn /root/test262 test262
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
