#!/bin/sh
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
for TOOL in ajoc ajo; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-sqlite.XXXXXX)
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
DATA="$TEMP/data"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
mkdir "$DATA"
if ! "$WORK/bin/ajoc" "$REPO/tests/fixtures/p3/sqlite.js" "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! AJO_DATA="$DATA" "$WORK/bin/ajo" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	fail 'fixture run failed'
fi
printf '%s\n' \
	'1 true true true' \
	'2 true true' \
	'3 true true' \
	'4 true true' \
	'5 true' \
	'6 true' \
	'7 true' \
	'8 true true' \
	'9 true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'
if ! AJO_DATA="$DATA" "$WORK/bin/ajo" "$ARTIFACT" verify > "$OUT" 2> "$ERR"; then
	fail 'persistence run failed'
fi
printf '%s\n' 'persist true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'persistence output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'WAL database did not persist'
[ ! -s "$ERR" ] || fail 'persistence run wrote stderr'
echo '[ajo] sqlite tests passed'
