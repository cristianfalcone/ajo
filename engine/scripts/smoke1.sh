#!/bin/sh
set -eu
LC_ALL=C
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || {
		echo "[ajo] [error] bin/$TOOL missing; run scripts/build.sh all" >&2
		exit 1
	}
done
TEMP=$(mktemp -d /tmp/ajo-smoke1.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
ARTIFACT="$TEMP/artifact"
OUT="$TEMP/stdout" ERR="$TEMP/stderr" EXPECTED="$TEMP/expected"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p1/main.js" "$ARTIFACT"; then
	echo "[ajo] [error] compiler smoke compile failed" >&2
	exit 1
fi
if ! "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	echo "[ajo] [error] ajo smoke execution failed" >&2
	cat "$ERR" >&2
	exit 1
fi
printf '%s\n' 'true {"ready":true}' '7' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] && cmp -s "$EXPECTED" "$OUT" || {
	echo "[ajo] [error] smoke stdout mismatch" >&2
	exit 1
}
ENTRY=$(sed -n '/"file": / { s/.*"file": "\([^"]*\)".*/\1/; p; q; }' "$ARTIFACT/manifest.json")
BIN="$ARTIFACT/$ENTRY"
[ -n "$ENTRY" ] && [ -f "$BIN" ] && [ -s "$BIN" ] || {
	echo "[ajo] [error] entry bytecode missing" >&2; exit 1
}
FIRST=$(od -An -tu1 -N1 "$BIN")
if [ "$FIRST" -eq 0 ]; then printf '\001'; else printf '\000'; fi > "$TEMP/byte"
dd if="$TEMP/byte" of="$BIN" bs=1 count=1 conv=notrunc 2>/dev/null
if "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"; then
	echo "[ajo] [error] corrupted bytecode was accepted" >&2
	exit 1
fi
[ -s "$ERR" ] || { echo "[ajo] [error] corruption had no error message" >&2; exit 1; }
echo "[ajo] smoke1 PASS"
