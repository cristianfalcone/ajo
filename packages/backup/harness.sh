#!/bin/sh
set -eu
set -f
LC_ALL=C
export LC_ALL
umask 077

ENGINE=${AJO_BKP_ENGINE:-/work/ajo-server/ai/canary/bin/ajo-engine}
COMPILER=${AJO_BKP_COMPILER:-/work/ajo-server/ai/canary/bin/ajo-engine-compiler}
PACKAGE=${AJO_BKP_PACKAGE:-/work/ajo-server/packages/backup}
TMP=
TMP_ID=
COORDINATOR_PID=
COORDINATOR_SUPERVISOR_PID=
WRITER_PID=
WAL_KEEPER_PID=
FAKE_DRIVE_PID=
DRIVE_ORIGIN=
RETAIN_GENERATIONS=
FAILURES=0
RUN_NUMBER=0
CADENCE_SECONDS=1
GENERATION_SECONDS=60
TAB=$(printf '\t')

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

stop_process() {
	stop_pid=$1
	[ -n "$stop_pid" ] || return 0
	if ! kill -0 "$stop_pid" 2>/dev/null; then
		if wait "$stop_pid" 2>/dev/null; then :; fi
		return 0
	fi
	if ! kill "$stop_pid" 2>/dev/null; then :; fi
	stop_count=0
	while kill -0 "$stop_pid" 2>/dev/null && [ "$stop_count" -lt 100 ]; do
		stop_count=$((stop_count + 1))
		sleep 0.05
	done
	if kill -0 "$stop_pid" 2>/dev/null; then
		if ! kill -9 "$stop_pid" 2>/dev/null; then :; fi
	fi
	if wait "$stop_pid" 2>/dev/null; then :; fi
}

# The temporary tree is deleted only when it is still the exact mktemp tree
# created by this process. AJO_HARNESS_KEEP=1 preserves it for post-mortem.
cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	stop_process "$WRITER_PID"
	stop_process "$COORDINATOR_PID"
	stop_process "$COORDINATOR_SUPERVISOR_PID"
	stop_process "$FAKE_DRIVE_PID"
	exec 7>&-
	stop_process "$WAL_KEEPER_PID"
	if [ "${AJO_HARNESS_KEEP:-}" = 1 ]; then
		printf '[ajo] harness tree preserved: %s\n' "$TMP" >&2
		exit "$cleanup_status"
	fi
	case "$TMP" in
		/tmp/ajo-backup-harness.*)
			if [ -d "$TMP" ] && [ "$(stat -c '%d:%i' "$TMP" 2>/dev/null)" = "$TMP_ID" ]; then
				if [ "${AJO_BKP_KEEP_TEMP:-0}" = 1 ]; then
					printf '[ajo] backup harness kept temp tree: %s\n' "$TMP" >&2
				else
					rm -rf "$TMP"
				fi
			fi
			;;
	esac
	exit "$cleanup_status"
}

trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

wait_for() {
	wait_label=$1
	shift
	wait_count=0
	while [ "$wait_count" -lt 200 ]; do
		if "$@"; then return 0; fi
		wait_count=$((wait_count + 1))
		sleep 0.05
	done
	printf '[ajo] [error] timed out: %s\n' "$wait_label" >&2
	return 1
}

ready_log() {
	grep -F '[ajo] backup coordinator ready' "$CURRENT_LOG" >/dev/null 2>&1
}

initial_projection() {
	[ -f "$WORLD/ajo/state/bkp/last.tsv" ] &&
		[ "$(grep -c '^source' "$WORLD/ajo/state/bkp/last.tsv")" -eq 4 ]
}

degraded_projection() {
	grep -Fx "reason${TAB}recovery_integrity_failure" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1
}

expected_generations() {
	[ "$(generation_count)" -eq "$1" ]
}

more_units() {
	[ "$(unit_count)" -gt "$1" ]
}

more_units_for() {
	[ "$(descriptors_for "$1" | wc -l | tr -d ' ')" -gt "$2" ]
}

failed_source_published() {
	awk -F '\t' '$1 == "source" && $2 == "alpha" && $3 == "main.sqlite" &&
		$8 == "failed" && $9 == "discovery_failed" { found++ }
		END { exit found != 1 }' "$WORLD/ajo/state/bkp/last.tsv"
}

recovery_failed_source_published() {
	awk -F '\t' '$1 == "source" && $2 == "alpha" && $3 == "main.sqlite" &&
		$8 == "failed" && $9 == "recovery_failure" { found++ }
		END { exit found != 1 }' "$WORLD/ajo/state/bkp/last.tsv"
}

closed_wal_source_protected() {
	awk -F '\t' '$1 == "source" && $2 == "closed" && $3 == "clean.sqlite" &&
		$4 != "-" && $5 ~ /^[0-9]+$/ && $6 ~ /^[0-9]+$/ &&
		$7 ~ /^[1-9][0-9]*$/ && $8 == "pending" && $9 == "" { found++ }
		END { exit found != 1 }' "$WORLD/ajo/state/bkp/last.tsv"
}

wal_sidecars_present() {
	[ -f "$WORLD/ajo/data/alpha/main.sqlite-wal" ] &&
		[ -f "$WORLD/ajo/data/alpha/main.sqlite-shm" ] &&
		[ -f "$WORLD/ajo/data/beta.preview/state.sqlite-wal" ] &&
		[ -f "$WORLD/ajo/data/beta.preview/state.sqlite-shm" ]
}

closed_wal_sidecars_present() {
	[ -f "$WORLD/ajo/data/closed/clean.sqlite-wal" ] &&
		[ -f "$WORLD/ajo/data/closed/clean.sqlite-shm" ]
}

ready_projection() {
	grep -Fx "result${TAB}ready" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1
}

source_absent() {
	awk -F '\t' -v app="$1" '$1 == "source" && $2 == app { found++ } END { exit found != 0 }' \
		"$WORLD/ajo/state/bkp/last.tsv"
}

