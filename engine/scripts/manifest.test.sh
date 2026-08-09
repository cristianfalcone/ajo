#!/bin/sh
set -eu
LC_ALL=C
unset AJO_DATA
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
expect_build_fail() {
	LABEL=$1 DESCRIPTOR=$2 EXPECTED=$3
	if "$WORK/bin/ajoc" --input "$DESCRIPTOR" --output "$TEMP/rejected" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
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
sed 's/"schema": 2/"schema": 1/' "$SCHEMA/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$SCHEMA/manifest.json"; expect_fail 'schema mismatch' "$SCHEMA" 'schema'
CAP="$TEMP/capability"
if ! "$WORK/bin/ajoc" "$REPO/tests/fixtures/p4/capability.js" "$CAP"; then
	fail 'capability fixture compile failed'
fi
grep -F '"runtime:sqlite"' "$CAP/manifest.json" > /dev/null || fail 'ajoc omitted direct capability'
sed 's/, "runtime:sqlite"//g' "$CAP/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$CAP/manifest.json"; expect_fail 'undeclared import' "$CAP" 'undeclared'
FIXTURE="$REPO/tests/fixtures/p4/schema2"
SCHEMA2="$TEMP/schema2"
if ! "$WORK/bin/ajoc" --input "$FIXTURE/descriptor.json" --output "$SCHEMA2"; then
	fail 'descriptor build failed'
fi
grep -F '"runtime:app"' "$SCHEMA2/manifest.json" > /dev/null || fail 'descriptor omitted inferred capability'
grep -F '"runtime:net"' "$SCHEMA2/manifest.json" > /dev/null || fail 'descriptor omitted explicit capability'
[ -f "$SCHEMA2/client/index.html" ] && [ -f "$SCHEMA2/client/assets/tiny.txt" ] || fail 'client copy incomplete'
if ! "$WORK/bin/ajo" "$SCHEMA2" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'descriptor artifact failed'
fi
printf '%s\n' 'schema2 42 true' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'descriptor stdout mismatch'
ASSET_TAMPER="$TEMP/asset-tamper"; cp -R "$SCHEMA2" "$ASSET_TAMPER"
printf 'X' | dd of="$ASSET_TAMPER/client/index.html" bs=1 count=1 conv=notrunc 2>/dev/null
expect_fail 'tampered client asset' "$ASSET_TAMPER" 'client/index.html'
ASSET_MISSING="$TEMP/asset-missing"; cp -R "$SCHEMA2" "$ASSET_MISSING"; rm "$ASSET_MISSING/client/assets/tiny.txt"
expect_fail 'missing client asset' "$ASSET_MISSING" 'client/assets/tiny.txt'
MIGRATION="$TEMP/migration"; cp -R "$SCHEMA2" "$MIGRATION"
sed 's|"module": "server/migrations/0001.js"|"module": "server/migrations/missing.js"|' "$MIGRATION/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$MIGRATION/manifest.json"; expect_fail 'missing migration module' "$MIGRATION" 'migration'
DATA="$TEMP/data"; cp -R "$SCHEMA2" "$DATA"
sed 's/"required": false/"required": true/' "$DATA/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$DATA/manifest.json"; expect_fail 'missing data root' "$DATA" 'data'
NO_NET="$TEMP/no-net"
if ! "$WORK/bin/ajoc" --input "$FIXTURE/no-net.json" --output "$NO_NET"; then fail 'no-net build failed'; fi
expect_fail 'undeclared fetch' "$NO_NET" 'undeclared'
# A listed module the static graph never imports compiles as an extra root
# (kit route chunks are reached only through literal dynamic imports).
EXTRA="$TEMP/extra"
if ! "$WORK/bin/ajoc" --input "$FIXTURE/unused.json" --output "$EXTRA"; then fail 'multi-root build failed'; fi
grep -F '"server/unused.js"' "$EXTRA/manifest.json" > /dev/null || fail 'multi-root chunk missing from manifest'
expect_build_fail 'unlisted graph module' "$FIXTURE/missing.json" './chunks/a.js'
AUTH_ROOT="$TEMP/authority-root"
AUTH_PIPE="$TEMP/authority.pipe"
AUTH_SOURCE="$TEMP/authority-source"
AUTHORITY="$TEMP/authority"
mkdir "$AUTH_ROOT" "$AUTH_SOURCE"
cp "$REPO/test/authority.js" "$AUTH_SOURCE/authority.js"
printf '%s\n' \
	'{' \
	'  "schema": 1,' \
	'  "entry": "authority.js",' \
	'  "modules": ["authority.js"],' \
	'  "migrations": [],' \
	'  "env": {"required": [], "optional": []},' \
	'  "data": {"required": false},' \
	"  \"fs\": {\"roots\": [\"$AUTH_ROOT\"]}," \
	"  \"ipc\": {\"pipes\": [\"$AUTH_PIPE\"]}," \
	'  "capabilities": []' \
	'}' > "$AUTH_SOURCE/descriptor.json"
if ! "$WORK/bin/ajoc" --input "$AUTH_SOURCE/descriptor.json" --output "$AUTHORITY"; then
	fail 'authority descriptor build failed'
fi
grep -F '"runtime:fs"' "$AUTHORITY/manifest.json" > /dev/null || fail 'descriptor omitted inferred fs capability'
grep -F '"runtime:ipc"' "$AUTHORITY/manifest.json" > /dev/null || fail 'descriptor omitted inferred ipc capability'
if ! "$WORK/bin/ajo" "$AUTHORITY" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'declared authority artifact failed'
fi
printf '%s\n' 'authority function function' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'authority stdout mismatch'
[ ! -s "$TEMP/stderr" ] || fail 'authority artifact wrote stderr'
NO_FS_ROOT="$TEMP/no-fs-root"; cp -R "$AUTHORITY" "$NO_FS_ROOT"
sed "s|\"fs\": { \"roots\": \[ \"$AUTH_ROOT\" \] }|\"fs\": { \"roots\": [] }|" "$NO_FS_ROOT/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$NO_FS_ROOT/manifest.json"; expect_fail 'undeclared fs roots' "$NO_FS_ROOT" 'declared roots'
NO_IPC_PIPE="$TEMP/no-ipc-pipe"; cp -R "$AUTHORITY" "$NO_IPC_PIPE"
sed "s|\"ipc\": { \"pipes\": \[ \"$AUTH_PIPE\" \] }|\"ipc\": { \"pipes\": [] }|" "$NO_IPC_PIPE/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$NO_IPC_PIPE/manifest.json"; expect_fail 'undeclared ipc pipes' "$NO_IPC_PIPE" 'declared pipe paths'
NO_FS_CAP="$TEMP/no-fs-cap"; cp -R "$AUTHORITY" "$NO_FS_CAP"
sed 's/"runtime:fs", //g; s/, "runtime:fs"//g' "$NO_FS_CAP/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$NO_FS_CAP/manifest.json"; expect_fail 'missing fs capability union' "$NO_FS_CAP" 'undeclared capability'
NO_IPC_CAP="$TEMP/no-ipc-cap"; cp -R "$AUTHORITY" "$NO_IPC_CAP"
sed 's/, "runtime:ipc"//g' "$NO_IPC_CAP/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$NO_IPC_CAP/manifest.json"; expect_fail 'missing ipc capability union' "$NO_IPC_CAP" 'undeclared capability'
BAD_FS_ROOT="$TEMP/bad-fs-root"; cp -R "$AUTHORITY" "$BAD_FS_ROOT"
sed "s|\"$AUTH_ROOT\"|\"$AUTH_ROOT/..\"|" "$BAD_FS_ROOT/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$BAD_FS_ROOT/manifest.json"; expect_fail 'unsafe fs root declaration' "$BAD_FS_ROOT" 'fs roots'
MISSING_FS_ROOT="$TEMP/missing-fs-root"; cp -R "$AUTHORITY" "$MISSING_FS_ROOT"
sed "s|\"$AUTH_ROOT\"|\"$AUTH_ROOT/missing\"|" "$MISSING_FS_ROOT/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$MISSING_FS_ROOT/manifest.json"; expect_fail 'unavailable fs root declaration' "$MISSING_FS_ROOT" 'fs roots'
BAD_IPC_PIPE="$TEMP/bad-ipc-pipe"; cp -R "$AUTHORITY" "$BAD_IPC_PIPE"
sed "s|\"$AUTH_PIPE\"|\"$TEMP/../authority.pipe\"|" "$BAD_IPC_PIPE/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$BAD_IPC_PIPE/manifest.json"; expect_fail 'unsafe ipc pipe declaration' "$BAD_IPC_PIPE" 'ipc pipes'
sed "s|\"$AUTH_ROOT\"|\"$AUTH_ROOT/..\"|" "$AUTH_SOURCE/descriptor.json" > "$AUTH_SOURCE/bad-fs.json"
expect_build_fail 'unsafe descriptor fs root' "$AUTH_SOURCE/bad-fs.json" 'fs roots'
sed "s|\"$AUTH_PIPE\"|\"$TEMP/../authority.pipe\"|" "$AUTH_SOURCE/descriptor.json" > "$AUTH_SOURCE/bad-ipc.json"
expect_build_fail 'unsafe descriptor ipc pipe' "$AUTH_SOURCE/bad-ipc.json" 'ipc pipes'
echo '[ajo] manifest tests passed'
