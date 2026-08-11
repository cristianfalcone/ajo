#!/bin/sh
set -eu
LC_ALL=C
REPO=/work/ajo-js
WORK=/root/ajo
for TOOL in ajo-engine-compiler ajo-engine; do
	[ -x "$WORK/bin/$TOOL" ] || { echo "[ajo] [error] bin/$TOOL missing" >&2; exit 1; }
done
TEMP=$(mktemp -d /tmp/ajo-sqlite.XXXXXX)
WRITER=
cleanup() {
	if [ -n "$WRITER" ] && kill -0 "$WRITER" 2>/dev/null; then
		if kill "$WRITER" 2>/dev/null; then if wait "$WRITER" 2>/dev/null; then :; fi; fi
	fi
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
ARTIFACT="$TEMP/artifact"
DATA="$TEMP/data"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
mkdir "$DATA"
printf '%s\n' 'existing backup sentinel' > "$DATA/existing-copy.db"
cp "$DATA/existing-copy.db" "$TEMP/existing-copy.expected"
if ! "$WORK/bin/ajo-engine-compiler" "$REPO/tests/fixtures/p3/sqlite.js" "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! (
	umask 000
	AJO_DATA="$DATA" "$WORK/bin/ajo-engine" "$ARTIFACT" > "$OUT" 2> "$ERR"
); then
	fail 'fixture run failed'
fi
printf '%s\n' \
	'1 true true true' \
	'2 true true' \
	'3 true true' \
	'4 true true' \
	'5 true' \
	'6 true' \
	'7 true' \
	'8 true true' \
	'9 true' \
	'10 true true' \
	'11 true true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'fixture output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'fixture stdout mismatch'
[ ! -s "$ERR" ] || fail 'fixture wrote stderr'
# Source-vs-copy raw compare is invalid: sqlite3_backup rewrites the header
# change counter. Two backups of one unchanged source must match exactly
# (logical equality with the source is asserted by the fixture itself).
cmp -s "$DATA/stable-copy.db" "$DATA/stable-copy2.db" || fail 'stable backups were not byte-identical'
for COPY in stable-copy.db stable-copy2.db; do
	MODE=$(stat -c '%a' "$DATA/$COPY") || fail 'cannot inspect backup destination mode'
	[ -n "$MODE" ] || fail 'backup destination mode was empty'
	[ "$MODE" = 600 ] || fail 'backup destination mode was not 0600 under a permissive umask'
done
[ -s "$TEMP/existing-copy.expected" ] && [ -s "$DATA/existing-copy.db" ] || fail 'existing backup fixture was empty'
cmp -s "$TEMP/existing-copy.expected" "$DATA/existing-copy.db" || fail 'existing backup destination was modified'
[ ! -e "$DATA/partial-copy.db" ] || fail 'failed backup left a partial destination'
[ ! -e "$DATA/stable-copy.db-wal" ] && [ ! -e "$DATA/stable-copy.db-shm" ] || fail 'readonly open created WAL sidecars'
if ! AJO_DATA="$DATA" "$WORK/bin/ajo-engine" "$ARTIFACT" verify > "$OUT" 2> "$ERR"; then
	fail 'persistence run failed'
fi
printf '%s\n' 'persist true' > "$EXPECTED"
[ -s "$OUT" ] && [ -s "$EXPECTED" ] || fail 'persistence output was empty'
cmp -s "$EXPECTED" "$OUT" || fail 'WAL database did not persist'
[ ! -s "$ERR" ] || fail 'persistence run wrote stderr'
if ! AJO_DATA="$DATA" "$WORK/bin/ajo-engine" "$ARTIFACT" concurrent-seed > "$OUT" 2> "$ERR"; then
	fail 'concurrent backup seed failed'
fi
printf '%s\n' 'seed true' > "$EXPECTED"
[ -s "$OUT" ] && cmp -s "$EXPECTED" "$OUT" || fail 'concurrent backup seed mismatch'
[ ! -s "$ERR" ] || fail 'concurrent backup seed wrote stderr'
AJO_DATA="$DATA" "$WORK/bin/ajo-engine" "$ARTIFACT" concurrent-writer > "$TEMP/writer-out" 2> "$TEMP/writer-err" & WRITER=$!
READY=0
for _ in $(seq 1 100); do
	if grep -qx 'writer-ready' "$TEMP/writer-out" 2>/dev/null; then READY=1; break; fi
	kill -0 "$WRITER" 2>/dev/null || fail 'concurrent writer exited before ready'
	sleep 0.05
done
[ "$READY" -eq 1 ] || fail 'concurrent writer ready timeout'
if ! AJO_DATA="$DATA" "$WORK/bin/ajo-engine" "$ARTIFACT" concurrent-backup > "$OUT" 2> "$ERR"; then
	cat "$ERR" >&2
	fail 'online backup failed during writes'
fi
printf '%s\n' 'concurrent true true true true' > "$EXPECTED"
[ -s "$OUT" ] && cmp -s "$EXPECTED" "$OUT" || fail 'online backup snapshot was inconsistent'
[ ! -s "$ERR" ] || fail 'online backup wrote stderr'
if wait "$WRITER"; then :; else fail 'concurrent writer failed'; fi
WRITER=
printf '%s\n' 'writer-ready' 'writer-done' > "$EXPECTED"
[ -s "$TEMP/writer-out" ] && cmp -s "$EXPECTED" "$TEMP/writer-out" || fail 'concurrent writer output mismatch'
[ ! -s "$TEMP/writer-err" ] || fail 'concurrent writer wrote stderr'
cmp -s "$DATA/concurrent-copy.db" "$DATA/concurrent-reference.db" || fail 'concurrent snapshot backups were not byte-identical'
for COPY in concurrent-copy.db concurrent-reference.db; do
	[ ! -e "$DATA/$COPY-wal" ] && [ ! -e "$DATA/$COPY-shm" ] || fail 'readonly backup verification created WAL sidecars'
done
echo '[ajo] sqlite tests passed'
