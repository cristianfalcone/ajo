#!/bin/sh
set -eu
LC_ALL=C
unset AJO_DATA
# The schema2 fixture declares NODE_ENV required; the engine now enforces
# required env at startup, so every schema2 run needs it in the environment.
NODE_ENV=production; export NODE_ENV
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-manifest.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
chunk_bytes() {
	DIRECTORY=$1 TOTAL=0 FOUND=0
	for FILE in "$DIRECTORY"/chunk-*.bin; do
		[ -f "$FILE" ] || return 1
		BYTES=$(wc -c < "$FILE") || return 1
		case "$BYTES" in ''|*[!0-9]*) return 1 ;; esac
		TOTAL=$((TOTAL + BYTES)); FOUND=1
	done
	[ "$FOUND" -eq 1 ] || return 1
	printf '%s\n' "$TOTAL"
}
expect_fail() {
	LABEL=$1 ARTIFACT=$2 EXPECTED=$3
	if "$WORK/bin/ajo-engine" "$ARTIFACT" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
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
	if "$WORK/bin/ajo-engine-compiler" --input "$DESCRIPTOR" --output "$TEMP/rejected" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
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
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p4/main.js" "$BASE"; then
	fail 'fixture compile failed'
fi
if ! "$WORK/bin/ajo-engine" "$BASE" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'intact artifact failed'
fi
printf '%s\n' 'manifest 42' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'intact stdout mismatch'
[ ! -s "$TEMP/stderr" ] || fail 'intact artifact wrote stderr'
STRIP_FIXTURE="$REPO/tests/fixtures/p6/strip"
SOURCE_ARTIFACT="$TEMP/source-artifact"
STRIPPED_ARTIFACT="$TEMP/stripped-artifact"
STRIPPED_AGAIN="$TEMP/stripped-again"
# Production sealing strips source by default; --keep-source is the debug seal.
if ! "$WORK/bin/ajo-engine-compiler" --keep-source --input "$STRIP_FIXTURE/descriptor.json" --output "$SOURCE_ARTIFACT"; then
	fail 'source-preserving fixture build failed'
fi
if ! "$WORK/bin/ajo-engine-compiler" --input "$STRIP_FIXTURE/descriptor.json" --output "$STRIPPED_ARTIFACT"; then
	fail 'stripped fixture build failed'
fi
if ! "$WORK/bin/ajo-engine-compiler" --input "$STRIP_FIXTURE/descriptor.json" --output "$STRIPPED_AGAIN"; then
	fail 'stripped fixture reseal failed'
fi
SOURCE_BYTES=$(chunk_bytes "$SOURCE_ARTIFACT") || fail 'cannot count source-bearing chunks'
STRIPPED_BYTES=$(chunk_bytes "$STRIPPED_ARTIFACT") || fail 'cannot count stripped chunks'
[ -n "$SOURCE_BYTES" ] && [ -n "$STRIPPED_BYTES" ] || fail 'strip byte counts are empty'
[ "$STRIPPED_BYTES" -lt "$SOURCE_BYTES" ] || fail 'strip-source did not reduce fixture bytecode'
if ! diff -r "$STRIPPED_ARTIFACT" "$STRIPPED_AGAIN" > "$TEMP/strip-determinism.diff"; then
	cat "$TEMP/strip-determinism.diff" >&2
	fail 'stripped reseals are not byte-identical'
fi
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
sed 's/"schema": 3/"schema": 2/' "$SCHEMA/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$SCHEMA/manifest.json"; expect_fail 'schema mismatch' "$SCHEMA" 'schema'
SCAN_TAMPER="$TEMP/scan-tamper"; cp -R "$BASE" "$SCAN_TAMPER"
printf '\n' >> "$SCAN_TAMPER/scan.json"
expect_fail 'tampered scan sidecar' "$SCAN_TAMPER" 'scan sidecar'
EVIDENCE_SHAPE="$TEMP/evidence-shape"; cp -R "$BASE" "$EVIDENCE_SHAPE"
sed 's/"uncertainty":/"unknown":/' "$EVIDENCE_SHAPE/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$EVIDENCE_SHAPE/manifest.json"
expect_fail 'invalid evidence shape' "$EVIDENCE_SHAPE" 'evidence'
EVIDENCE_ORDER="$TEMP/evidence-order"; cp -R "$BASE" "$EVIDENCE_ORDER"
sed 's/"globals": \["console"\]/"globals": ["console", "console"]/' \
	"$EVIDENCE_ORDER/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$EVIDENCE_ORDER/manifest.json"
expect_fail 'unsorted evidence list' "$EVIDENCE_ORDER" 'evidence globals'
FEATURE_COVER="$TEMP/feature-cover"; cp -R "$BASE" "$FEATURE_COVER"
sed 's/, "weakref-finalization-registry"//' "$FEATURE_COVER/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$FEATURE_COVER/manifest.json"
expect_fail 'incomplete feature states' "$FEATURE_COVER" 'cover each feature'
CAP="$TEMP/capability"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p4/capability.js" "$CAP"; then
	fail 'capability fixture compile failed'
fi
grep -F '"runtime:sqlite"' "$CAP/manifest.json" > /dev/null || fail 'compiler omitted direct capability'
sed 's/, "runtime:sqlite"//g' "$CAP/manifest.json" > "$TEMP/manifest"
mv "$TEMP/manifest" "$CAP/manifest.json"; expect_fail 'undeclared import' "$CAP" 'undeclared'
FIXTURE="$REPO/tests/fixtures/p4/schema2"
SCHEMA2="$TEMP/schema2"
if ! "$WORK/bin/ajo-engine-compiler" --input "$FIXTURE/descriptor.json" --output "$SCHEMA2"; then
	fail 'descriptor build failed'
fi
grep -F '"runtime:app"' "$SCHEMA2/manifest.json" > /dev/null || fail 'descriptor omitted inferred capability'
grep -F '"runtime:net"' "$SCHEMA2/manifest.json" > /dev/null || fail 'descriptor omitted explicit capability'
[ -f "$SCHEMA2/client/index.html" ] && [ -f "$SCHEMA2/client/assets/tiny.txt" ] || fail 'client copy incomplete'
if ! "$WORK/bin/ajo-engine" "$SCHEMA2" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'descriptor artifact failed'
fi
printf '%s\n' 'schema2 42 true' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'descriptor stdout mismatch'
# A declared-required env var absent at startup fails closed, by name, instead
# of reporting ready and failing later at request time.
if env -u NODE_ENV "$WORK/bin/ajo-engine" "$SCHEMA2" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	fail 'missing required env was accepted'
fi
grep -F "requires environment variable 'NODE_ENV'" "$TEMP/stderr" > /dev/null || {
	cat "$TEMP/stderr" >&2; fail 'missing required env reported the wrong error'
}
# A FIFO planted where a chunk should be must fail fast, never hang startup.
FIFO="$TEMP/fifo"; cp -R "$BASE" "$FIFO"
FIFO_CHUNK=$(sed -n '/"file": / { s/.*"file": "\([^"]*\)".*/\1/; p; q; }' "$FIFO/manifest.json")
rm "$FIFO/$FIFO_CHUNK"; mkfifo "$FIFO/$FIFO_CHUNK"
if timeout 10 "$WORK/bin/ajo-engine" "$FIFO" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	fail 'FIFO chunk was accepted'
else
	STATUS=$?
fi
[ "$STATUS" -eq 1 ] || fail "FIFO chunk did not fail fast (status $STATUS)"
grep -F 'missing or has wrong size' "$TEMP/stderr" > /dev/null || {
	cat "$TEMP/stderr" >&2; fail 'FIFO chunk reported the wrong error'
}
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
if ! "$WORK/bin/ajo-engine-compiler" --input "$FIXTURE/no-net.json" --output "$NO_NET"; then fail 'no-net build failed'; fi
expect_fail 'undeclared fetch' "$NO_NET" 'undeclared'
# A listed module the static graph never imports compiles as an extra root
# (kit route chunks are reached only through literal dynamic imports).
EXTRA="$TEMP/extra"
if ! "$WORK/bin/ajo-engine-compiler" --input "$FIXTURE/unused.json" --output "$EXTRA"; then fail 'multi-root build failed'; fi
grep -F '"server/unused.js"' "$EXTRA/manifest.json" > /dev/null || fail 'multi-root chunk missing from manifest'
expect_build_fail 'unlisted graph module' "$FIXTURE/missing.json" './chunks/a.js'
SCAN_FIXTURE="$REPO/tests/fixtures/p6/scan"
SCAN="$TEMP/scan-evidence"
if ! "$WORK/bin/ajo-engine-compiler" --input "$SCAN_FIXTURE/descriptor.json" --output "$SCAN"; then
	fail 'scan evidence fixture build failed'
fi
grep -F '"schema": 3' "$SCAN/manifest.json" > /dev/null || fail 'manifest schema 3 missing'
[ -s "$SCAN/scan.json" ] || fail 'scan sidecar missing'
grep -F '"imports": ["child.js", "lazy.js"]' "$SCAN/manifest.json" > /dev/null || fail 'import evidence missing'
grep -F '"runtime:sqlite"' "$SCAN/manifest.json" > /dev/null || fail 'constant dynamic capability missing'
grep -F '"Atomics"' "$SCAN/manifest.json" > /dev/null || fail 'constant computed global use not detected'
if grep -F '"WeakRef"' "$SCAN/manifest.json" > /dev/null; then fail 'absent global reported as used'; fi
grep -F '"required": ["atomics-shared-array-buffer"]' "$SCAN/manifest.json" > /dev/null || fail 'required feature decision missing'
grep -F '"absent": ["array-from-async", "disposable-stack", "disposal-symbols", "dynamic-code", "weakref-finalization-registry"]' \
	"$SCAN/manifest.json" > /dev/null || fail 'absent feature decision missing'
grep -F '"uncertain": ["iterator-helpers"' "$SCAN/manifest.json" > /dev/null || fail 'iterator uncertainty not surfaced'
grep -F 'iterator-helpers:property-receiver' "$SCAN/manifest.json" > /dev/null || fail 'iterator uncertainty reason missing'
grep -F '"name": "main.js", "imports": ["child.js", "lazy.js"]' "$SCAN/scan.json" > /dev/null || fail 'per-module import evidence missing'
if grep -F 'module-graph:dynamic-import' "$SCAN/manifest.json" > /dev/null; then
	fail 'constant dynamic import reported as uncertain'
fi
if ! "$WORK/bin/ajo-engine" "$SCAN" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'scan evidence artifact failed'
fi
printf '%s\n' 'scan 0 3' > "$TEMP/expected"
[ -s "$TEMP/stdout" ] && cmp -s "$TEMP/expected" "$TEMP/stdout" || fail 'scan fixture stdout mismatch'
DYNAMIC_FIXTURE="$REPO/tests/fixtures/p6/dynamic"
DYNAMIC="$TEMP/dynamic-evidence"
if ! "$WORK/bin/ajo-engine-compiler" --input "$DYNAMIC_FIXTURE/descriptor.json" --output "$DYNAMIC"; then
	fail 'dynamic uncertainty fixture build failed'
fi
grep -F '*:dynamic-global-property' "$DYNAMIC/manifest.json" > /dev/null || fail 'dynamic global uncertainty missing'
grep -F '*:reflective-global-access' "$DYNAMIC/manifest.json" > /dev/null || fail 'reflective global uncertainty missing'
grep -F 'module-graph:dynamic-import' "$DYNAMIC/manifest.json" > /dev/null || fail 'dynamic import uncertainty missing'
DISPOSAL_FIXTURE="$REPO/tests/fixtures/p6/disposal"
DISPOSAL="$TEMP/disposal-evidence"
if ! "$WORK/bin/ajo-engine-compiler" --input "$DISPOSAL_FIXTURE/descriptor.json" --output "$DISPOSAL"; then
	fail 'disposal evidence fixture build failed'
fi
for OPCODE in using_dispose_init using_dispose using_dispose_async using_dispose_merge using_dispose_end using_check; do
	grep -F "\"$OPCODE\"" "$DISPOSAL/manifest.json" > /dev/null || fail "disposal opcode $OPCODE missing"
done
grep -F '"disposable-stack"' "$DISPOSAL/manifest.json" > /dev/null || fail 'disposable stack feature missing'
grep -F '"disposal-symbols"' "$DISPOSAL/manifest.json" > /dev/null || fail 'disposal symbols feature missing'
WEAK="$TEMP/weak-feature"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p6/weak.js" "$WEAK"; then
	fail 'unsupported feature fixture build failed'
fi
WEAK_CHUNK=$(sed -n '/"file": / { s/.*"file": "\([^"]*\)".*/\1/; p; q; }' "$WEAK/manifest.json")
[ -n "$WEAK_CHUNK" ] || fail 'unsupported feature chunk missing'
rm "$WEAK/$WEAK_CHUNK"
expect_fail 'unsupported required feature' "$WEAK" 'unsupported feature'
AUTH_ROOT="$TEMP/authority-root"
AUTH_PIPE="$TEMP/authority.pipe"
AUTH_SOURCE="$TEMP/authority-source"
AUTHORITY="$TEMP/authority"
mkdir "$AUTH_ROOT" "$AUTH_SOURCE"
cp "$REPO/tests/authority.js" "$AUTH_SOURCE/authority.js"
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
if ! "$WORK/bin/ajo-engine-compiler" --input "$AUTH_SOURCE/descriptor.json" --output "$AUTHORITY"; then
	fail 'authority descriptor build failed'
fi
grep -F '"runtime:fs"' "$AUTHORITY/manifest.json" > /dev/null || fail 'descriptor omitted inferred fs capability'
grep -F '"runtime:ipc"' "$AUTHORITY/manifest.json" > /dev/null || fail 'descriptor omitted inferred ipc capability'
if ! "$WORK/bin/ajo-engine" "$AUTHORITY" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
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
