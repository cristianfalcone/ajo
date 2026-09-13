#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-abort.XXXXXX)
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p3/abort.js" "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	fail 'fixture run failed'
fi
printf '%s\n' \
	'1 true' \
	'2 true true true true true' \
	'3 true' \
	'4 true true' \
	'5 true true' \
	'6 true true true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'
echo '[ajo] abort tests passed'
