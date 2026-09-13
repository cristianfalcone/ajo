#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-verify.XXXXXX)
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p3/verify.js" "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	fail 'fixture run failed'
fi
printf '%s\n' \
	'1 true' '2 true' '3 true' '4 true' '5 true' '6 true' '7 true' '8 true' \
	'9 true' '10 true' '11 true' '12 true' '13 true' '14 true' '15 true' \
	'16 true' '17 true' '18 true' '19 true' '20 true' '21 true' '22 true' \
	'23 true' '24 true' '25 true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'
echo '[ajo] verify tests passed'
