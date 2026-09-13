#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || {
		echo "[ajo] [error] bin/$TOOL missing; run scripts/build.sh all" >&2
		exit 1
	}
done
TEMP=$(mktemp -d /tmp/ajo-smoke2.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout" ERR="$TEMP/stderr" EXPECTED="$TEMP/expected"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p2/timers.js" "$ARTIFACT"; then
	echo "[ajo] [error] compiler smoke compile failed" >&2
	exit 1
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	echo "[ajo] [error] ajo smoke execution failed" >&2
	cat "$ERR" >&2
	exit 1
fi
printf '%s\n' \
	'1 start' \
	'2 microtask' \
	'3 timer' \
	'4 now monotonic true' \
	'5 timer microtask' \
	'6 nested first' \
	'7 nested second' \
	'8 interval 1' \
	'9 interval 2' \
	'10 interval 3' \
	'11 now later true' \
	'12 done' > "$EXPECTED"
if [ ! -s "$OUT" ] || [ ! -s "$EXPECTED" ] || ! cmp -s "$EXPECTED" "$OUT"; then
	echo "[ajo] [error] smoke stdout mismatch" >&2
	exit 1
fi
echo "[ajo] smoke2 PASS"
