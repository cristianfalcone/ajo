#!/bin/sh
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
for TOOL in ajoc ajo; do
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
printf '%s\n' 'outside' > "$OUTSIDE/secret.txt"
dd if=/dev/zero of="$ROOT/oversized.txt" bs=1024 count=1025 2>/dev/null
ln -s "$OUTSIDE" "$ROOT/link"
cp "$REPO/test/fs.js" "$TEMP/fs.js"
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
if ! "$WORK/bin/ajoc" --input "$TEMP/descriptor.json" --output "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
grep -F '"runtime:app"' "$ARTIFACT/manifest.json" > /dev/null || fail 'app capability was not inferred'
grep -F '"runtime:fs"' "$ARTIFACT/manifest.json" > /dev/null || fail 'fs capability was not inferred'
if ! "$WORK/bin/ajo" "$ARTIFACT" "$ROOT" "$OUTSIDE" "$ROOT/oversized.txt" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2
	fail 'fixture run failed'
fi
printf '%s\n' \
	'read true true' \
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
