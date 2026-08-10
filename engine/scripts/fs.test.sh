#!/bin/sh
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-fs.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ROOT="$TEMP/root"
OUTSIDE="$TEMP/outside"
ARTIFACT="$TEMP/artifact"
mkdir "$ROOT" "$OUTSIDE"
printf '%s\n' 'alpha beta gamma' > "$ROOT/input.txt"
printf '\000\377\376\200A\n' > "$ROOT/binary.dat"
printf '%s\n' 'outside' > "$OUTSIDE/secret.txt"
dd if=/dev/zero of="$ROOT/oversized.txt" bs=1024 count=8193 2>/dev/null
ln -s "$OUTSIDE" "$ROOT/link"
cp "$REPO/tests/fs.js" "$TEMP/fs.js"
printf '%s\n' \
	'{' \
	'  "schema": 1,' \
	'  "entry": "fs.js",' \
	'  "modules": ["fs.js"],' \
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
grep -F '"runtime:app"' "$ARTIFACT/manifest.json" > /dev/null || fail 'app capability was not inferred'
grep -F '"runtime:fs"' "$ARTIFACT/manifest.json" > /dev/null || fail 'fs capability was not inferred'
TEXT_HASH=$(sha256sum "$ROOT/input.txt" | awk '{ print $1 }')
BINARY_HASH=$(sha256sum "$ROOT/binary.dat" | awk '{ print $1 }')
OVERSIZED_HASH=$(sha256sum "$ROOT/oversized.txt" | awk '{ print $1 }')
[ -n "$TEXT_HASH" ] && [ -n "$BINARY_HASH" ] && [ -n "$OVERSIZED_HASH" ] || fail 'fixture hashes were empty'
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" "$ROOT" "$OUTSIDE" "$ROOT/oversized.txt" "$TEXT_HASH" "$BINARY_HASH" "$OVERSIZED_HASH" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2
	fail 'fixture run failed'
fi
printf '%s\n' \
	'read true true' \
	'sha256 true true true' \
	'hash-confine true true true' \
	'stat true true true' \
	'statfs true' \
	'atomic true' \
	'confine true true true true true true' \
	'watch true true' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && [ -s "$TEMP/expected" ] || fail 'fixture output was empty'
cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'fixture stdout mismatch'
[ ! -s "$TEMP/stderr" ] || fail 'fixture wrote stderr'
[ "$(cat "$ROOT/atomic.txt")" = 'complete replacement' ] || fail 'atomic result was not fully visible'
echo '[ajo] fs tests passed'
