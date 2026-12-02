#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
ROOT="$TEMP/root"
OUTSIDE="$TEMP/outside"
ARTIFACT="$TEMP/artifact"
BYTE_LIMIT=8388608
DIRECTORY_ENTRY_LIMIT=4096
mkdir "$ROOT" "$OUTSIDE"
mkdir "$ROOT/listing" "$ROOT/crowded" "$ROOT/remove-directory"
printf '%s\n' 'alpha beta gamma' > "$ROOT/input.txt"
printf '\000\377\376\200A\n' > "$ROOT/binary.dat"
printf '%s' 'previous content that must not remain' > "$ROOT/atomic.bin"
printf '%s' 'remove me' > "$ROOT/remove.txt"
printf '%s' 'keep' > "$ROOT/create-existing.bin"
cp "$ROOT/create-existing.bin" "$TEMP/create-existing.expected"
printf '\000\001\376\377' > "$TEMP/created.expected"
printf '%s\n' 'outside' > "$OUTSIDE/secret.txt"
dd if=/dev/zero of="$ROOT/oversized.txt" bs=1024 count=$((BYTE_LIMIT / 1024 + 1)) 2>/dev/null
ln -s "$OUTSIDE" "$ROOT/link"
mkfifo "$ROOT/fifo"
ln -s "$ROOT/input.txt" "$ROOT/remove-link"
for NAME in zeta alpha Beta; do
	: > "$ROOT/listing/$NAME"
done
INDEX=0
while [ "$INDEX" -le "$DIRECTORY_ENTRY_LIMIT" ]; do
	: > "$ROOT/crowded/$INDEX"
	INDEX=$((INDEX + 1))
done
cp "$REPO/tests/fixtures/fs/fs.js" "$TEMP/fs.js"
descriptor fs.js "$ROOT" '' false > "$TEMP/descriptor.json"
if ! "$COMPILER" --input "$TEMP/descriptor.json" --output "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
grep -F '"runtime:app"' "$ARTIFACT/manifest.json" > /dev/null || fail 'app capability was not inferred'
grep -F '"runtime:fs"' "$ARTIFACT/manifest.json" > /dev/null || fail 'fs capability was not inferred'
grep -F '"runtime:sqlite"' "$ARTIFACT/manifest.json" > /dev/null || fail 'sqlite capability was not inferred'
TEXT_HASH=$(sha256sum "$ROOT/input.txt" | awk '{ print $1 }')
BINARY_HASH=$(sha256sum "$ROOT/binary.dat" | awk '{ print $1 }')
OVERSIZED_HASH=$(sha256sum "$ROOT/oversized.txt" | awk '{ print $1 }')
[ -n "$TEXT_HASH" ] && [ -n "$BINARY_HASH" ] && [ -n "$OVERSIZED_HASH" ] || fail 'fixture hashes were empty'
# The engine holds SIGTERM for its loop, so a blocked open is only cut by KILL.
if ! timeout -s KILL 60 "$ENGINE" "$ARTIFACT" "$ROOT" "$OUTSIDE" \
	"$ROOT/oversized.txt" "$TEXT_HASH" "$BINARY_HASH" "$OVERSIZED_HASH" \
	"$BYTE_LIMIT" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2
	fail 'fixture run failed'
fi
printf '%s\n' \
	'read true true true' \
	'bytes true true true true' \
	'bytes-reject true true true true true' \
	'sha256 true true true' \
	'hash-confine true true true' \
	'stat true true true' \
	'statfs true' \
	'atomic true true' \
	'confine true true true true true true true true' \
	'directory true true' \
	'directory-reject true true true true' \
	'mkdir true true' \
	'mkdir-reject true true true' \
	'remove true true' \
	'remove-reject true true true true' \
	'create true' \
	'create-reject true true true true true true true' \
	'pages-identical true true true true' \
	'pages-single true true true' \
	'pages-size true true true true' \
	'pages-integrity true true true true true' \
	'fifo true true true true true true' \
	'watch true true' > "$TEMP/expected"
expect_output "$TEMP/expected" "$TEMP/stdout" "$TEMP/stderr" fixture
[ "$(cat "$ROOT/atomic.txt")" = 'complete replacement' ] || fail 'atomic result was not fully visible'
[ "$(sha256sum "$ROOT/atomic.bin" | awk '{ print $1 }')" = "$BINARY_HASH" ] || fail 'binary atomic result was partial'
[ -d "$ROOT/made" ] || fail 'created directory was absent'
MADE_MODE=$(stat -c '%a' "$ROOT/made") || fail 'cannot inspect created directory mode'
[ -n "$MADE_MODE" ] || fail 'created directory mode was empty'
[ "$MADE_MODE" = 700 ] || fail 'created directory mode was not 0700'
[ ! -e "$ROOT/remove.txt" ] || fail 'removed file remained visible'
[ -d "$ROOT/remove-directory" ] || fail 'removeFile removed a directory'
[ -L "$ROOT/remove-link" ] || fail 'removeFile removed a symlink'
[ -s "$TEMP/create-existing.expected" ] && [ -s "$ROOT/create-existing.bin" ] || fail 'create-only fixture was empty'
cmp -s "$TEMP/create-existing.expected" "$ROOT/create-existing.bin" || fail 'create-only write modified an existing file'
[ -s "$TEMP/created.expected" ] && [ -s "$ROOT/created.bin" ] || fail 'created byte fixture was empty'
cmp -s "$TEMP/created.expected" "$ROOT/created.bin" || fail 'created byte file content deviated'
CREATED_MODE=$(stat -c '%a' "$ROOT/created.bin") || fail 'cannot inspect created byte file mode'
[ -n "$CREATED_MODE" ] || fail 'created byte file mode was empty'
[ "$CREATED_MODE" = 600 ] || fail 'created byte file mode was not 0600'
[ ! -e "$ROOT/create-oversized.bin" ] || fail 'oversized create left a destination'
LEFTOVER=$(find "$ROOT" -maxdepth 1 -name '.ajo-*.tmp' -print -quit) || fail 'cannot inspect atomic temporary files'
[ -z "$LEFTOVER" ] || fail 'atomic temporary file remained visible'
echo '[ajo] fs tests passed'
