#!/bin/sh
set -eu
set -f
LC_ALL=C
export LC_ALL

ENGINE=/root/ajo/bin/ajo-engine
ADMIN_ARTIFACT=/root/ajo/admin-artifact
BACKUP_ARTIFACT=/root/ajo/admin-backup-artifact
INSPECT_ARTIFACT=/root/ajo/admin-backup-inspect-artifact
PORT_NUMBER=18081
BASE=http://127.0.0.1:$PORT_NUMBER
TMP=
SERVER_PID=
WORLD_CREATED=0
FAILURES=0

stop_process() {
	stop_pid=$1
	[ -n "$stop_pid" ] || return 0
	kill -0 "$stop_pid" 2>/dev/null || { wait "$stop_pid" 2>/dev/null || :; return 0; }
	kill "$stop_pid" 2>/dev/null || :
	stop_count=0
	while kill -0 "$stop_pid" 2>/dev/null && [ "$stop_count" -lt 100 ]; do
		stop_count=$((stop_count + 1))
		sleep 0.05
	done
	if kill -0 "$stop_pid" 2>/dev/null; then kill -9 "$stop_pid" 2>/dev/null || :; fi
	wait "$stop_pid" 2>/dev/null || :
}

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	stop_process "$SERVER_PID"
	if [ "$WORLD_CREATED" -eq 1 ]; then
		rm -f /ajo/data/admin.sqlite /ajo/data/admin.sqlite-wal /ajo/data/admin.sqlite-shm
		rm -f /ajo/data/backup-one.sqlite /ajo/data/backup-two.sqlite
		rm -f /ajo/data/existing.sqlite /ajo/data/backup-receipt.tsv
		rm -rf /ajo/data/missing
		rm -rf /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
		rm -rf /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
		rmdir /ajo/data /ajo/logs /ajo/ops /ajo/state /ajo 2>/dev/null || :
	fi
	if [ -n "$TMP" ] && [ -d "$TMP" ]; then rm -rf "$TMP"; fi
	exit "$cleanup_status"
}

trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

pass() { printf 'PASS %s\n' "$1"; }

fail_assert() {
	printf 'FAIL %s\n' "$1"
	FAILURES=$((FAILURES + 1))
}

fatal() {
	printf 'FAIL %s\n' "$1"
	if [ "$#" -gt 1 ]; then printf '%s\n' "$2" >&2; fi
	exit 1
}

poll_contains() {
	poll_file=$1
	poll_text=$2
	poll_count=0
	while [ "$poll_count" -lt 200 ]; do
		if [ -f "$poll_file" ] && grep -F "$poll_text" "$poll_file" >/dev/null 2>&1; then return 0; fi
		poll_count=$((poll_count + 1))
		sleep 0.05
	done
	return 1
}

report_contract() {
	printf '%s\n' \
		'REPORT harness files:' \
		'  packages/admin/runtime/backup.ajo.js' \
		'  packages/admin/runtime/backup.descriptor.json' \
		'  packages/admin/tests/engine/backup.sh' \
		'  packages/admin/tests/engine/backup-inspect.js' \
		'  packages/admin/tests/engine/backup-inspect.descriptor.json' \
		'REPORT exact assertion list:' \
		'  01 main sealed artifact boots and migrates a live WAL admin database' \
		'  02 export prints the v1 receipt with bytes, raw-file SHA-256, integrity, and rows' \
		'  03 backup is DELETE mode and every user-table row count equals the live source' \
		'  04 local receipt has the exact v1 fields, matching bytes/hash, mode 0600, and no temp residue' \
		'  05 verify succeeds without DATABASE_PATH and prints command verify plus matching rows' \
		'  06 a second unchanged-source export is byte-identical to the first' \
		'  07 an existing destination is refused intact, with no receipt or temp residue' \
		'  08 an uncreatable destination path fails with no destination, receipt, or partial residue' \
		'REPORT exact orchestrator command (PowerShell, one foreground WSL lifetime):' \
		"  wsl.exe -d ajo-builder -- sh -lc 'set -eu; rm -rf /root/ajo/admin-artifact /root/ajo/admin-backup-artifact /root/ajo/admin-backup-inspect-artifact; /root/ajo/bin/ajo-engine-compiler --input /work/ajo-server/packages/admin/.ajo/compiler.json --output /root/ajo/admin-artifact; /root/ajo/bin/ajo-engine-compiler --input /work/ajo-server/packages/admin/runtime/backup.descriptor.json --output /root/ajo/admin-backup-artifact; /root/ajo/bin/ajo-engine-compiler --input /work/ajo-server/packages/admin/tests/engine/backup-inspect.descriptor.json --output /root/ajo/admin-backup-inspect-artifact; exec sh /work/ajo-server/packages/admin/tests/engine/backup.sh'"
}

