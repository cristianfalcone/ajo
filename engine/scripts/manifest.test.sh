#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
unset AJO_DATA
# The app fixture declares NODE_ENV required, and the engine refuses to start
# without it, so every run of that artifact sets it.
NODE_ENV=production; export NODE_ENV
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
# rejects LABEL MESSAGE COMMAND...: COMMAND exits 1 naming MESSAGE on stderr.
rejects() {
	LABEL=$1 MESSAGE=$2
	shift 2
	if "$@" > "$TEMP/stdout" 2> "$TEMP/stderr"; then fail "$LABEL was accepted"; else STATUS=$?; fi
	[ "$STATUS" -eq 1 ] || fail "$LABEL exited $STATUS instead of 1"
	[ -s "$TEMP/stderr" ] || fail "$LABEL had no error message"
	grep -F "$MESSAGE" "$TEMP/stderr" > /dev/null || {
		cat "$TEMP/stderr" >&2; fail "$LABEL reported the wrong error"
	}
}
# tamper NAME BASE SED_EXPR: $TEMP/NAME is a copy of BASE with SED_EXPR
# applied to its manifest.
tamper() {
	cp -R "$2" "$TEMP/$1"
	sed "$3" "$2/manifest.json" > "$TEMP/$1/manifest.json"
}
first_chunk() { sed -n '/"file": / { s/.*"file": "\([^"]*\)".*/\1/; p; q; }' "$1/manifest.json"; }
BASE="$TEMP/base"
if ! seal "$BASE" '' manifest/main.js manifest/value.js; then
	fail 'fixture compile failed'
fi
[ ! -e "$BASE/scan.json" ] || fail 'compiler sealed scan evidence without --scan'
if grep -F '"evidence"' "$BASE/manifest.json" > /dev/null; then fail 'manifest still carries evidence'; fi
# The descriptor is the one way in: the former direct mode prints the usage.
rejects 'direct mode' 'usage: ajo-engine-compiler [--keep-source] [--scan <file>] --input' \
	"$COMPILER" "$REPO/tests/fixtures/manifest/main.js" "$TEMP/direct"
if ! "$ENGINE" "$BASE" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'intact artifact failed'
fi
printf '%s\n' 'manifest 42' > "$TEMP/expected"
expect_output "$TEMP/expected" "$TEMP/stdout" "$TEMP/stderr" 'intact artifact'
STRIP_FIXTURE="$REPO/tests/fixtures/strip"
SOURCE_ARTIFACT="$TEMP/source-artifact"
STRIPPED_ARTIFACT="$TEMP/stripped-artifact"
STRIPPED_AGAIN="$TEMP/stripped-again"
# Production sealing strips source by default; --keep-source is the debug seal.
if ! "$COMPILER" --keep-source --input "$STRIP_FIXTURE/descriptor.json" --output "$SOURCE_ARTIFACT"; then
	fail 'source-preserving fixture build failed'
fi
if ! "$COMPILER" --input "$STRIP_FIXTURE/descriptor.json" --output "$STRIPPED_ARTIFACT"; then
	fail 'stripped fixture build failed'
fi
if ! "$COMPILER" --input "$STRIP_FIXTURE/descriptor.json" --output "$STRIPPED_AGAIN"; then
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
CHUNK=$(first_chunk "$BASE")
NAME=$(sed -n '/"name": / { s/.*"name": "\([^"]*\)".*/\1/; p; q; }' "$BASE/manifest.json")
[ -n "$CHUNK" ] && [ -n "$NAME" ] || fail 'manifest chunk fields missing'
HASH="$TEMP/hash"; cp -R "$BASE" "$HASH"
FIRST=$(od -An -tu1 -N1 "$HASH/$CHUNK")
if [ "$FIRST" -eq 0 ]; then printf '\001'; else printf '\000'; fi > "$TEMP/byte"
dd if="$TEMP/byte" of="$HASH/$CHUNK" bs=1 count=1 conv=notrunc 2>/dev/null
rejects 'tampered chunk' "$NAME" "$ENGINE" "$HASH"
tamper engine "$BASE" 's/"engine": "[^"]*"/"engine": "wrong"/'
rejects 'engine mismatch' engine "$ENGINE" "$TEMP/engine"
MISSING="$TEMP/missing"; cp -R "$BASE" "$MISSING"; rm "$MISSING/$CHUNK"
rejects 'missing chunk' "$NAME" "$ENGINE" "$MISSING"
tamper schema "$BASE" 's/"schema": 4/"schema": 3/'
rejects 'schema mismatch' 'schema must be 4' "$ENGINE" "$TEMP/schema"
tamper feature-shape "$BASE" 's/"uncertain":/"unknown":/'
rejects 'invalid feature shape' 'features have invalid fields' "$ENGINE" "$TEMP/feature-shape"
tamper feature-cover "$BASE" 's/, "weakref-finalization-registry"//'
rejects 'incomplete feature states' 'cover each feature' "$ENGINE" "$TEMP/feature-cover"
CAP="$TEMP/capability"
if ! seal "$CAP" '' manifest/capability.js; then
	fail 'capability fixture compile failed'
