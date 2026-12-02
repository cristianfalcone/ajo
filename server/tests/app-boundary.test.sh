#!/bin/sh
# Exercise actual boundary functions with filesystem/cgroup fixtures.
# Real quota enforcement and process migration belong to QEMU smoke.
# shellcheck disable=SC2016
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest/app-boundary.sh
resource_config=$root/src/guest/resource-limits.conf

# Only the extracted library redirects OS commands into private fixtures.
awk '
	/^read_claimed_port\(\) / { copying = 1 }
	/^verb=/ { exit }
	copying { print }
' "$subject" > "$work/functions.raw"
sed 's|/bin/busybox|"$boundary_busybox"|g' "$work/functions.raw" \
	> "$work/functions.sh"
boundary_busybox=$work/busybox
export boundary_busybox
cat > "$boundary_busybox" <<'FAKE'
#!/bin/sh
set -eu
command_name=$1
shift
case $command_name in
	stat)
		case $3 in
			"$import_root")
				case $2 in
					'%u:%g:%a') printf '%s\n' "${test_root_owner:-1000:1000:700}" ;;
					'%d') printf '%s\n' "${test_root_device:-1}" ;;
					*) exit 1 ;;
				esac
				;;
			/)
				[ "$2" = '%d' ] || exit 1
				printf '1\n'
				;;
			"$import_lock" | "$backup_lock") printf '0:0:600\n' ;;
			"$import_cgroup" | "$backup_cgroup") printf '%s\n' "${test_group_owner:-0:0:755}" ;;
			*) printf '%s\n' "${test_control_owner:-0:0}" ;;
		esac
		;;
	cat)
		# The fixture kernel empties a worker leaf once its cgroup.kill was written.
		case $1 in
			*/cgroup.procs)
				if [ "$(cat "${1%/*}/cgroup.kill")" = 1 ] && [ "${test_stuck:-0}" = 0 ]; then
					: > "$1"
				fi
				;;
		esac
		exec /bin/busybox cat "$@"
		;;
	awk)
		# A process's cgroup membership is the fixture's.
		for argument do :; done
		case $argument in
			/proc/*/cgroup)
				count=$#
				index=0
				for argument do
					index=$((index + 1))
					[ "$index" -ne "$count" ] || argument=$test_case/outside
					set -- "$@" "$argument"
				done
				shift "$count"
				;;
		esac
		exec /bin/busybox awk "$@"
		;;
	sleep) printf 'wait\n' >> "$test_case/calls" ;;
	df)
		case $1 in
			-Pk) available=${test_free_kib:-9999999} ;;
			-Pi) available=${test_free_inodes:-9999999} ;;
			*) exit 1 ;;
		esac
		printf 'Filesystem 1024-blocks Used Available Capacity Mounted\n'
		printf '/dev/mock 99999999 0 %s 0%% /\n' "$available"
		;;
	*) exec /bin/busybox "$command_name" "$@" ;;
esac
FAKE
chmod 0755 "$boundary_busybox"