beta_observer_closed() {
	set +f
	set -- /proc/"$COORDINATOR_PID"/fd/*
	set -f
	for observer_fd in "$@"; do
		if observer_target=$(readlink "$observer_fd" 2>/dev/null); then
			case "$observer_target" in
				*'/ajo/data/beta.preview/state.sqlite'*) return 1 ;;
			esac
		fi
	done
}

scheduled_units_present() {
	[ "$(descriptors_for alpha | wc -l | tr -d ' ')" -ge 3 ] &&
		[ "$(descriptors_for beta.preview | wc -l | tr -d ' ')" -ge 2 ] &&
		[ "$(descriptors_for closed | wc -l | tr -d ' ')" -ge 1 ]
}

capture_log_count() {
	awk '/\[ajo\] backup_capture/ { captures++ } END { print captures + 0 }' "$CURRENT_LOG"
}

unit_count() {
	find "$WORLD/ajo/bkp/spool" -type f -name '*.unit.tsv' -print | wc -l | tr -d ' '
}

generation_count() {
	find "$WORLD/ajo/bkp/spool" -mindepth 2 -maxdepth 2 -type d -print | wc -l | tr -d ' '
}

no_empty_generations() {
	[ "$(find "$WORLD/ajo/bkp/spool" -mindepth 2 -maxdepth 2 -type d -empty -print | wc -l | tr -d ' ')" -eq 0 ]
}

empty_generation_reclaimed() {
	no_empty_generations &&
		[ "$(find "$EMPTY_GENERATION" -maxdepth 1 -type f -name '*.unit.tsv' -print | wc -l | tr -d ' ')" -eq 1 ]
}

generation_count_for() {
	descriptors_for "$1" | sed 's#/[^/]*$##' | sort -u | wc -l | tr -d ' '
}

descriptors_for() {
	descriptor_app=$1
	find "$WORLD/ajo/bkp/spool" -type f -name '*.unit.tsv' -print | sort |
	while IFS= read -r descriptor_path; do
		if grep -Fx "app${TAB}$descriptor_app" "$descriptor_path" >/dev/null 2>&1; then
			printf '%s\n' "$descriptor_path"
		fi
	done
}

coordinator_child_ready() {
	children_path=/proc/$COORDINATOR_SUPERVISOR_PID/task/$COORDINATOR_SUPERVISOR_PID/children
	[ -r "$children_path" ] || return 1
	coordinator_child=
	coordinator_extra=
	# procfs children has no trailing newline, so read assigns data and returns 1.
	IFS=' ' read -r coordinator_child coordinator_extra < "$children_path" ||
		[ -n "$coordinator_child" ] || return 1
	case "$coordinator_child" in
		''|*[!0-9]*) return 1 ;;
	esac
	[ -z "$coordinator_extra" ] || return 1
	kill -0 "$coordinator_child" 2>/dev/null || return 1
	COORDINATOR_PID=$coordinator_child
}

final_capture_present() {
	final_descriptor=$(descriptors_for alpha | tail -n 1)
	[ -n "$final_descriptor" ] || return 1
	final_name=${final_descriptor##*/}
	final_sequence=${final_name%.unit.tsv}
	final_head=${final_descriptor%/*}/head-$final_sequence.sqlite
	[ -f "$final_head" ] || return 1
	[ "$(sqlite3 -readonly "$final_head" "SELECT count(*) FROM events WHERE value = 'alpha-final';")" -eq 1 ]
}

start_coordinator() {
	RUN_NUMBER=$((RUN_NUMBER + 1))
	CURRENT_LOG=$TMP/coordinator-$RUN_NUMBER.log
	(
		trap - 0 1 2 15
		export AJO_DATA=/ajo/data
		export AJO_BKP_RECIPIENT=$RECIPIENT
		export AJO_BKP_CADENCE_SECONDS=$CADENCE_SECONDS
		export AJO_BKP_GENERATION_SECONDS=$GENERATION_SECONDS
		if [ -n "$RETAIN_GENERATIONS" ]; then
			# The export is deliberately local to this launch subshell.
			# shellcheck disable=SC2030
			export AJO_BKP_RETAIN_GENERATIONS=$RETAIN_GENERATIONS
		fi
		# Positional expansion belongs to the inner mount namespace shell.
		# A fresh procfs in an own pid namespace, never a bind of the host
		# /proc: masked host submounts make that bind fail with EINVAL on
		# some kernels, and the engine only needs its own /proc/self.
		if [ -n "$DRIVE_ORIGIN" ]; then
			# The engine's egress boundary refuses every reserved range, so
			# the fake cannot live on loopback for the engine's eyes. A
			# private network namespace assigns 192.0.3.1 locally and runs
			# its own fake inside; the address never leaves the namespace.
			# shellcheck disable=SC2030
			export AJO_BKP_TEST_DRIVE_ORIGIN=http://192.0.3.1:$FAKE_PORT
			# shellcheck disable=SC2016
			exec unshare -Urnpf -m sh -c \
				'export PATH=/usr/sbin:/sbin:$PATH; ip link set lo up && ip addr add 192.0.3.1/32 dev lo && FAKE_DRIVE_ROOT="$2" FAKE_DRIVE_TOKEN_SECONDS=2 php -S "192.0.3.1:$3" "$4/tests/fake-drive.php" > "$2/namespace-fake.log" 2>&1 & tries=0; until wget -q -O /dev/null "http://192.0.3.1:$3/drive/v3/about" 2>/dev/null; do tries=$((tries + 1)); [ "$tries" -lt 100 ] || exit 1; sleep 0.05; done; mount -o bind /dev/random "$1/dev/random" && mount -o bind /dev/urandom "$1/dev/urandom" && mount -t proc proc "$1/proc" && exec chroot "$1" /bin/ajo-engine /coordinator' \
				ajo-backup-harness "$WORLD" "$FAKE_ROOT" "$FAKE_PORT" "$PACKAGE"
		fi
		# shellcheck disable=SC2016
		exec unshare -Urpf -m sh -c \
			'mount -o bind /dev/random "$1/dev/random" && mount -o bind /dev/urandom "$1/dev/urandom" && mount -t proc proc "$1/proc" && exec chroot "$1" /bin/ajo-engine /coordinator' \
			ajo-backup-harness "$WORLD"
	) > "$CURRENT_LOG" 2>&1 &
	COORDINATOR_SUPERVISOR_PID=$!
	COORDINATOR_PID=
	if wait_for 'coordinator child process' coordinator_child_ready &&
		wait_for 'coordinator ready log' ready_log &&
		kill -0 "$COORDINATOR_PID" 2>/dev/null; then return 0; fi
	sed -n '1,240p' "$CURRENT_LOG" >&2
	return 1
}

stop_coordinator() {
	stop_process "$COORDINATOR_PID"
	stop_process "$COORDINATOR_SUPERVISOR_PID"
	COORDINATOR_PID=
	COORDINATOR_SUPERVISOR_PID=
}

crash_coordinator() {
	if [ -n "$COORDINATOR_PID" ] && kill -0 "$COORDINATOR_PID" 2>/dev/null; then
		kill -9 "$COORDINATOR_PID"
	fi
	stop_process "$COORDINATOR_SUPERVISOR_PID"
	COORDINATOR_PID=
	COORDINATOR_SUPERVISOR_PID=
}

descriptor_value() {
	awk -F '\t' -v wanted="$2" '$1 == wanted && NF == 2 { print $2; found++ } END { exit found != 1 }' "$1"
}

spool_pairs_complete() {
	find "$WORLD/ajo/bkp/spool" -type f -name '*.unit.tsv' -print > "$TMP/pair-descriptors"
	while IFS= read -r pair_descriptor; do
		pair_kind=$(descriptor_value "$pair_descriptor" kind) || return 1
		pair_name=${pair_descriptor##*/}
		pair_sequence=${pair_name%.unit.tsv}
		[ -f "${pair_descriptor%/*}/$pair_sequence.$pair_kind.age" ] || return 1
	done < "$TMP/pair-descriptors"
	find "$WORLD/ajo/bkp/spool" -type f \( -name '*.base.age' -o -name '*.delta.age' \) -print > "$TMP/pair-payloads"
	while IFS= read -r pair_payload; do
		pair_name=${pair_payload##*/}
		pair_sequence=${pair_name%%.*}
		[ -f "${pair_payload%/*}/$pair_sequence.unit.tsv" ] || return 1
	done < "$TMP/pair-payloads"
}