fi
grep -F '"runtime:sqlite"' "$CAP/manifest.json" > /dev/null || fail 'compiler omitted direct capability'
tamper undeclared-import "$CAP" 's/\[ "runtime:sqlite" \]/[]/'
rejects 'undeclared import' undeclared "$ENGINE" "$TEMP/undeclared-import"
tamper unsorted-capabilities "$CAP" 's/\[ "runtime:sqlite" \]/[ "runtime:sqlite", "runtime:app" ]/'
rejects 'unsorted capabilities' 'capabilities must be sorted' "$ENGINE" "$TEMP/unsorted-capabilities"
tamper chunk-hash "$BASE" 's/"sha256": "[0-9a-f]/"sha256": "G/'
rejects 'malformed chunk hash' 'has invalid sha256' "$ENGINE" "$TEMP/chunk-hash"
FIXTURE="$REPO/tests/fixtures/manifest/app"
APP="$TEMP/app"
if ! "$COMPILER" --input "$FIXTURE/descriptor.json" --output "$APP"; then
	fail 'descriptor build failed'
fi
grep -F '"runtime:app"' "$APP/manifest.json" > /dev/null || fail 'descriptor omitted inferred capability'
grep -F '"runtime:net"' "$APP/manifest.json" > /dev/null || fail 'descriptor omitted explicit capability'
[ -f "$APP/client/index.html" ] && [ -f "$APP/client/assets/tiny.txt" ] || fail 'client copy incomplete'
if ! "$ENGINE" "$APP" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'descriptor artifact failed'
fi
printf '%s\n' 'app 42 true' > "$TEMP/expected"
expect_output "$TEMP/expected" "$TEMP/stdout" "$TEMP/stderr" 'descriptor artifact'
# A declared-required env var absent at startup fails closed, by name, instead
# of reporting ready and failing later at request time.
rejects 'missing required env' "requires environment variable 'NODE_ENV'" env -u NODE_ENV "$ENGINE" "$APP"
# A FIFO planted where a chunk should be fails fast and never hangs startup.
FIFO="$TEMP/fifo"; cp -R "$BASE" "$FIFO"
rm "$FIFO/$CHUNK"; mkfifo "$FIFO/$CHUNK"
rejects 'FIFO chunk' 'missing or not a regular file' timeout 10 "$ENGINE" "$FIFO"
# Assets carry no size: the hash alone fixes their bytes.
ASSET_TAMPER="$TEMP/asset-tamper"; cp -R "$APP" "$ASSET_TAMPER"
printf 'X' >> "$ASSET_TAMPER/client/index.html"
rejects 'tampered client asset' "client asset 'client/index.html' hash mismatch" "$ENGINE" "$ASSET_TAMPER"
ASSET_MISSING="$TEMP/asset-missing"; cp -R "$APP" "$ASSET_MISSING"; rm "$ASSET_MISSING/client/assets/tiny.txt"
rejects 'missing client asset' 'client/assets/tiny.txt' "$ENGINE" "$ASSET_MISSING"
tamper data "$APP" 's/"required": false/"required": true/'
rejects 'missing data root' 'requires a data root through AJO_DATA' "$ENGINE" "$TEMP/data"
# AJO_DATA is checked once, at startup, even for an app that never imports runtime:app.
rejects 'invalid AJO_DATA' 'AJO_DATA must name an existing directory' env AJO_DATA="$TEMP/missing-data" "$ENGINE" "$BASE"
NO_NET="$TEMP/no-net"
if ! "$COMPILER" --input "$FIXTURE/no-net.json" --output "$NO_NET"; then fail 'no-net build failed'; fi
rejects 'undeclared fetch' undeclared "$ENGINE" "$NO_NET"
# A listed module the static graph never imports compiles as an extra root
# (kit route chunks are reached only through literal dynamic imports).
EXTRA="$TEMP/extra"
if ! "$COMPILER" --input "$FIXTURE/unused.json" --output "$EXTRA"; then fail 'multi-root build failed'; fi
grep -F '"server/unused.js"' "$EXTRA/manifest.json" > /dev/null || fail 'multi-root chunk missing from manifest'
rejects 'unlisted graph module' './chunks/a.js' "$COMPILER" --input "$FIXTURE/missing.json" --output "$TEMP/rejected"
# Migrations run from the bundled registry, and env.optional has no reader:
# the descriptor refuses both.
APP_SOURCE="$TEMP/app-source"; cp -R "$FIXTURE" "$APP_SOURCE"
sed 's/"schema": 1,/"schema": 1, "migrations": [],/' "$FIXTURE/descriptor.json" > "$APP_SOURCE/migrations.json"
rejects 'descriptor migrations' 'descriptor has invalid fields' "$COMPILER" --input "$APP_SOURCE/migrations.json" --output "$TEMP/rejected"
sed 's/"required": \["NODE_ENV"\]/"required": ["NODE_ENV"], "optional": []/' "$FIXTURE/descriptor.json" > "$APP_SOURCE/optional.json"
rejects 'descriptor env.optional' 'descriptor env is invalid' "$COMPILER" --input "$APP_SOURCE/optional.json" --output "$TEMP/rejected"
SCAN_FIXTURE="$REPO/tests/fixtures/manifest/scan"
SCAN="$TEMP/scan-evidence"
if ! "$COMPILER" --scan "$TEMP/scan.json" --input "$SCAN_FIXTURE/descriptor.json" --output "$SCAN" 2> "$TEMP/scan.err"; then
	cat "$TEMP/scan.err" >&2; fail 'scan evidence fixture build failed'