report_contract

[ -x "$ENGINE" ] || fatal 'engine executable exists' "$ENGINE is missing or not executable"
[ -f "$ADMIN_ARTIFACT/manifest.json" ] || fatal 'sealed admin artifact exists' "$ADMIN_ARTIFACT/manifest.json is missing"
[ -f "$BACKUP_ARTIFACT/manifest.json" ] || fatal 'sealed backup artifact exists' "$BACKUP_ARTIFACT/manifest.json is missing"
[ -f "$INSPECT_ARTIFACT/manifest.json" ] || fatal 'sealed backup inspector exists' "$INSPECT_ARTIFACT/manifest.json is missing"
command -v sha256sum >/dev/null 2>&1 || fatal 'sha256sum is available'

TMP=$(mktemp -d /tmp/ajo-admin-engine-backup.XXXXXX)
umask 077

for world_path in /ajo /ajo/data /ajo/logs /ajo/ops /ajo/state; do
	if [ -L "$world_path" ]; then fatal 'the /ajo world contains no symlinked roots' "$world_path is a symlink"; fi
	if [ -e "$world_path" ] && [ ! -d "$world_path" ]; then
		fatal 'the /ajo world roots are directories' "$world_path is not a directory"
	fi
done

WORLD_CREATED=1
rm -f /ajo/data/admin.sqlite /ajo/data/admin.sqlite-wal /ajo/data/admin.sqlite-shm
rm -f /ajo/data/backup-one.sqlite /ajo/data/backup-two.sqlite
rm -f /ajo/data/existing.sqlite /ajo/data/backup-receipt.tsv
rm -rf /ajo/data/missing
rm -rf /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
rm -rf /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
mkdir -p /ajo/data /ajo/logs /ajo/ops
mkdir -p /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
mkdir -p /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews

BOOT_LOG=$TMP/admin.boot.log
(
	trap - 0 1 2 15
	export NODE_ENV=production
	export APP_URL=$BASE
	export APP_SECRET=admin-engine-backup-test-only-secret-000000000000
	export DATABASE_PATH=admin.sqlite
	export HOST=127.0.0.1
	export PORT=$PORT_NUMBER
	export AJO_DATA=/ajo/data
	exec "$ENGINE" "$ADMIN_ARTIFACT"
) > "$BOOT_LOG" 2>&1 &
SERVER_PID=$!

# The admin logs no listen line; readiness is the HTTP surface answering,
# same probe as function.sh.
READY=0
READY_COUNT=0
while [ "$READY_COUNT" -lt 200 ]; do
	if curl --max-time 0.5 -sS -o /dev/null "$BASE/login" 2>/dev/null; then READY=1; break; fi
	if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
	READY_COUNT=$((READY_COUNT + 1))
	sleep 0.05
done
if [ "$READY" -eq 1 ] && kill -0 "$SERVER_PID" 2>/dev/null; then pass '01 live migrated admin database is ready'
else
	sed -n '1,240p' "$BOOT_LOG" >&2
	fatal '01 live migrated admin database is ready'
fi
if [ -s /ajo/data/admin.sqlite ] && [ -e /ajo/data/admin.sqlite-wal ] && kill -0 "$SERVER_PID" 2>/dev/null; then
	pass '01 source remains open in WAL mode during export'
else
	fail_assert '01 source remains open in WAL mode during export'
fi

FIRST=/ajo/data/backup-one.sqlite
SECOND=/ajo/data/backup-two.sqlite
RECEIPT=/ajo/data/backup-receipt.tsv
if AJO_DATA=/ajo/data DATABASE_PATH=admin.sqlite AJO_BACKUP_RECEIPT=$RECEIPT \
	"$ENGINE" "$BACKUP_ARTIFACT" export "$FIRST" > "$TMP/export.out" 2> "$TMP/export.err"; then :
