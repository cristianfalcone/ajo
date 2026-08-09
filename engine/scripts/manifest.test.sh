#!/bin/sh
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
for TOOL in ajoc ajo; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-manifest.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
expect_fail() {
	LABEL=$1 ARTIFACT=$2 EXPECTED=$3
	if "$WORK/bin/ajo" "$ARTIFACT" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
		fail "$LABEL was accepted"
	else
		STATUS=$?
	fi
	[ "$STATUS" -eq 1 ] || fail "$LABEL exited $STATUS instead of 1"
	[ -s "$TEMP/stderr" ] || fail "$LABEL had no error message"
	grep -F "$EXPECTED" "$TEMP/stderr" > /dev/null || {
		cat "$TEMP/stderr" >&2; fail "$LABEL reported the wrong error"
	}
}
BASE="$TEMP/base"
if ! "$WORK/bin/ajoc" "$REPO/tests/fixtures/p4/main.js" "$BASE"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo" "$BASE" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'intact artifact failed'
fi
printf '%s\n' 'manifest 42' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'intact stdout mismatch'
[ ! -s "$TEMP/stderr" ] || fail 'intact artifact wrote stderr'
CHUNK=$(sed -n '/"file": / { s/.*"file": "\([^"]*\)".*/\1/; p; q; }' "$BASE/manifest.json")
NAME=$(sed -n '/"name": / { s/.*"name": "\([^"]*\)".*/\1/; p; q; }' "$BASE/manifest.json")
[ -n "$CHUNK" ] && [ -n "$NAME" ] || fail 'manifest chunk fields missing'
HASH="$TEMP/hash"; cp -R "$BASE" "$HASH"
FIRST=$(od -An -tu1 -N1 "$HASH/$CHUNK")
if [ "$FIRST" -eq 0 ]; then printf '\001'; else printf '\000'; fi > "$TEMP/byte"
dd if="$TEMP/byte" of="$HASH/$CHUNK" bs=1 count=1 conv=notrunc 2>/dev/null
expect_fail 'tampered chunk' "$HASH" "$NAME"
ENGINE="$TEMP/engine"; cp -R "$BASE" "$ENGINE"
sed 's/"engine": "[^"]*"/"engine": "wrong"/' "$ENGINE/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$ENGINE/manifest.json"; expect_fail 'engine mismatch' "$ENGINE" 'engine'
MISSING="$TEMP/missing"; cp -R "$BASE" "$MISSING"; rm "$MISSING/$CHUNK"
expect_fail 'missing chunk' "$MISSING" "$NAME"
SCHEMA="$TEMP/schema"; cp -R "$BASE" "$SCHEMA"
sed 's/"schema": 1/"schema": 2/' "$SCHEMA/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$SCHEMA/manifest.json"; expect_fail 'schema mismatch' "$SCHEMA" 'schema'
CAP="$TEMP/capability"
if ! "$WORK/bin/ajoc" "$REPO/tests/fixtures/p4/capability.js" "$CAP"; then
	fail 'capability fixture compile failed'
fi
grep -F '"runtime:sqlite"' "$CAP/manifest.json" > /dev/null || fail 'ajoc omitted direct capability'
sed 's/"runtime:sqlite"//g' "$CAP/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$CAP/manifest.json"; expect_fail 'undeclared import' "$CAP" 'undeclared'
echo '[ajo] manifest tests passed'