restore_generation() {
	restore_dir=$1
	restore_parent=
	# A lost-host drill restores chains signed by the PREVIOUS writer, whose
	# public key survives only in the recovery kit; the overrides carry it.
	if [ -n "${RESTORE_PUBLIC_KEY:-}" ] && [ -n "${RESTORE_WRITER_KEY_ID:-}" ]; then
		restore_public_key=$RESTORE_PUBLIC_KEY
		restore_writer_key_id=$RESTORE_WRITER_KEY_ID
	else
		restore_public_key=$(descriptor_value "$WORLD/ajo/state/bkp/last.tsv" writer_public_key_ed25519) || return 1
		restore_writer_key_id=$(descriptor_value "$WORLD/ajo/state/bkp/last.tsv" writer_key_id) || return 1
	fi
	restore_expected_sequence=0
	restore_app=
	restore_file=
	restore_generation=
	restore_recipient=
	# Spool object paths are fixed ASCII names and cannot contain whitespace.
	for restore_descriptor in $(find "$restore_dir" -maxdepth 1 -type f -name '*.unit.tsv' -print | sort); do
		if ! node "$PACKAGE/tests/verify-descriptor.mjs" "$restore_descriptor" "$restore_public_key" \
			> "$TMP/verify-descriptor.out" 2> "$TMP/verify-descriptor.err"; then
			return 1
		fi
		restore_name=${restore_descriptor##*/}
		restore_sequence=${restore_name%.unit.tsv}
		restore_descriptor_sequence=$(descriptor_value "$restore_descriptor" sequence) || return 1
		restore_expected_name=$(awk -v sequence="$restore_expected_sequence" 'BEGIN { printf "%020d", sequence }')
		[ "$restore_descriptor_sequence" -eq "$restore_expected_sequence" ] || return 1
		[ "$restore_sequence" = "$restore_expected_name" ] || return 1
		[ "$(descriptor_value "$restore_descriptor" writer_key_id)" = "$restore_writer_key_id" ] || return 1
		if [ "$restore_expected_sequence" -eq 0 ]; then
			restore_app=$(descriptor_value "$restore_descriptor" app) || return 1
			restore_file=$(descriptor_value "$restore_descriptor" file) || return 1
			restore_generation=$(descriptor_value "$restore_descriptor" generation) || return 1
			restore_recipient=$(descriptor_value "$restore_descriptor" age_recipient_fingerprint) || return 1
		else
			[ "$(descriptor_value "$restore_descriptor" app)" = "$restore_app" ] || return 1
			[ "$(descriptor_value "$restore_descriptor" file)" = "$restore_file" ] || return 1
			[ "$(descriptor_value "$restore_descriptor" generation)" = "$restore_generation" ] || return 1
			[ "$(descriptor_value "$restore_descriptor" age_recipient_fingerprint)" = "$restore_recipient" ] || return 1
		fi
		restore_kind=$(descriptor_value "$restore_descriptor" kind) || return 1
		restore_payload=$restore_dir/$restore_sequence.$restore_kind.age
		restore_ciphertext_hash=$(descriptor_value "$restore_descriptor" ciphertext_sha256) || return 1
		[ "$(sha256sum "$restore_payload" | awk '{ print $1 }')" = "$restore_ciphertext_hash" ] || return 1
		restore_plain=$WORLD/ajo/restore/$restore_sequence.$restore_kind.plain
		if ! age --decrypt -i "$IDENTITY" -o "$restore_plain" "$restore_payload" > "$TMP/age.out" 2> "$TMP/age.err"; then
			return 1
		fi
		restore_plaintext_hash=$(descriptor_value "$restore_descriptor" plaintext_sha256) || return 1
		[ "$(sha256sum "$restore_plain" | awk '{ print $1 }')" = "$restore_plaintext_hash" ] || return 1
		if [ "$restore_kind" = base ]; then
			[ "$(descriptor_value "$restore_descriptor" parent_plaintext_sha256)" = - ] || return 1
			[ "$(descriptor_value "$restore_descriptor" result_image_sha256)" = "$restore_plaintext_hash" ] || return 1
			restore_parent=$restore_plain
		else
			restore_output=$WORLD/ajo/restore/$restore_sequence.sqlite
			restore_parent_hash=$(descriptor_value "$restore_descriptor" parent_plaintext_sha256) || return 1
			restore_result_hash=$(descriptor_value "$restore_descriptor" result_image_sha256) || return 1
			parent_guest=/ajo/restore/${restore_parent##*/}
			plain_guest=/ajo/restore/${restore_plain##*/}
			output_guest=/ajo/restore/${restore_output##*/}
			if ! AJO_DATA=/ajo/restore unshare -Ur chroot "$WORLD" /bin/ajo-engine /restore-proof \
				apply "$parent_guest" "$restore_parent_hash" "$plain_guest" "$restore_plaintext_hash" \
				"$output_guest" "$restore_result_hash" > "$TMP/restore.out" 2> "$TMP/restore.err"; then
				return 1
			fi
			if ! grep -Fx 'ajo.bkp.restore-proof/v1' "$TMP/restore.out" >/dev/null 2>&1; then return 1; fi
			restore_parent=$restore_output
		fi
		restore_expected_sequence=$((restore_expected_sequence + 1))
	done
	[ -n "$restore_parent" ] || return 1
	RESTORED=$restore_parent
}

for required in "$ENGINE" "$COMPILER" "$PACKAGE/runtime/coordinator.descriptor.json" \
	"$PACKAGE/runtime/restore-proof.descriptor.json" "$PACKAGE/tests/verify-descriptor.mjs"; do
	[ -f "$required" ] || fatal '00 required harness input exists' "$required is missing"
done
[ -x "$ENGINE" ] || fatal '00 staged engine is executable'
[ -x "$COMPILER" ] || fatal '00 staged compiler is executable'
for command in age age-keygen chroot cmp find grep mount node php readlink sha256sum sqlite3 stat unshare wget; do
	command -v "$command" >/dev/null 2>&1 || fatal "00 $command is available"
done
PATH="/usr/sbin:/sbin:$PATH" command -v ip >/dev/null 2>&1 ||
	fatal '00 ip is available for the fake namespace'

TMP=$(mktemp -d /tmp/ajo-backup-harness.XXXXXX)
TMP_ID=$(stat -c '%d:%i' "$TMP")
WORLD=$TMP/world
IDENTITY=$TMP/age-identity.txt
mkdir -p "$WORLD/bin" "$WORLD/dev" "$WORLD/proc" "$WORLD/ajo/data/alpha" \
	"$WORLD/ajo/data/beta.preview" "$WORLD/ajo/data/closed" "$WORLD/ajo/bkp" \
	"$WORLD/ajo/state/bkp" "$WORLD/ajo/restore"
touch "$WORLD/dev/random" "$WORLD/dev/urandom"
cp "$ENGINE" "$WORLD/bin/ajo-engine"
age-keygen -o "$IDENTITY" > "$TMP/keygen.out" 2> "$TMP/keygen.err"
RECIPIENT=$(age-keygen -y "$IDENTITY")

if grep -Fq '"fs": {"roots": ["/ajo/data", "/ajo/bkp", "/ajo/state/bkp"]}' \
	"$PACKAGE/runtime/coordinator.descriptor.json" &&
	grep -Fq '"fs": {"roots": ["/ajo/bkp"]}' \
	"$PACKAGE/runtime/connect.descriptor.json" &&
	"$COMPILER" --input "$PACKAGE/runtime/coordinator.descriptor.json" \
	--output "$WORLD/coordinator" > "$TMP/compiler-coordinator.out" 2> "$TMP/compiler-coordinator.err" &&
	"$COMPILER" --input "$PACKAGE/runtime/restore-proof.descriptor.json" \
	--output "$WORLD/restore-proof" > "$TMP/compiler-restore.out" 2> "$TMP/compiler-restore.err" &&
	"$COMPILER" --input "$PACKAGE/runtime/connect.descriptor.json" \
	--output "$WORLD/connect" > "$TMP/compiler-connect.out" 2> "$TMP/compiler-connect.err" &&
	[ -f "$WORLD/coordinator/manifest.json" ] && [ -f "$WORLD/restore-proof/manifest.json" ] &&
	[ -f "$WORLD/connect/manifest.json" ]; then
	pass '00 coordinator roots and all three artifacts seal'
else
	sed -n '1,200p' "$TMP/compiler-coordinator.err" >&2
	sed -n '1,200p' "$TMP/compiler-restore.err" >&2
	sed -n '1,200p' "$TMP/compiler-connect.err" >&2
	fatal '00 coordinator roots and all three artifacts seal'
fi

sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" \
	"PRAGMA journal_mode=WAL; CREATE TABLE events(id INTEGER PRIMARY KEY, value TEXT NOT NULL); INSERT INTO events(value) VALUES ('alpha-0');" \
	> "$TMP/alpha-create.out" 2> "$TMP/alpha-create.err"
sqlite3 "$WORLD/ajo/data/beta.preview/state.sqlite" \
	"PRAGMA journal_mode=WAL; CREATE TABLE events(id INTEGER PRIMARY KEY, value TEXT NOT NULL); INSERT INTO events(value) VALUES ('beta-0');" \
	> "$TMP/beta-create.out" 2> "$TMP/beta-create.err"
CLOSED_JOURNAL=$(sqlite3 "$WORLD/ajo/data/closed/clean.sqlite" \
	"PRAGMA journal_mode=WAL; CREATE TABLE events(id INTEGER PRIMARY KEY, value TEXT NOT NULL); INSERT INTO events(value) VALUES ('closed-0');" \
	2> "$TMP/closed-create.err") || fatal '01 closed WAL fixture is created'

if [ "$CLOSED_JOURNAL" != wal ] || [ -e "$WORLD/ajo/data/closed/clean.sqlite-wal" ] ||
	[ -e "$WORLD/ajo/data/closed/clean.sqlite-shm" ]; then
	fatal '01 closed WAL fixture has no sidecars before the coordinator starts'
fi

mkfifo "$TMP/wal-keeper.fifo"
sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" < "$TMP/wal-keeper.fifo" \
	> "$TMP/wal-keeper.out" 2> "$TMP/wal-keeper.err" &
WAL_KEEPER_PID=$!
exec 7> "$TMP/wal-keeper.fifo"
printf "PRAGMA wal_autocheckpoint=0; ATTACH DATABASE '%s' AS beta; PRAGMA beta.wal_autocheckpoint=0; BEGIN IMMEDIATE; INSERT INTO events(value) VALUES ('alpha-keeper'); INSERT INTO beta.events(value) VALUES ('beta-keeper'); COMMIT;\n" \
	"$WORLD/ajo/data/beta.preview/state.sqlite" >&7
wait_for 'healthy WAL sidecars' wal_sidecars_present ||
	fatal '01 healthy WAL fixtures retain readable sidecars'

if start_coordinator && wait_for 'initial three-source projection' initial_projection &&
	wait_for 'healthy three-source projection' ready_projection &&
	grep -Fx 'ajo.bkp.state/v1' "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1 &&
	grep -Fx "scope${TAB}sqlite-only" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1 &&
	grep -Fx "off_host${TAB}disconnected" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1; then
	pass '01 coordinator boots, discovers all three Apps, and publishes sqlite-only health'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '01 coordinator boots, discovers all three Apps, and publishes sqlite-only health'
fi

CLOSED_LAST=
CLOSED_CHAIN_HASH=
CLOSED_RESTORED_HASH=
RESTORED=
if wait_for 'protected closed WAL source' closed_wal_source_protected &&
	wait_for 'closed WAL source unit' more_units_for closed 0 &&
	wait_for 'materialized closed WAL sidecars' closed_wal_sidecars_present; then
	CLOSED_LAST=$(descriptors_for closed | tail -n 1)
	CLOSED_GENERATION=${CLOSED_LAST%/*}
	if CLOSED_CHAIN_HASH=$(descriptor_value "$CLOSED_LAST" result_image_sha256) &&
		restore_generation "$CLOSED_GENERATION" && [ -f "$RESTORED" ]; then
		CLOSED_RESTORED_HASH=$(sha256sum "$RESTORED" | awk '{ print $1 }')
	fi
fi
if [ -n "$CLOSED_RESTORED_HASH" ] && [ "$CLOSED_RESTORED_HASH" = "$CLOSED_CHAIN_HASH" ] &&
	[ "$(sqlite3 -readonly "$RESTORED" 'PRAGMA integrity_check;')" = ok ] &&
	[ "$(sqlite3 -readonly "$RESTORED" "SELECT count(*) FROM events WHERE value = 'closed-0';")" -eq 1 ]; then
	pass '01a a cleanly closed WAL source is captured, projected healthy, and restored after its sidecars materialize'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	if [ -f "$TMP/verify-descriptor.err" ]; then sed -n '1,160p' "$TMP/verify-descriptor.err" >&2; fi
	if [ -f "$TMP/age.err" ]; then sed -n '1,160p' "$TMP/age.err" >&2; fi
	fail_assert '01a a cleanly closed WAL source is captured, projected healthy, and restored after its sidecars materialize'
fi
find "$WORLD/ajo/restore" -mindepth 1 -maxdepth 1 -type f -delete ||
	fatal '01a closed WAL restore scratch is reclaimed'
RESTORED=

(
	sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" "INSERT INTO events(value) VALUES ('alpha-1');"
	sleep 1.3
	sqlite3 "$WORLD/ajo/data/beta.preview/state.sqlite" "INSERT INTO events(value) VALUES ('beta-1');"
	sleep 1.3
	sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" "INSERT INTO events(value) VALUES ('alpha-2');"
) > "$TMP/writer.out" 2> "$TMP/writer.err" &
WRITER_PID=$!
if wait "$WRITER_PID"; then WRITER_PID=; else fatal '02 scheduled WAL writers commit cleanly'; fi
if wait_for 'scheduled WAL captures' scheduled_units_present; then :; fi
CAPTURED=$(unit_count)
ALPHA_UNITS=$(descriptors_for alpha | wc -l | tr -d ' ')
BETA_UNITS=$(descriptors_for beta.preview | wc -l | tr -d ' ')
CLOSED_UNITS=$(descriptors_for closed | wc -l | tr -d ' ')
if [ "$CAPTURED" -ge 6 ] && [ "$ALPHA_UNITS" -ge 3 ] && [ "$BETA_UNITS" -ge 2 ] &&
	[ "$CLOSED_UNITS" -ge 1 ] &&
	grep -F '[ajo] backup_capture' "$CURRENT_LOG" >/dev/null 2>&1; then
	pass '02 scheduled WAL commits converge while the closed WAL source remains protected'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert "02 scheduled WAL commits converge while the closed WAL source remains protected (total $CAPTURED, alpha $ALPHA_UNITS, beta $BETA_UNITS, closed $CLOSED_UNITS)"
fi

IDLE_BEFORE=$(unit_count)
IDLE_CAPTURES_BEFORE=$(capture_log_count)
sleep 3
IDLE_AFTER=$(unit_count)
IDLE_CAPTURES_AFTER=$(capture_log_count)
if [ "$IDLE_BEFORE" -eq "$IDLE_AFTER" ] && [ "$IDLE_CAPTURES_BEFORE" -eq "$IDLE_CAPTURES_AFTER" ]; then
	pass '03a stable data_version emits no unit and starts no capture across multiple cadence cycles'
else
	fail_assert "03a stable data_version emits no unit or capture across multiple cadence cycles (units $IDLE_BEFORE became $IDLE_AFTER, captures $IDLE_CAPTURES_BEFORE became $IDLE_CAPTURES_AFTER)"
fi
ALPHA_GENERATIONS=$(generation_count_for alpha)
BETA_GENERATIONS=$(generation_count_for beta.preview)
CLOSED_GENERATIONS=$(generation_count_for closed)
if [ "$ALPHA_GENERATIONS" -eq 1 ] && [ "$BETA_GENERATIONS" -eq 1 ] &&
	[ "$CLOSED_GENERATIONS" -eq 1 ]; then
	pass "03b each healthy source keeps exactly one generation before the ${GENERATION_SECONDS}-second boundary"
else
	fail_assert "03b each healthy source keeps exactly one generation before the ${GENERATION_SECONDS}-second boundary (alpha $ALPHA_GENERATIONS, beta $BETA_GENERATIONS, closed $CLOSED_GENERATIONS)"
fi

CROWD_INDEX=0
while [ "$CROWD_INDEX" -lt 5000 ]; do
	: > "$WORLD/ajo/data/alpha/crowd-$CROWD_INDEX"
	CROWD_INDEX=$((CROWD_INDEX + 1))
done
BETA_BEFORE=$(descriptors_for beta.preview | wc -l | tr -d ' ')
sqlite3 "$WORLD/ajo/data/beta.preview/state.sqlite" "INSERT INTO events(value) VALUES ('beta-after-crowd');"
if wait_for 'overcrowded App source failure projection' failed_source_published &&
	wait_for 'healthy App capture beside overcrowded App' more_units_for beta.preview "$BETA_BEFORE" &&
	kill -0 "$COORDINATOR_PID" 2>/dev/null; then
	pass '03c an over-cap tenant leaf fails only its source while another App remains protected'
else
	sed -n '1,280p' "$CURRENT_LOG" >&2
	fail_assert '03c an over-cap tenant leaf fails only its source while another App remains protected'
fi
find "$WORLD/ajo/data/alpha" -type f -name 'crowd-*' -delete
if wait_for 'projection recovery after crowded leaf cleanup' ready_projection; then :; else
	fail_assert '03c crowded source returns to ready after its leaf is listable'
fi

crash_coordinator
RESTART_UNITS=$(unit_count)
if start_coordinator && sleep 2 && [ "$(unit_count)" -eq "$RESTART_UNITS" ] &&
	! grep -F 'recovery_integrity_failure' "$CURRENT_LOG" >/dev/null 2>&1 &&
	grep -Fx "result${TAB}ready" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1; then
	pass '04 clean restart sweeps crash residue and revalidates the intact chain without recapture'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '04 clean restart sweeps crash residue and revalidates the intact chain without recapture'
fi

stop_coordinator
ORPHAN_SOURCE=$(descriptors_for alpha | tail -n 1)
ORPHAN_NAME=${ORPHAN_SOURCE##*/}
ORPHAN_SEQUENCE=${ORPHAN_NAME%.unit.tsv}
ORPHAN_NEXT=$(awk -v sequence="$ORPHAN_SEQUENCE" 'BEGIN { printf "%020d", sequence + 1 }')
ORPHAN_KIND=$(descriptor_value "$ORPHAN_SOURCE" kind)
ORPHAN_PAYLOAD=${ORPHAN_SOURCE%/*}/$ORPHAN_NEXT.delta.age
cp "${ORPHAN_SOURCE%/*}/$ORPHAN_SEQUENCE.$ORPHAN_KIND.age" "$ORPHAN_PAYLOAD"
ORPHAN_UNITS=$(unit_count)
if start_coordinator && [ ! -e "$ORPHAN_PAYLOAD" ] && spool_pairs_complete &&
	[ "$(unit_count)" -eq "$ORPHAN_UNITS" ]; then
	pass '04b restart sweeps a payload published before its descriptor and leaves no dangling spool pair'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '04b restart sweeps a payload published before its descriptor and leaves no dangling spool pair'
fi

sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" "INSERT INTO events(value) VALUES ('alpha-final');"
EXPECTED=$WORLD/ajo/restore/expected.sqlite
sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" ".backup '$EXPECTED'"
if wait_for 'final committed row captured' final_capture_present; then :; else
	fail_assert '05 final committed row appears in the captured image'
fi
ALPHA_LAST=$(descriptors_for alpha | tail -n 1)
ALPHA_GENERATION=${ALPHA_LAST%/*}
CHAIN_HASH=$(descriptor_value "$ALPHA_LAST" result_image_sha256)
RESTORED=
for proof_log in age.out age.err restore.out restore.err \
	normalize-expected.out normalize-expected.err normalize-restored.out normalize-restored.err; do
	: > "$TMP/$proof_log"
done
if restore_generation "$ALPHA_GENERATION" && [ -f "$RESTORED" ]; then
	RAW_RESTORED_HASH=$(sha256sum "$RESTORED" | awk '{ print $1 }')
else
	RAW_RESTORED_HASH=
fi
if [ -n "$RAW_RESTORED_HASH" ] && [ "$RAW_RESTORED_HASH" = "$CHAIN_HASH" ] &&
	grep -Fx "sha256${TAB}$RAW_RESTORED_HASH" "$TMP/restore.out" >/dev/null 2>&1 &&
	AJO_DATA=/ajo/restore unshare -Ur chroot "$WORLD" /bin/ajo-engine /restore-proof \
		normalize /ajo/restore/expected.sqlite > "$TMP/normalize-expected.out" 2> "$TMP/normalize-expected.err" &&
	AJO_DATA=/ajo/restore unshare -Ur chroot "$WORLD" /bin/ajo-engine /restore-proof \
		normalize "/ajo/restore/${RESTORED##*/}" > "$TMP/normalize-restored.out" 2> "$TMP/normalize-restored.err"; then
	EXPECTED_HASH=$(sha256sum "$EXPECTED" | awk '{ print $1 }')
	RESTORED_HASH=$(sha256sum "$RESTORED" | awk '{ print $1 }')
else
	EXPECTED_HASH=
	RESTORED_HASH=
fi
if [ -n "$RESTORED_HASH" ] && [ "$RESTORED_HASH" = "$EXPECTED_HASH" ] &&
	grep -Fx "sha256${TAB}$EXPECTED_HASH" "$TMP/normalize-expected.out" >/dev/null 2>&1 &&
	grep -Fx "sha256${TAB}$RESTORED_HASH" "$TMP/normalize-restored.out" >/dev/null 2>&1; then
	pass '05 spool-only reconstruction and sqlite3 reference are byte-identical after identical proof canonicalization'
else
	sed -n '1,160p' "$TMP/age.err" >&2
	sed -n '1,160p' "$TMP/verify-descriptor.err" >&2
	sed -n '1,160p' "$TMP/restore.err" >&2
	sed -n '1,160p' "$TMP/normalize-expected.err" >&2
	sed -n '1,160p' "$TMP/normalize-restored.err" >&2
	fail_assert "05 spool-only reconstruction and sqlite3 reference are byte-identical after identical proof canonicalization (chain ${CHAIN_HASH:-missing}, raw restored ${RAW_RESTORED_HASH:-missing}, canonical expected ${EXPECTED_HASH:-missing}, canonical restored ${RESTORED_HASH:-missing})"
fi

WRITER_PUBLIC_KEY=$(descriptor_value "$WORLD/ajo/state/bkp/last.tsv" writer_public_key_ed25519)
cp "$ALPHA_LAST" "$TMP/tampered.unit.tsv"
sed -i "s/^app${TAB}alpha$/app${TAB}alphb/" "$TMP/tampered.unit.tsv"
if ! node "$PACKAGE/tests/verify-descriptor.mjs" "$TMP/tampered.unit.tsv" "$WRITER_PUBLIC_KEY" \
	> "$TMP/tampered-verify.out" 2> "$TMP/tampered-verify.err" &&
	grep -F 'descriptor signature is invalid' "$TMP/tampered-verify.err" >/dev/null 2>&1; then
	pass '05b restore rejects a descriptor changed under the projection writer public key'
else
	sed -n '1,120p' "$TMP/tampered-verify.err" >&2
	fail_assert '05b restore rejects a descriptor changed under the projection writer public key'
fi

PROOF_BASE_DESCRIPTOR=$(find "$ALPHA_GENERATION" -maxdepth 1 -type f -name '*.unit.tsv' -print | sort | head -n 1)
PROOF_DELTA_DESCRIPTOR=$(find "$ALPHA_GENERATION" -maxdepth 1 -type f -name '*.unit.tsv' -print | sort | sed -n '2p')
PROOF_BASE_NAME=${PROOF_BASE_DESCRIPTOR##*/}
PROOF_BASE_SEQUENCE=${PROOF_BASE_NAME%.unit.tsv}
PROOF_DELTA_NAME=${PROOF_DELTA_DESCRIPTOR##*/}
PROOF_DELTA_SEQUENCE=${PROOF_DELTA_NAME%.unit.tsv}
PROOF_PARENT=/ajo/restore/$PROOF_BASE_SEQUENCE.base.plain
PROOF_DELTA=/ajo/restore/$PROOF_DELTA_SEQUENCE.delta.plain
PROOF_PARENT_HASH=$(descriptor_value "$PROOF_DELTA_DESCRIPTOR" parent_plaintext_sha256)
PROOF_DELTA_HASH=$(descriptor_value "$PROOF_DELTA_DESCRIPTOR" plaintext_sha256)
PROOF_RESULT_HASH=$(descriptor_value "$PROOF_DELTA_DESCRIPTOR" result_image_sha256)
ZERO_HASH=0000000000000000000000000000000000000000000000000000000000000000
for wrong_log in wrong-parent.out wrong-parent.err wrong-delta.out wrong-delta.err \
	wrong-result.out wrong-result.err; do
	: > "$TMP/$wrong_log"
done
if ! AJO_DATA=/ajo/restore unshare -Ur chroot "$WORLD" /bin/ajo-engine /restore-proof \
	apply "$PROOF_PARENT" "$ZERO_HASH" "$PROOF_DELTA" "$PROOF_DELTA_HASH" \
	/ajo/restore/wrong-parent.sqlite "$PROOF_RESULT_HASH" > "$TMP/wrong-parent.out" 2> "$TMP/wrong-parent.err" &&
	grep -F 'restore proof parent sha256 mismatch' "$TMP/wrong-parent.err" >/dev/null 2>&1 &&
	[ ! -e "$WORLD/ajo/restore/wrong-parent.sqlite" ] &&
	! AJO_DATA=/ajo/restore unshare -Ur chroot "$WORLD" /bin/ajo-engine /restore-proof \
	apply "$PROOF_PARENT" "$PROOF_PARENT_HASH" "$PROOF_DELTA" "$ZERO_HASH" \
	/ajo/restore/wrong-delta.sqlite "$PROOF_RESULT_HASH" > "$TMP/wrong-delta.out" 2> "$TMP/wrong-delta.err" &&
	grep -F 'restore proof delta sha256 mismatch' "$TMP/wrong-delta.err" >/dev/null 2>&1 &&
	[ ! -e "$WORLD/ajo/restore/wrong-delta.sqlite" ] &&
	! AJO_DATA=/ajo/restore unshare -Ur chroot "$WORLD" /bin/ajo-engine /restore-proof \
	apply "$PROOF_PARENT" "$PROOF_PARENT_HASH" "$PROOF_DELTA" "$PROOF_DELTA_HASH" \
	/ajo/restore/wrong-result.sqlite "$ZERO_HASH" > "$TMP/wrong-result.out" 2> "$TMP/wrong-result.err" &&
	grep -F 'restore proof result sha256 mismatch' "$TMP/wrong-result.err" >/dev/null 2>&1 &&
	[ ! -e "$WORLD/ajo/restore/wrong-result.sqlite" ]; then
	pass '05c restore apply rejects wrong parent, delta, and result hashes without publishing output'
else
	sed -n '1,120p' "$TMP/wrong-parent.err" >&2
	sed -n '1,120p' "$TMP/wrong-delta.err" >&2
	sed -n '1,120p' "$TMP/wrong-result.err" >&2
	fail_assert '05c restore apply rejects wrong parent, delta, and result hashes without publishing output'
fi

stop_coordinator
ALPHA_LAST=$(descriptors_for alpha | tail -n 1)
BETA_LAST=$(descriptors_for beta.preview | tail -n 1)
ALPHA_GENERATION_ROOT=${ALPHA_LAST%/*}
ALPHA_SOURCE_ROOT=${ALPHA_GENERATION_ROOT%/*}
EMPTY_GENERATION=$ALPHA_SOURCE_ROOT/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
mkdir "$EMPTY_GENERATION"
EMPTY_GENERATION_COUNT=$(generation_count)
if start_coordinator && wait_for 'recovered empty generation reuse' empty_generation_reclaimed &&
	[ "$(generation_count)" -eq "$EMPTY_GENERATION_COUNT" ]; then
	pass '06a recovery immediately reclaims an empty generation without allocating another directory'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '06a recovery immediately reclaims an empty generation without allocating another directory'
fi
stop_coordinator

ALPHA_LAST=$(find "$EMPTY_GENERATION" -maxdepth 1 -type f -name '*.unit.tsv' -print)
BETA_LAST=$(descriptors_for beta.preview | tail -n 1)
GENERATIONS_BEFORE=$(generation_count)
# Alpha reuses the generation emptied by verified truncation; beta allocates one.
EXPECTED_GENERATIONS=$((GENERATIONS_BEFORE + 1))
ALPHA_KIND=$(descriptor_value "$ALPHA_LAST" kind)
ALPHA_NAME=${ALPHA_LAST##*/}
ALPHA_SEQUENCE=${ALPHA_NAME%.unit.tsv}
ALPHA_PAYLOAD=${ALPHA_LAST%/*}/$ALPHA_SEQUENCE.$ALPHA_KIND.age
printf 'X' | dd of="$ALPHA_PAYLOAD" bs=1 seek=20 count=1 conv=notrunc status=none
if ! grep -Fx "app${TAB}beta.preview" "$BETA_LAST" >/dev/null 2>&1; then fatal '06 descriptor tamper target is exact'; fi
sed -i "s/^app${TAB}beta\.preview$/app${TAB}beta.previem/" "$BETA_LAST"
if grep -Fx "app${TAB}beta.previem" "$BETA_LAST" >/dev/null 2>&1; then :; else fatal '06 descriptor tamper landed'; fi

if start_coordinator && wait_for 'degraded recovery projection' degraded_projection &&
	wait_for 'one fresh generation per broken source' expected_generations "$EXPECTED_GENERATIONS" &&
	[ "$(grep -c "backup_recovery${TAB}recovery_integrity_failure" "$CURRENT_LOG")" -ge 2 ] &&
	grep -Fx "result${TAB}degraded" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1; then
	TAMPER_UNITS=$(unit_count)
	sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" "INSERT INTO events(value) VALUES ('alpha-after-tamper');"
	if wait_for 'continued protection after tamper' more_units "$TAMPER_UNITS" &&
		[ "$(generation_count)" -eq "$EXPECTED_GENERATIONS" ] && no_empty_generations; then
		pass '06b tamper degrades loudly, starts fresh chains, and keeps protecting'
	else
		fail_assert '06 ciphertext and descriptor tamper degrade loudly but protection did not continue'
	fi
else
	sed -n '1,280p' "$CURRENT_LOG" >&2
	fail_assert '06 ciphertext and descriptor tamper degrade loudly and start fresh generations'
fi

stop_coordinator
ALPHA_LAST=$(descriptors_for alpha | tail -n 1)
ALPHA_GENERATION_ROOT=${ALPHA_LAST%/*}
ALPHA_SOURCE_ROOT=${ALPHA_GENERATION_ROOT%/*}
OVERCAP_GENERATION=$ALPHA_SOURCE_ROOT/ffffffffffffffffffffffffffffffff
mkdir "$OVERCAP_GENERATION"
OVERCAP_INDEX=0
while [ "$OVERCAP_INDEX" -le 4096 ]; do
	: > "$OVERCAP_GENERATION/entry-$OVERCAP_INDEX"
	OVERCAP_INDEX=$((OVERCAP_INDEX + 1))
done
if start_coordinator && wait_for 'recovery-failed source projection' recovery_failed_source_published; then
	BETA_BEFORE=$(descriptors_for beta.preview | wc -l | tr -d ' ')
	sqlite3 "$WORLD/ajo/data/beta.preview/state.sqlite" "INSERT INTO events(value) VALUES ('beta-after-recovery-failure');"
	if wait_for 'healthy source capture beside unrecoverable generation' more_units_for beta.preview "$BETA_BEFORE" &&
		[ "$(find "$OVERCAP_GENERATION" -type f -print | wc -l | tr -d ' ')" -eq 4097 ]; then
		pass '07 an over-cap generation blocks only its source, preserves its files, and leaves other protection running'
	else
		fail_assert '07 an over-cap generation was isolated but healthy-source protection or file preservation failed'
	fi
else
	sed -n '1,280p' "$CURRENT_LOG" >&2
	fail_assert '07 an over-cap generation is isolated to its source during recovery'
fi

rm -f "$WORLD/ajo/data/beta.preview/state.sqlite" "$WORLD/ajo/data/beta.preview/state.sqlite-wal" \
	"$WORLD/ajo/data/beta.preview/state.sqlite-shm"
if wait_for 'removed source leaves projection' source_absent beta.preview &&
	wait_for 'removed source observer closes' beta_observer_closed; then
	pass '08 a persistent data_version observer closes when its source disappears'
else
	fail_assert '08 a persistent data_version observer closes when its source disappears'
fi

stop_coordinator

# --- Off-host: the coordinator drains its spool into a fake Drive ---------

wait_longer() {
	wait_longer_label=$1
	shift
	wait_longer_count=0
	while [ "$wait_longer_count" -lt 800 ]; do
		if "$@"; then return 0; fi
		wait_longer_count=$((wait_longer_count + 1))
		sleep 0.05
	done
	printf '[ajo] [error] timed out: %s\n' "$wait_longer_label" >&2
	return 1
}

fake_drive_ready() {
	wget -q -O /dev/null "http://127.0.0.1:$FAKE_PORT/drive/v3/about" 2>/dev/null
}

off_host_word() {
	grep -Fx "off_host${TAB}$1" "$WORLD/ajo/state/bkp/last.tsv" >/dev/null 2>&1
}

off_host_ready() { off_host_word ready; }
off_host_degraded() { off_host_word degraded; }
off_host_reauth() { off_host_word reauth_required; }

spool_drained_off_host() {
	off_host_ready &&
		awk -F '\t' '$1 == "source" && $2 != "app" {
			rows++
			if ($7 != 0 || $10 !~ /^[1-9][0-9]*$/ || $11 !~ /^[1-9][0-9]*$/) bad++
		}
		END { exit rows < 2 || bad > 0 }' "$WORLD/ajo/state/bkp/last.tsv"
}

remote_mirror_identical() {
	find "$WORLD/ajo/bkp/remote" -type f -name '*.tsv' -print > "$TMP/remote-ledgers"
	[ -s "$TMP/remote-ledgers" ] || return 1
	while IFS= read -r mirror_ledger; do
		grep -Fx "verified${TAB}1" "$mirror_ledger" >/dev/null 2>&1 || return 1
		mirror_source=$(descriptor_value "$mirror_ledger" source) || return 1
		mirror_generation=$(descriptor_value "$mirror_ledger" generation) || return 1
		mirror_sequence=$(descriptor_value "$mirror_ledger" sequence) || return 1
		mirror_payload_id=$(descriptor_value "$mirror_ledger" payload_file_id) || return 1
		mirror_descriptor_id=$(descriptor_value "$mirror_ledger" descriptor_file_id) || return 1
		mirror_name=$(awk -v sequence="$mirror_sequence" 'BEGIN { printf "%020d", sequence }')
		mirror_root=$WORLD/ajo/bkp/spool/$mirror_source/$mirror_generation
		mirror_descriptor=$mirror_root/$mirror_name.unit.tsv
		[ -f "$mirror_descriptor" ] || return 1
		mirror_kind=$(descriptor_value "$mirror_descriptor" kind) || return 1
		cmp -s "$mirror_root/$mirror_name.$mirror_kind.age" "$FAKE_ROOT/blob/$mirror_payload_id" || return 1
		cmp -s "$mirror_descriptor" "$FAKE_ROOT/blob/$mirror_descriptor_id" || return 1
	done < "$TMP/remote-ledgers"
}

rm -rf "$OVERCAP_GENERATION"
# A payload larger than one 256 KiB chunk, so resumable chunking and the
# ranged readback loop run against real bytes, not only the scripted tests.
sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" \
	"INSERT INTO events(value) VALUES (hex(randomblob(220000)));"
FAKE_ROOT=$TMP/fake-drive
FAKE_PORT=${AJO_BKP_FAKE_PORT:-18473}
mkdir -p "$FAKE_ROOT"
FAKE_DRIVE_ROOT=$FAKE_ROOT FAKE_DRIVE_TOKEN_SECONDS=2 \
	php -S "127.0.0.1:$FAKE_PORT" "$PACKAGE/tests/fake-drive.php" \
	> "$TMP/fake-drive.log" 2>&1 &
FAKE_DRIVE_PID=$!
wait_for 'fake drive responds' fake_drive_ready || fatal '09 fake drive server starts'
DRIVE_ORIGIN=http://127.0.0.1:$FAKE_PORT

# The connection record is sealed by the real ceremony: device flow against
# the fake, account fingerprint, root folder creation, and one probe object
# surviving the exact upload-then-full-readback path.
run_connect() {
	(
		trap - 0 1 2 15
		export AJO_BKP_CLIENT_ID=client-test-only
		export AJO_BKP_CLIENT_SECRET=secret-test-only
		# The ceremony engine obeys the same egress boundary as the
		# coordinator, so it gets the same private namespace and in-namespace
		# fake at 192.0.3.1.
		# shellcheck disable=SC2031
		export AJO_BKP_TEST_DRIVE_ORIGIN=http://192.0.3.1:$FAKE_PORT
		if [ -n "${CONNECT_PIN_ACCOUNT:-}" ]; then
			export AJO_BKP_PIN_ACCOUNT=$CONNECT_PIN_ACCOUNT
			export AJO_BKP_PIN_ROOT=$CONNECT_PIN_ROOT
		fi
		# shellcheck disable=SC2016
		exec unshare -Urnpf -m sh -c \
			'export PATH=/usr/sbin:/sbin:$PATH; ip link set lo up && ip addr add 192.0.3.1/32 dev lo && FAKE_DRIVE_ROOT="$2" FAKE_DRIVE_TOKEN_SECONDS=2 php -S "192.0.3.1:$3" "$4/tests/fake-drive.php" > "$2/namespace-fake.log" 2>&1 & tries=0; until wget -q -O /dev/null "http://192.0.3.1:$3/drive/v3/about" 2>/dev/null; do tries=$((tries + 1)); [ "$tries" -lt 100 ] || exit 1; sleep 0.05; done; mount -o bind /dev/random "$1/dev/random" && mount -o bind /dev/urandom "$1/dev/urandom" && mount -t proc proc "$1/proc" && exec chroot "$1" /bin/ajo-engine /connect' \
			ajo-backup-connect "$WORLD" "$FAKE_ROOT" "$FAKE_PORT" "$PACKAGE"
	) > "$TMP/connect.log" 2>&1
}

if run_connect &&
	grep -F '[ajo] backup target connected' "$TMP/connect.log" >/dev/null 2>&1 &&
	grep -F 'enter code FAKE-CODE' "$TMP/connect.log" >/dev/null 2>&1 &&
	[ "$(cat "$FAKE_ROOT/device-polls")" -ge 2 ] &&
	grep -Fx "permission_id${TAB}fake-permission-test-only" "$WORLD/ajo/bkp/drive.tsv" >/dev/null 2>&1 &&
	grep -Fx "refresh_token${TAB}fake-refresh-test-only" "$WORLD/ajo/bkp/drive.tsv" >/dev/null 2>&1; then
	CONNECT_ROOT_ID=$(descriptor_value "$WORLD/ajo/bkp/drive.tsv" root_id)
	if [ -f "$FAKE_ROOT/meta/$CONNECT_ROOT_ID.json" ] &&
		grep -F 'google-apps.folder' "$FAKE_ROOT/meta/$CONNECT_ROOT_ID.json" >/dev/null 2>&1; then
		pass '09a the connect ceremony walks the device flow, seals the record, and proves the target with a probe'
	else
		sed -n '1,120p' "$TMP/connect.log" >&2
		fail_assert '09a the connect ceremony did not create the sealed root folder'
	fi
else
	sed -n '1,120p' "$TMP/connect.log" >&2
	sed -n '1,40p' "$TMP/fake-drive.log" >&2
	fail_assert '09a the connect ceremony walks the device flow, seals the record, and proves the target with a probe'
fi

# The mirror comparison joins the wait: a generation rotating in the same
# instant binds a fresh unverified ledger, so one late sample must not
# condemn a converging drain.
drained_and_mirrored() {
	spool_drained_off_host && remote_mirror_identical
}

if start_coordinator && wait_longer 'spool drained off-host' drained_and_mirrored; then
	pass '09 every sealed unit uploads, verifies by full readback, and the remote mirror is byte-identical'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	sed -n '1,60p' "$TMP/fake-drive.log" >&2
	printf '[ajo] projection at failure:\n' >&2
	cat "$WORLD/ajo/state/bkp/last.tsv" >&2
	fail_assert '09 every sealed unit uploads, verifies by full readback, and the remote mirror is byte-identical'
fi

CORRUPT_NEXT=$(awk -v counter="$(cat "$FAKE_ROOT/counter")" 'BEGIN { printf "fake0id%013d", counter + 1 }')
touch "$FAKE_ROOT/corrupt/$CORRUPT_NEXT"
sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" "INSERT INTO events(value) VALUES ('alpha-off-host-corrupt');"
if wait_longer 'corrupted readback degrades off-host health' off_host_degraded &&
	grep -F "backup_upload${TAB}alpha" "$CURRENT_LOG" >/dev/null 2>&1; then
	rm -f "$FAKE_ROOT/corrupt/$CORRUPT_NEXT"
	if wait_longer 'off-host health repairs after the corruption clears' spool_drained_off_host; then
		pass '09b a tampered readback degrades loudly and a clean retry repairs protection'
	else
		sed -n '1,240p' "$CURRENT_LOG" >&2
		printf '[ajo] projection at repair failure:\n' >&2
		cat "$WORLD/ajo/state/bkp/last.tsv" >&2
		fail_assert '09b off-host health did not repair after the corruption cleared'
	fi
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '09b a tampered readback did not degrade off-host health'
fi

touch "$FAKE_ROOT/revoked"
sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" "INSERT INTO events(value) VALUES ('alpha-off-host-revoked');"
if wait_longer 'revoked grant surfaces the reauthorization boundary' off_host_reauth; then
	pass '09c a revoked grant publishes reauth_required and stops uploading without dying'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '09c a revoked grant did not surface reauth_required'
fi

stop_coordinator

# --- Off-host restore: a point reconstructed purely from the catalog ------

RESTORE_SRC=
RESTORE_GEN=
for restore_candidate in $(find "$WORLD/ajo/bkp/remote" -mindepth 2 -maxdepth 2 -type d -print | sort); do
	restore_ledgers=$(find "$restore_candidate" -maxdepth 1 -type f -name '*.tsv' -print | wc -l | tr -d ' ')
	[ "$restore_ledgers" -ge 2 ] || continue
	restore_unverified=0
	find "$restore_candidate" -maxdepth 1 -type f -name '*.tsv' -print > "$TMP/restore-ledgers"
	while IFS= read -r restore_ledger; do
		grep -Fx "verified${TAB}1" "$restore_ledger" >/dev/null 2>&1 ||
			restore_unverified=$((restore_unverified + 1))
	done < "$TMP/restore-ledgers"
	[ "$restore_unverified" -eq 0 ] || continue
	restore_src_dir=${restore_candidate%/*}
	restore_gen_name=${restore_candidate##*/}
	restore_src_name=${restore_src_dir##*/}
	restore_spool_count=$(find "$WORLD/ajo/bkp/spool/$restore_src_name/$restore_gen_name" \
		-maxdepth 1 -type f -name '*.unit.tsv' -print 2>/dev/null | wc -l | tr -d ' ')
	[ "$restore_spool_count" -eq "$restore_ledgers" ] || continue
	RESTORE_SRC=$restore_src_name
	RESTORE_GEN=$restore_gen_name
	break
done
[ -n "$RESTORE_SRC" ] || fatal '10 no fully verified multi-unit generation exists to restore'

RESTORE_REMOTE_DIR=$TMP/remote-restore
RESTORE_ROOT_ID=$(descriptor_value "$WORLD/ajo/bkp/drive.tsv" root_id) ||
	fatal '10 the sealed connection names no root folder'
find "$WORLD/ajo/restore" -mindepth 1 -maxdepth 1 -type f -delete
RESTORED=
if node "$PACKAGE/tests/restore-remote.mjs" "$DRIVE_ORIGIN" "$RESTORE_ROOT_ID" \
	"$RESTORE_SRC" "$RESTORE_GEN" "$RESTORE_REMOTE_DIR" fake-access-test-only \
	> "$TMP/restore-remote.out" 2> "$TMP/restore-remote.err" &&
	grep -q '^restored_units	[2-9]' "$TMP/restore-remote.out" &&
	restore_generation "$RESTORE_REMOTE_DIR" && [ -f "$RESTORED" ]; then
	REMOTE_LAST=$(find "$RESTORE_REMOTE_DIR" -maxdepth 1 -type f -name '*.unit.tsv' -print | sort | tail -n 1)
	REMOTE_CHAIN=$(descriptor_value "$REMOTE_LAST" result_image_sha256)
	REMOTE_RESTORED=$(sha256sum "$RESTORED" | awk '{ print $1 }')
	if [ -n "$REMOTE_CHAIN" ] && [ -n "$REMOTE_RESTORED" ] &&
		[ "$REMOTE_RESTORED" = "$REMOTE_CHAIN" ] &&
		[ "$(sqlite3 -readonly "$RESTORED" 'PRAGMA integrity_check;')" = ok ]; then
		pass '10 a point restored entirely from the remote catalog matches its sealed chain'
	else
		fail_assert "10 the remotely restored image does not match its chain (chain ${REMOTE_CHAIN:-missing}, restored ${REMOTE_RESTORED:-missing})"
	fi
else
	sed -n '1,80p' "$TMP/restore-remote.err" >&2
	sed -n '1,80p' "$TMP/verify-descriptor.err" >&2
	sed -n '1,80p' "$TMP/age.err" >&2
	fail_assert '10 a point restored entirely from the remote catalog matches its sealed chain'
fi

# --- Retention: refuse blind, absorb one failure, retire covered history --

populated_generations() {
	find "$WORLD/ajo/bkp/spool/$1" -mindepth 2 -maxdepth 2 -type f -name '*.unit.tsv' -print 2>/dev/null |
		sed 's#/[^/]*$##' | sort -u | wc -l | tr -d ' '
}

gc_refused() {
	grep -F 'backup_gc' "$CURRENT_LOG" | grep -Fq 'closure failed'
}

gc_completed() {
	grep -q "^\[ajo\] backup_gc${TAB}" "$CURRENT_LOG" &&
		[ "$(populated_generations "$ALPHA_SRC")" -le 2 ] &&
		[ "$(populated_generations "$CLOSED_SRC")" -le 2 ]
}

ALPHA_SRC=$(descriptors_for alpha | head -n 1 | sed 's#.*/spool/##; s#/.*##')
CLOSED_SRC=$(descriptors_for closed | head -n 1 | sed 's#.*/spool/##; s#/.*##')
[ -n "$ALPHA_SRC" ] && [ -n "$CLOSED_SRC" ] ||
	fatal '11 cannot identify the retention subjects'

# Seed deterministic history: two-second generations and three spaced
# commits give alpha several complete, fully uploaded chains to retire,
# independent of how many ambient rotations earlier phases produced.
rm -f "$FAKE_ROOT/revoked"
GENERATION_SECONDS=2
start_coordinator || fatal '11 retention history seeding coordinator failed to start'
SEED_INDEX=0
while [ "$SEED_INDEX" -lt 3 ]; do
	sqlite3 "$WORLD/ajo/data/alpha/main.sqlite" \
		"INSERT INTO events(value) VALUES ('alpha-retention-$SEED_INDEX');"
	sleep 2.5
	SEED_INDEX=$((SEED_INDEX + 1))
done
wait_longer 'seeded retention history drains off-host' spool_drained_off_host ||
	fatal '11 seeded retention history did not drain'
stop_coordinator
GENERATION_SECONDS=60
ALPHA_GENS_BEFORE=$(populated_generations "$ALPHA_SRC")
CLOSED_GENS_BEFORE=$(populated_generations "$CLOSED_SRC")
[ "$ALPHA_GENS_BEFORE" -ge 3 ] ||
	fatal '11 alpha does not carry enough history to retire'

RETAIN_GENERATIONS=1
touch "$FAKE_ROOT/truncate-listing"
if start_coordinator && wait_longer 'truncated listing refuses retirement' gc_refused &&
	[ "$(populated_generations "$ALPHA_SRC")" -eq "$ALPHA_GENS_BEFORE" ] &&
	[ "$(populated_generations "$CLOSED_SRC")" -eq "$CLOSED_GENS_BEFORE" ] &&
	! grep -q "^\[ajo\] backup_gc${TAB}" "$CURRENT_LOG"; then
	pass '11 a silently truncated catalog refuses retirement and deletes nothing'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '11 a silently truncated catalog refuses retirement and deletes nothing'
fi
stop_coordinator

rm -f "$FAKE_ROOT/truncate-listing"
touch "$FAKE_ROOT/fail-delete"
if start_coordinator && wait_longer 'retirement completes through one failed removal' gc_completed &&
	[ ! -e "$FAKE_ROOT/fail-delete" ] &&
	[ "$(populated_generations "$ALPHA_SRC")" -lt "$ALPHA_GENS_BEFORE" ] &&
	wait_longer 'protection stays drained after retirement' spool_drained_off_host; then
	pass '11b retirement retires only covered history and absorbs an injected removal failure'
else
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '11b retirement retires only covered history and absorbs an injected removal failure'
fi
stop_coordinator

# --- Lost host: the kit pins recover access; the pre-loss point survives --

KIT_ROOT_ID=$(descriptor_value "$WORLD/ajo/bkp/drive.tsv" root_id) ||
	fatal '12 the sealed connection names no root folder'
KIT_WRITER_KEY=$(descriptor_value "$WORLD/ajo/state/bkp/last.tsv" writer_public_key_ed25519) ||
	fatal '12 the projection names no writer public key for the kit'
KIT_WRITER_KEY_ID=$(descriptor_value "$WORLD/ajo/state/bkp/last.tsv" writer_key_id) ||
	fatal '12 the projection names no writer key id for the kit'
PRE_LOSS_DESCRIPTOR=$(descriptors_for closed | tail -n 1)
[ -n "$PRE_LOSS_DESCRIPTOR" ] || fatal '12 no pre-loss closed chain exists'
PRE_LOSS_GEN=${PRE_LOSS_DESCRIPTOR%/*}
PRE_LOSS_GEN_NAME=${PRE_LOSS_GEN##*/}
PRE_LOSS_HASH=$(descriptor_value "$PRE_LOSS_DESCRIPTOR" result_image_sha256) ||
	fatal '12 the pre-loss chain names no result hash'

printf 'imposter-permission-test-only' > "$FAKE_ROOT/permission"
CONNECT_PIN_ACCOUNT=fake-permission-test-only
CONNECT_PIN_ROOT=$KIT_ROOT_ID
rm -f "$WORLD/ajo/bkp/drive.tsv"
if ! run_connect &&
	grep -F 'different Google account' "$TMP/connect.log" >/dev/null 2>&1 &&
	[ ! -e "$WORLD/ajo/bkp/drive.tsv" ]; then
	pass '12 a pinned recovery refuses a consent completed by another account before sealing anything'
else
	sed -n '1,80p' "$TMP/connect.log" >&2
	fail_assert '12 a pinned recovery refuses a consent completed by another account before sealing anything'
fi
rm -f "$FAKE_ROOT/permission"

# Total local loss: spool, ledgers, writer keys, and the sealed record all
# vanish with the host. Only the kit pins and the remote catalog survive.
find "$WORLD/ajo/bkp" -mindepth 1 -delete
RETAIN_GENERATIONS=
if run_connect &&
	grep -F '[ajo] backup target connected' "$TMP/connect.log" >/dev/null 2>&1 &&
	grep -Fx "root_id${TAB}$KIT_ROOT_ID" "$WORLD/ajo/bkp/drive.tsv" >/dev/null 2>&1 &&
	start_coordinator && wait_longer 'fresh baselines drain after recovery' spool_drained_off_host; then
	RESTORE_KIT_DIR=$TMP/kit-restore
	find "$WORLD/ajo/restore" -mindepth 1 -maxdepth 1 -type f -delete
	RESTORED=
	if node "$PACKAGE/tests/restore-remote.mjs" "$DRIVE_ORIGIN" "$KIT_ROOT_ID" \
		"$CLOSED_SRC" "$PRE_LOSS_GEN_NAME" "$RESTORE_KIT_DIR" fake-access-test-only \
		> "$TMP/kit-restore.out" 2> "$TMP/kit-restore.err" &&
		RESTORE_PUBLIC_KEY=$KIT_WRITER_KEY RESTORE_WRITER_KEY_ID=$KIT_WRITER_KEY_ID \
			restore_generation "$RESTORE_KIT_DIR" && [ -f "$RESTORED" ] &&
		KIT_RESTORED_HASH=$(sha256sum "$RESTORED" | awk '{ print $1 }') &&
		[ -n "$KIT_RESTORED_HASH" ] && [ "$KIT_RESTORED_HASH" = "$PRE_LOSS_HASH" ]; then
		pass '12b after total local loss the kit pins recover the target and the pre-loss point restores'
	else
		sed -n '1,80p' "$TMP/kit-restore.err" >&2
		sed -n '1,80p' "$TMP/verify-descriptor.err" >&2
		sed -n '1,80p' "$TMP/age.err" >&2
		fail_assert '12b after total local loss the kit pins recover the target and the pre-loss point restores'
	fi
else
	sed -n '1,80p' "$TMP/connect.log" >&2
	sed -n '1,240p' "$CURRENT_LOG" >&2
	fail_assert '12b after total local loss the kit pins recover the target and the pre-loss point restores'
fi
CONNECT_PIN_ACCOUNT=
CONNECT_PIN_ROOT=
stop_coordinator

if [ "$FAILURES" -ne 0 ]; then
	printf '[ajo] [error] backup harness failed: %s assertion(s)\n' "$FAILURES" >&2
	exit 1
fi
printf '[ajo] backup harness passed: 25 assertions\n'