fi
grep -F '"schema": 4' "$SCAN/manifest.json" > /dev/null || fail 'manifest schema 4 missing'
[ ! -e "$SCAN/scan.json" ] || fail 'scan evidence was sealed into the artifact'
grep -F '"name": "main.js", "imports": ["child.js", "lazy.js"]' "$TEMP/scan.json" > /dev/null || fail 'per-module import evidence missing'
grep -F '"runtime:sqlite"' "$SCAN/manifest.json" > /dev/null || fail 'constant dynamic capability missing'
grep -F '"Atomics"' "$TEMP/scan.json" > /dev/null || fail 'constant computed global use not detected'
if grep -F '"WeakRef"' "$TEMP/scan.json" > /dev/null; then fail 'absent global reported as used'; fi
grep -F '"required": ["atomics-shared-array-buffer"]' "$SCAN/manifest.json" > /dev/null || fail 'required feature decision missing'
grep -F '"absent": ["array-from-async", "disposable-stack", "disposal-symbols", "dynamic-code", "weakref-finalization-registry"]' \
	"$SCAN/manifest.json" > /dev/null || fail 'absent feature decision missing'
grep -F '"uncertain": ["iterator-helpers"' "$SCAN/manifest.json" > /dev/null || fail 'iterator uncertainty not surfaced'
grep -F 'scan uncertainty in main.js: iterator-helpers:property-receiver' "$TEMP/scan.err" > /dev/null || fail 'iterator uncertainty reason missing'
if grep -F 'module-graph:dynamic-import' "$TEMP/scan.err" "$TEMP/scan.json" > /dev/null; then
	fail 'constant dynamic import reported as uncertain'
fi
if ! "$ENGINE" "$SCAN" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'scan evidence artifact failed'
fi
printf '%s\n' 'scan 0 3' > "$TEMP/expected"
expect_output "$TEMP/expected" "$TEMP/stdout" "$TEMP/stderr" 'scan fixture'
DYNAMIC_FIXTURE="$REPO/tests/fixtures/manifest/dynamic"
DYNAMIC="$TEMP/dynamic-evidence"
if ! "$COMPILER" --input "$DYNAMIC_FIXTURE/descriptor.json" --output "$DYNAMIC" 2> "$TEMP/dynamic.err"; then
	cat "$TEMP/dynamic.err" >&2; fail 'dynamic uncertainty fixture build failed'
fi
grep -F '*:dynamic-global-property' "$TEMP/dynamic.err" > /dev/null || fail 'dynamic global uncertainty missing'
grep -F '*:reflective-global-access' "$TEMP/dynamic.err" > /dev/null || fail 'reflective global uncertainty missing'
grep -F 'module-graph:dynamic-import' "$TEMP/dynamic.err" > /dev/null || fail 'dynamic import uncertainty missing'
DISPOSAL_FIXTURE="$REPO/tests/fixtures/manifest/disposal"
DISPOSAL="$TEMP/disposal-evidence"
if ! "$COMPILER" --scan "$TEMP/disposal.json" --input "$DISPOSAL_FIXTURE/descriptor.json" --output "$DISPOSAL"; then
	fail 'disposal evidence fixture build failed'
fi
for OPCODE in using_dispose_init using_dispose using_dispose_async using_dispose_merge using_dispose_end using_check; do
	grep -F "\"$OPCODE\"" "$TEMP/disposal.json" > /dev/null || fail "disposal opcode $OPCODE missing"
