#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-crypto.XXXXXX)
cleanup() {
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
ROOT="$TEMP/root"
OUTSIDE="$TEMP/outside"
AGE_CHUNK_BYTES=$(awk '
	/^#define AJO_AGE_CHUNK_BYTES / {
		if (++matches != 1 || NF != 3 || $3 !~ /^[0-9]+$/) { exit 1 }
		print $3
	}
	END { if (matches != 1) { exit 1 } }
' "$REPO/src/age.c") || fail 'cannot read the age chunk size'
[ -n "$AGE_CHUNK_BYTES" ] || fail 'age chunk size was empty'
[ "$AGE_CHUNK_BYTES" -eq 65536 ] || fail 'age chunk size deviated from the 65536-byte v1 boundary'
MULTI_BYTES=$((AGE_CHUNK_BYTES * 3 + 3392))
mkdir "$ROOT" "$OUTSIDE"
: > "$ROOT/empty"
printf '%s' '1234567890123456789012345678901' > "$ROOT/short"
dd if=/dev/zero of="$ROOT/boundary" bs="$AGE_CHUNK_BYTES" count=1 2>/dev/null
dd if=/dev/zero of="$ROOT/multi" bs="$MULTI_BYTES" count=1 2>/dev/null
printf '%s' 'outside' > "$OUTSIDE/secret"
cp "$REPO/tests/crypto.js" "$TEMP/crypto.js"
printf '%s\n' \
	'{' \
	'  "schema": 1,' \
	'  "entry": "crypto.js",' \
	'  "modules": ["crypto.js"],' \
	'  "migrations": [],' \
	'  "env": {"required": [], "optional": []},' \
	'  "data": {"required": false},' \
	"  \"fs\": {\"roots\": [\"$ROOT\"]}," \
	'  "ipc": {"pipes": []},' \
	'  "capabilities": []' \
	'}' > "$TEMP/descriptor.json"
if ! "$WORK/bin/ajo-engine-compiler" --input "$TEMP/descriptor.json" --output "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" "$ROOT" "$OUTSIDE" \
	"$AGE_CHUNK_BYTES" > "$OUT" 2> "$ERR"; then
	cat "$ERR" >&2
	fail 'fixture run failed'
fi
printf '%s\n' \
	'1 true' \
	'2 true' \
	'3 true' \
	'4 true true true' \
	'5 true true true' \
	'6 true true true' \
	'7 true' \
	'8 true' \
	'9 true true true' \
	'10 true true true true' \
	'11 true true true true true' \
	'12 true' \
	'13 true true true' \
	'14 true true' \
	'15 true true' \
	'16 true true true true' \
	'17 true true true' \
	'18 true' \
	'19 true' \
	'20 true' \
	'21 true true true true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'

AGE_TOOL=
if [ -n "${AGE_BIN:-}" ]; then
	[ -x "$AGE_BIN" ] || fail 'AGE_BIN is not executable'
	AGE_TOOL=$AGE_BIN
elif command -v age > /dev/null 2>&1; then
	AGE_TOOL=$(command -v age)
fi
if [ -n "$AGE_TOOL" ]; then
	printf '%s\n' 'AGE-SECRET-KEY-1GFPYYSJZGFPYYSJZGFPYYSJZGFPYYSJZGFPYYSJZGFPYYSJZGFPQ4EGAEX' > "$TEMP/identity.txt"
	for NAME in empty short boundary multi; do
		if ! "$AGE_TOOL" --decrypt --identity "$TEMP/identity.txt" "$ROOT/$NAME.age" > "$TEMP/$NAME.clear"; then
			fail "official age could not decrypt $NAME fixture"
		fi
		cmp -s "$ROOT/$NAME" "$TEMP/$NAME.clear" || fail "official age plaintext mismatch for $NAME"
	done
else
	echo '[ajo] [warning] official age unavailable; interoperability check skipped' >&2
fi
echo '[ajo] crypto tests passed'
