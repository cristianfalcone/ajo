#!/bin/sh
# Run a fixture and compare its stdout with the expected lines on stdin.
set -eu
LC_ALL=C
WORK=$1
FIXTURE=$2
NAME=$3
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d "/tmp/ajo-$NAME.XXXXXX")
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
cat > "$EXPECTED"
if ! "$WORK/bin/ajo-engine-compiler" "$FIXTURE" "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	fail 'fixture run failed'
fi
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'
echo "[ajo] $NAME tests passed"