done
grep -F '"disposable-stack"' "$DISPOSAL/manifest.json" > /dev/null || fail 'disposable stack feature missing'
grep -F '"disposal-symbols"' "$DISPOSAL/manifest.json" > /dev/null || fail 'disposal symbols feature missing'
WEAK="$TEMP/weak-feature"
if ! seal "$WEAK" '' manifest/weak.js; then
	fail 'unsupported feature fixture build failed'
fi
WEAK_CHUNK=$(first_chunk "$WEAK")
[ -n "$WEAK_CHUNK" ] || fail 'unsupported feature chunk missing'
rm "$WEAK/$WEAK_CHUNK"
rejects 'unsupported required feature' 'unsupported feature' "$ENGINE" "$WEAK"
AUTH_ROOT="$TEMP/authority-root"
AUTH_PIPE="$TEMP/authority.pipe"
AUTH_SOURCE="$TEMP/authority-source"
AUTHORITY="$TEMP/authority"
mkdir "$AUTH_ROOT" "$AUTH_SOURCE"
cp "$REPO/tests/fixtures/manifest/authority.js" "$AUTH_SOURCE/authority.js"
descriptor authority.js "$AUTH_ROOT" "$AUTH_PIPE" false > "$AUTH_SOURCE/descriptor.json"
if ! "$COMPILER" --input "$AUTH_SOURCE/descriptor.json" --output "$AUTHORITY"; then
	fail 'authority descriptor build failed'
fi
grep -F '"runtime:fs"' "$AUTHORITY/manifest.json" > /dev/null || fail 'descriptor omitted inferred fs capability'
grep -F '"runtime:ipc"' "$AUTHORITY/manifest.json" > /dev/null || fail 'descriptor omitted inferred ipc capability'
if ! "$ENGINE" "$AUTHORITY" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
	cat "$TEMP/stderr" >&2; fail 'declared authority artifact failed'
fi
printf '%s\n' 'authority function function' > "$TEMP/expected"
expect_output "$TEMP/expected" "$TEMP/stdout" "$TEMP/stderr" 'authority artifact'
tamper no-fs-root "$AUTHORITY" "s|\"fs\": { \"roots\": \[ \"$AUTH_ROOT\" \] }|\"fs\": { \"roots\": [] }|"
rejects 'undeclared fs roots' 'declared roots' "$ENGINE" "$TEMP/no-fs-root"
tamper no-ipc-pipe "$AUTHORITY" "s|\"ipc\": { \"pipes\": \[ \"$AUTH_PIPE\" \] }|\"ipc\": { \"pipes\": [] }|"
rejects 'undeclared ipc pipes' 'declared pipe paths' "$ENGINE" "$TEMP/no-ipc-pipe"
tamper no-fs-cap "$AUTHORITY" 's/"runtime:fs", //g; s/, "runtime:fs"//g'
rejects 'missing fs capability union' 'undeclared capability' "$ENGINE" "$TEMP/no-fs-cap"
tamper no-ipc-cap "$AUTHORITY" 's/, "runtime:ipc"//g'
rejects 'missing ipc capability union' 'undeclared capability' "$ENGINE" "$TEMP/no-ipc-cap"
tamper bad-fs-root "$AUTHORITY" "s|\"$AUTH_ROOT\"|\"$AUTH_ROOT/..\"|"
rejects 'unsafe fs root declaration' 'fs roots' "$ENGINE" "$TEMP/bad-fs-root"
tamper missing-fs-root "$AUTHORITY" "s|\"$AUTH_ROOT\"|\"$AUTH_ROOT/missing\"|"
rejects 'unavailable fs root declaration' 'fs roots' "$ENGINE" "$TEMP/missing-fs-root"
tamper bad-ipc-pipe "$AUTHORITY" "s|\"$AUTH_PIPE\"|\"$TEMP/../authority.pipe\"|"
rejects 'unsafe ipc pipe declaration' 'ipc pipes' "$ENGINE" "$TEMP/bad-ipc-pipe"
sed "s|\"$AUTH_ROOT\"|\"$AUTH_ROOT/..\"|" "$AUTH_SOURCE/descriptor.json" > "$AUTH_SOURCE/bad-fs.json"
rejects 'unsafe descriptor fs root' 'fs roots' "$COMPILER" --input "$AUTH_SOURCE/bad-fs.json" --output "$TEMP/rejected"
sed "s|\"$AUTH_PIPE\"|\"$TEMP/../authority.pipe\"|" "$AUTH_SOURCE/descriptor.json" > "$AUTH_SOURCE/bad-ipc.json"
rejects 'unsafe descriptor ipc pipe' 'ipc pipes' "$COMPILER" --input "$AUTH_SOURCE/bad-ipc.json" --output "$TEMP/rejected"
echo '[ajo] manifest tests passed'