else
	sed -n '1,200p' "$TMP/export.err" >&2
	fatal '02 first sealed export succeeds'
fi

EXPORT_BYTES=$(awk -F '\t' '$1 == "bytes" { print $2; exit }' "$TMP/export.out")
EXPORT_HASH=$(awk -F '\t' '$1 == "sha256" { print $2; exit }' "$TMP/export.out")
ACTUAL_BYTES=$(stat -c '%s' "$FIRST" 2>/dev/null || printf '')
ACTUAL_HASH=$(sha256sum "$FIRST" | awk '{ print $1 }')
EXPORT_ROWS=$(awk -F '\t' '$1 == "rows" { count++ } END { print count + 0 }' "$TMP/export.out")
case "$EXPORT_BYTES" in ''|*[!0-9]*) export_bytes_valid=0 ;; *) export_bytes_valid=1 ;; esac
case "$EXPORT_HASH" in *[!0-9a-f]*|'') export_hash_valid=0 ;; *) if [ "${#EXPORT_HASH}" -eq 64 ]; then export_hash_valid=1; else export_hash_valid=0; fi ;; esac
if [ "$(sed -n '1p' "$TMP/export.out")" = ajo.admin.backup/v1 ] &&
	grep -Fx 'command	export' "$TMP/export.out" >/dev/null 2>&1 &&
	grep -Fx 'integrity	ok' "$TMP/export.out" >/dev/null 2>&1 &&
	[ "$export_bytes_valid" -eq 1 ] && [ "$EXPORT_BYTES" = "$ACTUAL_BYTES" ] &&
	[ "$export_hash_valid" -eq 1 ] && [ "$EXPORT_HASH" = "$ACTUAL_HASH" ] &&
	[ "$EXPORT_ROWS" -gt 0 ]; then
	pass '02 export receipt fields and raw-file SHA-256 are exact'
else
	fail_assert '02 export receipt fields and raw-file SHA-256 are exact'
fi

if AJO_DATA=/ajo/data "$ENGINE" "$INSPECT_ARTIFACT" /ajo/data/admin.sqlite "$FIRST" \
	> "$TMP/inspect.out" 2> "$TMP/inspect.err" &&
	awk -F '\t' '$1 == "backup_inspect" && $2 == "ok" && $3 ~ /^[1-9][0-9]*$/ && NF == 3 { found = 1 } END { exit !found }' \
		"$TMP/inspect.out"; then
	pass '03 backup is DELETE mode with source-identical row counts'
else
	sed -n '1,200p' "$TMP/inspect.err" >&2
	fail_assert '03 backup is DELETE mode with source-identical row counts'
fi

if [ -f "$RECEIPT" ]; then
	RECEIPT_TAKEN=$(awk -F '\t' '$1 == "taken" { print $2; exit }' "$RECEIPT")
	RECEIPT_BYTES=$(awk -F '\t' '$1 == "bytes" { print $2; exit }' "$RECEIPT")
	RECEIPT_HASH=$(awk -F '\t' '$1 == "sha256" { print $2; exit }' "$RECEIPT")
	RECEIPT_LINES=$(awk 'END { print NR + 0 }' "$RECEIPT")
else
	RECEIPT_TAKEN=
	RECEIPT_BYTES=
	RECEIPT_HASH=
	RECEIPT_LINES=0
fi
RECEIPT_MODE=$(stat -c '%a' "$RECEIPT" 2>/dev/null || printf '')
RECEIPT_TEMPS=$(find /ajo/data -maxdepth 1 -type f -name '.ajo-*.tmp' -print 2>/dev/null | wc -l | tr -d ' ')
case "$RECEIPT_TAKEN" in ''|0|*[!0-9]*) receipt_taken_valid=0 ;; *) receipt_taken_valid=1 ;; esac
if [ -f "$RECEIPT" ] && [ "$(sed -n '1p' "$RECEIPT")" = ajo.backup.receipt/v1 ] &&
	[ "$receipt_taken_valid" -eq 1 ] && [ "$RECEIPT_BYTES" = "$ACTUAL_BYTES" ] &&
	[ "$RECEIPT_HASH" = "$ACTUAL_HASH" ] && [ "$RECEIPT_LINES" -eq 4 ] &&
	[ "$RECEIPT_MODE" = 600 ] && [ "$RECEIPT_TEMPS" -eq 0 ]; then
	pass '04 receipt is exact, atomic, hash-matched, and mode 0600'
