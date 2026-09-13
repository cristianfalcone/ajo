#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-argon2.XXXXXX)
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p3/argon2.js" "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	fail 'fixture run failed'
fi
printf '%s\n' \
	'1 true true true' \
	'2 true true' \
	'3 true true' \
	'4 true' \
	'5 true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'
echo '[ajo] argon2 tests passed'