# The generated production library invokes these per-case OS replacements.
# shellcheck disable=SC2329
new_case() {
	test_case=$work/$1
	import_root=$test_case/work
	import_cgroup=$test_case/cgroup
	import_lock=$test_case/lock
	backup_cgroup=$test_case/backup-cgroup
	backup_lock=$test_case/backup-lock
	export test_case import_root import_cgroup import_lock backup_cgroup backup_lock
	mkdir -p "$import_root"
	: > "$test_case/calls"
	for leaf in "$import_cgroup" "$backup_cgroup"; do
		mkdir -p "$leaf"
		: > "$leaf/cgroup.procs"
		: > "$leaf/cgroup.threads"
		: > "$leaf/cgroup.subtree_control"
		: > "$leaf/cgroup.kill"
		printf 'domain\n' > "$leaf/cgroup.type"
		printf 'max\n' > "$leaf/memory.max"
		printf 'max 100000\n' > "$leaf/cpu.max"
		printf 'max\n' > "$leaf/pids.max"
	done
	printf '0::/outside\n' > "$test_case/outside"
	# shellcheck source=../src/guest/lib.sh
	. "$root/src/guest/lib.sh"
	# shellcheck disable=SC1090,SC1091
	. "$work/functions.sh"
	# shellcheck disable=SC1090
	. "$resource_config"
	test_project_ready=0
	test_quota_ready=0
	verify_project_root() { return "$test_project_ready"; }
	verify_project_limit() {
		printf 'quota %s %s %s\n' "$1" "$2" "$3" >> "$test_case/calls"
		return "$test_quota_ready"
	}
	normalize_project_tree() {
		printf 'assign %s %s %s\n' "$2" "$3" "$4" >> "$test_case/calls"
	}
	enable_controllers() { printf 'controllers\n' >> "$test_case/calls"; }
	verify_membership() {
		[ "$1" = 123 ] && [ "$2" = /ajo-import ] &&
			[ "$(cat "$import_cgroup/cgroup.procs")" = 123 ] &&
			[ "$(cat "$import_cgroup/memory.max")" = 268435456 ] &&
			[ "$(cat "$import_cgroup/cpu.max")" = '50000 100000' ] &&
			[ "$(cat "$import_cgroup/pids.max")" = 128 ]
	}
	publish_storage() {
		# check_floor in the generated library assigns these measured thresholds.
		# shellcheck disable=SC2154
		printf '%s %s %s %s %s\n' "$1" "$2" "$3" \
			"$required_free_kib" "$required_free_inodes" > "$test_case/storage"
	}
}

