#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-ipc.XXXXXX)
READER=
cleanup() {
	if [ -n "$READER" ] && kill -0 "$READER" 2>/dev/null; then
		if kill "$READER" 2>/dev/null; then if wait "$READER" 2>/dev/null; then :; fi; fi
	fi
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
run() {
	MODE=$1 PATH_ARG=$2 EXPECTED=$3
	if ! "$WORK/bin/ajo-engine" "$TEMP/artifact" "$MODE" "$PATH_ARG" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
		cat "$TEMP/stderr" >&2
		fail "$MODE fixture failed"
	fi
	printf '%s\n' "$EXPECTED" > "$TEMP/expected"
	[ -s "$TEMP/stdout" ] && [ -s "$TEMP/expected" ] || fail "$MODE output was empty"
	cmp -s "$TEMP/expected" "$TEMP/stdout" || fail "$MODE output mismatch"
	[ ! -s "$TEMP/stderr" ] || fail "$MODE wrote stderr"
}
FIFO="$TEMP/ops.fifo"
MISSING="$TEMP/missing.fifo"
mkfifo "$FIFO"
cp "$REPO/tests/ipc.js" "$TEMP/ipc.js"
printf '%s\n' \
	'{' \
	'  "schema": 1,' \
	'  "entry": "ipc.js",' \
	'  "modules": ["ipc.js"],' \
	'  "migrations": [],' \
	'  "env": {"required": [], "optional": []},' \
	'  "data": {"required": false},' \
	'  "fs": {"roots": []},' \
	"  \"ipc\": {\"pipes\": [\"$FIFO\", \"$MISSING\"]}," \
	'  "capabilities": []' \
	'}' > "$TEMP/descriptor.json"
if ! "$WORK/bin/ajo-engine-compiler" --input "$TEMP/descriptor.json" --output "$TEMP/artifact"; then
	fail 'fixture compile failed'
fi
grep -F '"runtime:ipc"' "$TEMP/artifact/manifest.json" > /dev/null || fail 'ipc capability was not inferred'
(
	IFS= read -r LINE < "$FIFO"
	printf '%s\n' "$LINE" > "$TEMP/received"
) &
READER=$!
run happy "$FIFO" 'happy true'
wait "$READER" || fail 'FIFO reader failed'
READER=
[ -s "$TEMP/received" ] && [ "$(cat "$TEMP/received")" = hello ] || fail 'FIFO payload mismatch'
run missing "$MISSING" 'missing IpcError ENOENT'
run no-reader "$FIFO" 'no-reader IpcError ENXIO'
exec 3<> "$FIFO"
run full "$FIFO" 'full IpcError EAGAIN'
exec 3>&-
run oversized "$FIFO" 'oversized RangeError'
run undeclared "$TEMP/other.fifo" 'undeclared ReferenceError true'
echo '[ajo] ipc tests passed'
