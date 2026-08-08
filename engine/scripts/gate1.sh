#!/bin/sh
# Gate 1: engine unit/local tests (NG tests.conf) on the release build.
# Usage: wsl.exe -d ajo-builder -- sh /work/ajo-js/scripts/gate1.sh
# Requires scripts/build.sh release (or all) to have run.
set -eu
LC_ALL=C
WORK=/root/ajo
[ -x "$WORK/build-release/run-test262" ] || {
	echo "[ajo] [error] run-test262 missing; run scripts/build.sh first" >&2
	exit 1
}
cd "$WORK/src"
"$WORK/build-release/run-test262" -c tests.conf > "$WORK/gate1.log" 2>&1 || {
	echo "[ajo] [error] gate1 runner failed; log tail:" >&2
	tail -20 "$WORK/gate1.log" >&2
	exit 1
}
RESULT=$(grep -E '^Result:' "$WORK/gate1.log" | tail -1)
echo "[ajo] gate1: $RESULT"
case "$RESULT" in
	"Result: 0/"*) echo "[ajo] gate1 PASS" ;;
	*)
		echo "[ajo] [error] gate1 FAIL; log: $WORK/gate1.log" >&2
		grep -E 'error:' "$WORK/gate1.log" | head -20 >&2
		exit 1
		;;
esac
