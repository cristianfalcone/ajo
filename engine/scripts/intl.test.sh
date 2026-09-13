#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
FIXTURES="$REPO/tests/intl-fixtures.json"
[ -s "$FIXTURES" ] || {
	echo '[ajo] [error] tests/intl-fixtures.json missing; run TZ=UTC node tests/intl-fixtures.gen.mjs' >&2
	exit 1
}
TEMP=$(mktemp -d /tmp/ajo-intl.XXXXXX)
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
sed '1s/^/export default /' "$FIXTURES" > "$TEMP/intl-fixtures.js" || fail 'fixture module generation failed'
cp "$REPO/tests/intl.js" "$TEMP/intl.js" || fail 'fixture copy failed'
if ! "$WORK/bin/ajo-engine-compiler" "$TEMP/intl.js" "$TEMP/artifact"; then fail 'fixture compile failed'; fi
if ! TZ=PST8PDT "$WORK/bin/ajo-engine" "$TEMP/artifact" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	fail 'fixture run failed'
fi
printf 'intl true\n' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && [ -s "$TEMP/expected" ] || fail 'fixture output was empty'
cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'fixture stdout mismatch'
[ ! -s "$TEMP/stderr" ] || fail 'fixture wrote stderr'
echo '[ajo] Intl tests passed'