(
	new_case ready
	prepare_worker import 123 || fail 'valid import was refused'
	grep -qx 'quota 300000 524288 16384' "$test_case/calls" ||
		fail 'import quota identity or limits changed'
	[ "$(cat "$import_cgroup/cgroup.procs")" = 123 ] ||
		fail 'worker was not placed after limits'
)
(
	new_case quota_failure
	test_quota_ready=1
	if prepare_worker import 123; then fail 'missing quota accepted'; fi
	[ ! -s "$import_cgroup/cgroup.procs" ] || fail 'worker moved without quota'
	! grep -q controllers "$test_case/calls" || fail 'continued after quota refusal'
)
(
	new_case occupied
	printf '999\n' > "$import_cgroup/cgroup.procs"
	if prepare_worker import 123; then fail 'prior descendants accepted'; fi
	[ "$(cat "$import_cgroup/memory.max")" = max ] ||
		fail 'occupied group was changed'
	[ "$(cat "$import_cgroup/cgroup.procs")" = 999 ] ||
		fail 'prior membership was overwritten'
)
(
	new_case child_group
	mkdir "$import_cgroup/child"
	if prepare_worker import 123; then fail 'subgroup accepted'; fi
	[ ! -s "$import_cgroup/cgroup.procs" ] || fail 'worker entered non-leaf'
)
(
	new_case delegated
	test_group_owner=1000:1000:755
	export test_group_owner
	if prepare_worker import 123; then fail 'operator-owned group accepted'; fi
)
(
	new_case stricter
	printf '64\n' > "$import_cgroup/pids.max"
	if prepare_worker import 123; then fail 'stricter pids limit was relaxed'; fi
	[ ! -s "$import_cgroup/cgroup.procs" ] || fail 'partial limits admitted worker'
)
(
	new_case concurrent
	: > "$import_lock"
	exec 8>"$import_lock"
	/bin/busybox flock -n 8 || fail 'cannot own fixture lock'
	if prepare_worker import 123; then fail 'concurrent helper accepted'; fi
	[ ! -s "$import_cgroup/cgroup.procs" ] || fail 'busy helper migrated worker'
)
(
	new_case initial_quota
	test_project_ready=1
	initialize_import_quota || fail 'empty provider root not initialized'
	grep -qx 'assign 300000 524288 16384' "$test_case/calls" ||
		fail 'wrong initial assignment'
)
(
	new_case stale_unassigned
	test_project_ready=1
	: > "$import_root/stale"
	if initialize_import_quota; then fail 'stale tree was relabeled'; fi
	! grep -q assign "$test_case/calls" || fail 'stale tree reached root normalizer'
)
(
	new_case existing_quota
	: > "$import_root/existing"
	initialize_import_quota || fail 'assigned retained workspace refused'
	! grep -q assign "$test_case/calls" || fail 'existing tree was renormalized'
)
(
	new_case other_filesystem
	test_root_device=2
	export test_root_device
	if verify_import_quota; then fail 'quota assumed across a mount'; fi
)
(
	new_case cleanup
	printf '999\n' > "$import_cgroup/cgroup.procs"
	finish_worker import 123 || fail 'external supervisor cleanup failed'
	[ "$(cat "$import_cgroup/cgroup.kill")" = 1 ] || fail 'fixed group not killed'
	[ ! -s "$import_cgroup/cgroup.procs" ] || fail 'cleanup did not wait for empty'
)
(
	new_case inside_cleanup
	printf '0::/ajo-import\n' > "$test_case/outside"
	if finish_worker import 123; then fail 'in-group supervisor accepted'; fi
	[ ! -s "$import_cgroup/cgroup.kill" ] || fail 'in-group supervisor killed itself'
)
(
	new_case unknown_membership
	printf 'unreadable\n' > "$test_case/outside"
	if finish_worker import 123; then fail 'invalid membership interpreted as outside'; fi
	[ ! -s "$import_cgroup/cgroup.kill" ] || fail 'unknown caller killed group'
)
(
	new_case cleanup_stuck
	test_stuck=1
	export test_stuck
	printf '999\n' > "$import_cgroup/cgroup.procs"
	if finish_worker import 123; then fail 'surviving processes reported clean'; fi
	[ "$(grep -c '^wait$' "$test_case/calls")" -eq 50 ] ||
		fail 'cleanup wait is not bounded'
)
(
	new_case floor
	check_floor import || fail 'ample import floor refused'
	[ "$(cat "$test_case/storage")" = 'ready  import 2097152 90960' ] ||
		fail 'import floor omits simultaneous private workspace'
	check_floor deploy || fail 'ample deploy floor refused'
	[ "$(cat "$test_case/storage")" = 'ready  deploy 1572864 74576' ] ||
		fail 'deployment floor changed'
	test_free_kib=2097151
	export test_free_kib
	if check_floor import; then fail 'low import blocks accepted'; fi
	grep -q '^refused free_space_below_reserve import ' "$test_case/storage" ||
		fail 'low blocks refusal not published'
	test_free_kib=2097152
	test_free_inodes=90959
	export test_free_kib test_free_inodes
	if check_floor import; then fail 'low import inodes accepted'; fi
	grep -q '^refused free_inodes_below_reserve import ' "$test_case/storage" ||
		fail 'low inodes refusal not published'
)
# The backup worker joins and drains its own leaf under the backup limit set,
# the import leaf untouched.
(
	new_case backup
	# The generated production library calls this replacement.
	# shellcheck disable=SC2329
	verify_membership() {
		[ "$1" = "$PPID" ] && [ "$2" = /ajo-backup ] &&
			[ "$(cat "$backup_cgroup/cgroup.procs")" = "$PPID" ]
	}
	prepare_worker backup "$PPID" || fail 'valid backup worker was refused'
	[ "$(cat "$backup_cgroup/memory.max")" = 67108864 ] &&
		[ "$(cat "$backup_cgroup/cpu.max")" = '50000 100000' ] &&
		[ "$(cat "$backup_cgroup/pids.max")" = 128 ] ||
		fail 'the backup leaf limits differ'
	! grep -q '^quota ' "$test_case/calls" || fail 'the backup worker checked the import quota'
	[ ! -s "$import_cgroup/cgroup.procs" ] || fail 'the backup worker entered the import leaf'
	printf '999\n' > "$backup_cgroup/cgroup.procs"
	finish_worker backup "$PPID" || fail 'the backup supervisor could not drain its leaf'
	[ "$(cat "$backup_cgroup/cgroup.kill")" = 1 ] && [ ! -s "$backup_cgroup/cgroup.procs" ] ||
		fail 'the backup leaf was not drained'
	[ ! -s "$import_cgroup/cgroup.kill" ] || fail 'draining the backup leaf killed the importer'
)
(
	new_case backup_stricter
	printf '64\n' > "$backup_cgroup/pids.max"
	if prepare_worker backup "$PPID"; then fail 'a stricter backup pids limit was relaxed'; fi
	[ ! -s "$backup_cgroup/cgroup.procs" ] || fail 'partial backup limits admitted the worker'
)
printf '[ajo] app-boundary worker contract tests passed\n'
