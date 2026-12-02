#!/bin/sh
. "$(dirname -- "$0")/harness.sh"
ARTIFACT="$TEMP/artifact"
DATA="$TEMP/data"
OUTSIDE="$TEMP/outside"
OUT="$TEMP/stdout"
ERR="$TEMP/stderr"
EXPECTED="$TEMP/expected"
mkdir "$DATA" "$OUTSIDE"
ln -s "$OUTSIDE" "$DATA/outside-link"
printf '%s\n' 'existing backup sentinel' > "$DATA/existing-copy.db"
cp "$DATA/existing-copy.db" "$TEMP/existing-copy.expected"
cp "$REPO/tests/fixtures/sqlite/sqlite.js" "$TEMP/sqlite.js"
descriptor sqlite.js "$DATA" '' true > "$TEMP/descriptor.json"
if ! "$COMPILER" --input "$TEMP/descriptor.json" --output "$ARTIFACT"; then
	fail 'fixture compile failed'
fi
if ! (
	umask 000
	AJO_DATA="$DATA" "$ENGINE" "$ARTIFACT" "$OUTSIDE" > "$OUT" 2> "$ERR"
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
	'9 true true' \
	'10 true true' \
	'11 true true' \
	'12 true true true true' \
	'13 true true' \
	'14 true' \
	'15 true true true true true' \
	'16 true' \
	'17 true true' \
	'18 true true' \
	'19 true' \
	'20 true' \
	'21 true true true' \
	'22 true true' \
	'23 true' > "$EXPECTED"
expect_output "$EXPECTED" "$OUT" "$ERR" fixture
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
[ ! -e "$OUTSIDE/outside.db" ] && [ ! -e "$OUTSIDE/symlink.db" ] &&
	[ ! -e "$OUTSIDE/attached.db" ] &&
	[ ! -e "$OUTSIDE/outside-copy.db" ] && [ ! -e "$OUTSIDE/vacuum.db" ] ||
	fail 'SQLite confinement created a file outside the declared root'
[ ! -e "$DATA/stable-copy.db-wal" ] && [ ! -e "$DATA/stable-copy.db-shm" ] || fail 'readonly open created WAL sidecars'
if ! AJO_DATA="$DATA" "$ENGINE" "$ARTIFACT" verify > "$OUT" 2> "$ERR"; then
	fail 'persistence run failed'
fi
printf '%s\n' 'persist true' > "$EXPECTED"
expect_output "$EXPECTED" "$OUT" "$ERR" persistence
if ! AJO_DATA="$DATA" "$ENGINE" "$ARTIFACT" concurrent-seed > "$OUT" 2> "$ERR"; then
	fail 'concurrent backup seed failed'
fi
printf '%s\n' 'seed true' > "$EXPECTED"
expect_output "$EXPECTED" "$OUT" "$ERR" 'concurrent backup seed'
AJO_DATA="$DATA" "$ENGINE" "$ARTIFACT" concurrent-writer > "$TEMP/writer-out" 2> "$TEMP/writer-err" & WRITER=$!
wait_line "$TEMP/writer-out" writer-ready "$WRITER" 'concurrent writer'
if ! AJO_DATA="$DATA" "$ENGINE" "$ARTIFACT" concurrent-backup > "$OUT" 2> "$ERR"; then
	cat "$ERR" >&2
	fail 'online backup failed during writes'
fi
printf '%s\n' 'concurrent true true true true' > "$EXPECTED"
expect_output "$EXPECTED" "$OUT" "$ERR" 'online backup'
if wait "$WRITER"; then :; else fail 'concurrent writer failed'; fi
printf '%s\n' 'writer-ready' 'writer-done' > "$EXPECTED"
expect_output "$EXPECTED" "$TEMP/writer-out" "$TEMP/writer-err" 'concurrent writer'
cmp -s "$DATA/concurrent-copy.db" "$DATA/concurrent-reference.db" || fail 'concurrent snapshot backups were not byte-identical'
for COPY in concurrent-copy.db concurrent-reference.db; do
	[ ! -e "$DATA/$COPY-wal" ] && [ ! -e "$DATA/$COPY-shm" ] || fail 'readonly backup verification created WAL sidecars'
done
echo '[ajo] sqlite tests passed'