else
	fail_assert "04 receipt is exact, atomic, hash-matched, and mode 0600 (mode ${RECEIPT_MODE:-empty}, temps $RECEIPT_TEMPS)"
fi

if AJO_DATA=/ajo/data "$ENGINE" "$BACKUP_ARTIFACT" verify "$FIRST" \
	> "$TMP/verify.out" 2> "$TMP/verify.err" &&
	grep -Fx 'command	verify' "$TMP/verify.out" >/dev/null 2>&1 &&
	[ "$(awk -F '\t' '$1 == "sha256" { print $2; exit }' "$TMP/verify.out")" = "$ACTUAL_HASH" ] &&
	[ "$(awk -F '\t' '$1 == "rows" { count++ } END { print count + 0 }' "$TMP/verify.out")" -eq "$EXPORT_ROWS" ]; then
	pass '05 verify works without DATABASE_PATH and recounts the finished copy'
else
	sed -n '1,200p' "$TMP/verify.err" >&2
	fail_assert '05 verify works without DATABASE_PATH and recounts the finished copy'
fi

if AJO_DATA=/ajo/data DATABASE_PATH=admin.sqlite AJO_BACKUP_RECEIPT=$RECEIPT \
	"$ENGINE" "$BACKUP_ARTIFACT" export "$SECOND" > "$TMP/export-two.out" 2> "$TMP/export-two.err" &&
	cmp -s "$FIRST" "$SECOND"; then
	pass '06 unchanged-source exports are byte-identical'
else
	sed -n '1,200p' "$TMP/export-two.err" >&2
	fail_assert '06 unchanged-source exports are byte-identical'
fi

printf 'existing destination sentinel\n' > "$TMP/existing.expected"
cp "$TMP/existing.expected" /ajo/data/existing.sqlite
rm -f "$RECEIPT"
if AJO_DATA=/ajo/data DATABASE_PATH=admin.sqlite AJO_BACKUP_RECEIPT=$RECEIPT \
	"$ENGINE" "$BACKUP_ARTIFACT" export /ajo/data/existing.sqlite > "$TMP/existing.out" 2> "$TMP/existing.err"; then
	fail_assert '07 existing destination is refused'
else
	EXISTING_TEMPS=$(find /ajo/data -maxdepth 1 -type f -name '.ajo-*.tmp' -print 2>/dev/null | wc -l | tr -d ' ')
	if cmp -s "$TMP/existing.expected" /ajo/data/existing.sqlite && [ ! -e "$RECEIPT" ] &&
		grep -F 'destination exists: /ajo/data/existing.sqlite' "$TMP/existing.err" >/dev/null 2>&1 &&
		[ "$EXISTING_TEMPS" -eq 0 ]; then
		pass '07 existing destination is intact with no receipt or temp residue'
	else
		fail_assert '07 existing destination is intact with no receipt or temp residue'
	fi
fi

rm -f "$RECEIPT"
if AJO_DATA=/ajo/data DATABASE_PATH=admin.sqlite AJO_BACKUP_RECEIPT=$RECEIPT \
	"$ENGINE" "$BACKUP_ARTIFACT" export /ajo/data/missing/partial.sqlite > "$TMP/partial.out" 2> "$TMP/partial.err"; then
	fail_assert '08 failed destination leaves no partial file'
else
	PARTIAL_TEMPS=$(find /ajo/data -type f -name '.ajo-*.tmp' -print 2>/dev/null | wc -l | tr -d ' ')
	if [ ! -e /ajo/data/missing/partial.sqlite ] && [ ! -e "$RECEIPT" ] &&
		grep -F 'destination directory does not exist: /ajo/data/missing' "$TMP/partial.err" >/dev/null 2>&1 &&
		[ "$PARTIAL_TEMPS" -eq 0 ]; then
		pass '08 failure leaves no destination, receipt, or partial residue'
	else
		fail_assert '08 failure leaves no destination, receipt, or partial residue'
	fi
fi

if [ "$FAILURES" -eq 0 ]; then
	printf 'RESULT PASS all engine backup assertions passed\n'
	exit 0
fi
printf 'RESULT FAIL %s engine backup assertion(s) failed\n' "$FAILURES"
exit 1
