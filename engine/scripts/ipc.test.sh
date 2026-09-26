#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
run() {
	MODE=$1 PATH_ARG=$2 EXPECTED=$3
	if ! "$ENGINE" "$TEMP/artifact" "$MODE" "$PATH_ARG" > "$TEMP/stdout" 2> "$TEMP/stderr"; then
		cat "$TEMP/stderr" >&2
		fail "$MODE fixture failed"
	fi
	printf '%s\n' "$EXPECTED" > "$TEMP/expected"
	expect_output "$TEMP/expected" "$TEMP/stdout" "$TEMP/stderr" "$MODE"
}
FIFO="$TEMP/ops.fifo"
MISSING="$TEMP/missing.fifo"
mkfifo "$FIFO"
cp "$REPO/tests/fixtures/ipc/ipc.js" "$TEMP/ipc.js"
descriptor ipc.js '' "$FIFO $MISSING" false > "$TEMP/descriptor.json"
if ! "$COMPILER" --input "$TEMP/descriptor.json" --output "$TEMP/artifact"; then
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
[ -s "$TEMP/received" ] && [ "$(cat "$TEMP/received")" = hello ] || fail 'FIFO payload mismatch'
run missing "$MISSING" 'missing IpcError ENOENT'
run no-reader "$FIFO" 'no-reader IpcError ENXIO'
exec 3<> "$FIFO"
run full "$FIFO" 'full IpcError EAGAIN'
exec 3>&-
run oversized "$FIFO" 'oversized RangeError'
run undeclared "$TEMP/other.fifo" 'undeclared ReferenceError true'
echo '[ajo] ipc tests passed'
