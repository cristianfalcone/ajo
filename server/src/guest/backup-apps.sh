#!/bin/sh
# backup-apps: every App data leaf becomes a crash-consistent archive under
# /var/lib/ajo-backups/<app>/, checksummed, read back whole, retained two
# deep. Runs as root from /etc/crontabs/root daily, and on demand over a
# root SSH session. EVERY run publishes ajo.backup.state/v1 -- the
# containment sweep's lesson: cron discards stderr, and a backup that only
# complained there never happened as far as the operator can tell.
#
# Why root: the App parent's cgroup.freeze file is root-owned and outside the
# delegated management interface. Freezing that parent covers the launcher
# and payload leaves together, and a frozen App around its tar makes the
# archive exactly what a power loss would leave: sqlite recovers its journal
# on open -- the same contract, taken deliberately. The tar crosses BACK to
# the operator with
# su: the leaves belong to the operator user namespace, and the archives
# stay the operator's to carry off the machine. Env files
# (/var/lib/ajo-env) live outside the leaves and are never archived:
# secrets return by the operator's hand, not from a backup.
# Embedded awk/ash bodies expand in their own processes; cleanup is trap-owned,
# and the root-owned runtime config deliberately is not in the source tree.
# shellcheck disable=SC1091,SC2015,SC2016,SC2329
set -eu
LC_ALL=C
export LC_ALL
cd /

data_root=/var/lib/ajo-data
backup_root=/var/lib/ajo-backups
backup_state_dir=/var/lib/ajo-state/backup
cgroup_base=/sys/fs/cgroup/ajo
archive_cgroup=$cgroup_base/.backup-$$
boundary=/usr/local/libexec/ajo/app-boundary
deploy_lock=/var/lib/ajo-ops/deploy/lock
keep=2

# These refusal budgets bound backup measurement and duplication work. They do
# not claim to limit what a running tenant can write. Apparent bytes
# deliberately include sparse holes.
max_apparent_bytes=536870912
max_entries=50000

# The archive worker gets at most half of the canonical host's one CPU, 64 MiB
# of memory, and five minutes. tar/gzip streams normal leaves well below the
# memory ceiling; the CPU share keeps nginx and the Apps schedulable.
archive_memory_max=67108864
archive_cpu_max="50000 100000"
operation_timeout=300

rows_file=
apparent_file=
entries_file=
archive_temp=
frozen_app=

# Rename-published like every projection; last-wins, readers never see a
# torn file. Root writes it, the admin reads it through /ajo/state.
publish() {
	/bin/busybox mkdir -p "$backup_state_dir" || return 1
	backup_temp=$backup_state_dir/.last.tsv.$$
	{
		printf 'schema\tajo.backup.state/v1\n'
		printf 'generated\t%s\n' "$(/bin/busybox date +%s)"
		printf 'result\t%s\n' "$1"
		printf 'reason\t%s\n' "$2"
		/bin/busybox cat "$rows_file"
	} > "$backup_temp" &&
		/bin/busybox chmod 0644 "$backup_temp" &&
		/bin/busybox mv -f -- "$backup_temp" "$backup_state_dir/last.tsv" || {
		/bin/busybox rm -f -- "$backup_temp"
		return 1
	}
}

row() {
	printf 'backup\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" \
		>> "$rows_file"
}

# The freezer is judged by reading it back, both ways: a freeze that did
# not land would tar a live database, and a thaw that did not land is an
# outage wearing a success message.
freeze() {
	freeze_file=$cgroup_base/$1/cgroup.freeze
	[ -f "$freeze_file" ] || return 1
	echo 1 > "$freeze_file" 2>/dev/null || return 1
	[ "$(/bin/busybox cat "$freeze_file" 2>/dev/null)" = 1 ]
}

thaw() {
	freeze_file=$cgroup_base/$1/cgroup.freeze
	[ -f "$freeze_file" ] || return 0
	echo 0 > "$freeze_file" 2>/dev/null &&
		[ "$(/bin/busybox cat "$freeze_file" 2>/dev/null)" = 0 ]
}

prepare_archive_cgroup() {
	/bin/busybox grep -qw memory /sys/fs/cgroup/cgroup.controllers 2>/dev/null ||
		return 1
	/bin/busybox grep -qw cpu /sys/fs/cgroup/cgroup.controllers 2>/dev/null ||
		return 1
	printf '%s\n' '+memory +cpu' > /sys/fs/cgroup/cgroup.subtree_control \
		2>/dev/null || return 1
	/bin/busybox mkdir -p "$cgroup_base" || return 1
	printf '%s\n' '+memory +cpu' > "$cgroup_base/cgroup.subtree_control" \
		2>/dev/null || return 1
	/bin/busybox mkdir "$archive_cgroup" || return 1
	printf '%s\n' "$archive_memory_max" > "$archive_cgroup/memory.max" \
		2>/dev/null || return 1
	printf '%s\n' "$archive_cpu_max" > "$archive_cgroup/cpu.max" \
		2>/dev/null || return 1
	[ "$(/bin/busybox cat "$archive_cgroup/memory.max" 2>/dev/null)" = \
		"$archive_memory_max" ] || return 1
	[ "$(/bin/busybox cat "$archive_cgroup/cpu.max" 2>/dev/null)" = \
		"$archive_cpu_max" ]
}

# Stop anything the timeout left behind before the App thaws. cgroup.kill is
# the atomic path on this kernel; the PID loop is a fail-closed fallback for a
# kernel that exposes the controllers but not that file.
stop_workers() {
	[ -d "$archive_cgroup" ] || return 0
	worker_pids=$(/bin/busybox cat "$archive_cgroup/cgroup.procs" 2>/dev/null) ||
		return 1
	[ -n "$worker_pids" ] || return 0
	if [ -f "$archive_cgroup/cgroup.kill" ]; then
		printf '1\n' > "$archive_cgroup/cgroup.kill" 2>/dev/null || return 1
	else
		for worker_pid in $worker_pids; do
			case $worker_pid in '' | *[!0-9]*) return 1 ;; esac
			/bin/busybox kill -KILL "$worker_pid" 2>/dev/null || {
				[ ! -d "/proc/$worker_pid" ] || return 1
			}
		done
	fi
	worker_wait=0
	while [ "$worker_wait" -lt 5 ]; do
		worker_pids=$(/bin/busybox cat "$archive_cgroup/cgroup.procs" \
			2>/dev/null) || return 1
		[ -n "$worker_pids" ] || return 0
		worker_wait=$((worker_wait + 1))
		/bin/busybox sleep 1
	done
	return 1
}

# The wrapper moves itself before exec, so su, podman-unshare, tar and every
# descendant inherit the constrained cgroup without a launch race.
run_constrained() {
	/bin/busybox timeout -k 5 "$operation_timeout" /bin/busybox ash -c '
		cgroup_path=$1
		shift
		printf "%s" "$$" > "$cgroup_path/cgroup.procs" || exit 125
		exec "$@"
	' ajo-backup "$archive_cgroup" "$@" 9>&-
}

run_bounded() {
	if run_constrained "$@"; then
		operation_status=0
	else
		operation_status=$?
	fi
	stop_workers || return 125
	return "$operation_status"
}

release_freeze() {
	[ "$frozen_app" = "$1" ] || return 0
	thaw "$1" || return 1
	frozen_app=
}

# EXIT owns thaw. HUP/INT/TERM only choose the status and converge here. A
# timeout kills the child, while a signal can interrupt the sweep itself; both
# stop the cgroup worker before the freezer is released.
cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	if ! stop_workers; then
		printf '[ajo] [error] backup-apps: cannot stop the backup worker\n' >&2
		cleanup_status=1
	fi
	if [ -n "$frozen_app" ] && ! thaw "$frozen_app"; then
		printf '[ajo] [error] backup-apps: %s did not thaw during cleanup\n' \
			"$frozen_app" >&2
		cleanup_status=1
	fi
	[ -z "$rows_file" ] || /bin/busybox rm -f -- "$rows_file"
	[ -z "$apparent_file" ] || /bin/busybox rm -f -- "$apparent_file"
	[ -z "$entries_file" ] || /bin/busybox rm -f -- "$entries_file"
	[ -z "$archive_temp" ] || /bin/busybox rm -f -- "$archive_temp"
	if [ -d "$archive_cgroup" ] && ! /bin/busybox rmdir "$archive_cgroup"; then
		printf '[ajo] [error] backup-apps: cannot remove the backup cgroup\n' >&2
		cleanup_status=1
	fi
	exit "$cleanup_status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

rows_file=$(/bin/busybox mktemp) || exit 1
apparent_file=$(/bin/busybox mktemp) || exit 1
entries_file=$(/bin/busybox mktemp) || exit 1

# Every holder of the deployment lock (deploys, lifecycle verbs, preview
# retirement, an overlapping sweep) excludes the others. `command` keeps a
# failed open from exiting before the reason is published.
lock_deploy() {
	command exec 9> "$deploy_lock" && /bin/busybox flock 9 && return 0
	printf '[ajo] [error] backup-apps: cannot take the deployment lock\n' >&2
	publish failed deploy_lock_failed
	exit 1
}

# Only this sweep writes partials, always under the lock, so any partial
# found under it was left by an interrupted run. Partials hold the backup
# quota and the host reserve, so they go before anything is measured, in
# every backup directory, including those of Apps whose data is gone. Neither
# the glob nor rm follows a symlinked entry.
lock_deploy
for partial_dir in "$backup_root"/*; do
	[ -d "$partial_dir" ] && [ ! -L "$partial_dir" ] || continue
	for partial in "$partial_dir"/.partial.*.tar.gz; do
		[ -e "$partial" ] || [ -L "$partial" ] || continue
		/bin/busybox rm -f -- "$partial" && continue
		printf '[ajo] [error] backup-apps: cannot remove the stale partial %s\n' \
			"$partial" >&2
		exec 9>&-
		publish failed partial_cleanup_failed
		exit 1
	done
done
exec 9>&-

if ! "$boundary" floor backup; then
	printf '[ajo] [error] backup-apps: host storage reserve is unavailable\n' >&2
	publish failed host_floor_low
	exit 1
fi

# One du line of apparent bytes; sparse holes count.
apparent() {
	: > "$apparent_file"
	run_bounded /bin/busybox du -sxb "$1" > "$apparent_file" || return 1
	/bin/busybox awk '
		NR == 1 && $1 ~ /^[0-9]+$/ { value = $1 }
		END { if (NR != 1 || value == "") exit 1; print value }
	' "$apparent_file"
}

# The budget measures what the tar archives: the leaf without its spool.
measure_leaf() {
	: > "$entries_file"
	apparent_bytes=$(apparent "$leaf") || return 1
	if [ -n "$spool" ]; then
		spool_bytes=$(apparent "$spool") || return 1
		apparent_bytes=$((apparent_bytes - spool_bytes))
	fi
	# One byte per entry, batched through find's `+` form: hostile path lengths
	# and newlines never become output, and even a huge tree cannot amplify the
	# counting scratch beyond its own entry count. An empty spool matches no path.
	if ! run_bounded /bin/busybox find "$leaf" -xdev -path "$spool" -prune -o -exec \
		/bin/busybox ash -c 'for entry do printf x; done' ajo-count '{}' + \
		> "$entries_file"
	then
		return 1
	fi
	entries=$(/bin/busybox stat -c %s "$entries_file") || return 1
	case $apparent_bytes in '' | *[!0-9]*) return 1 ;; esac
	case $entries in '' | *[!0-9]*) return 1 ;; esac
}

[ -d "$data_root" ] || { publish failed no_data_root; exit 1; }
if ! prepare_archive_cgroup; then
	printf '[ajo] [error] backup-apps: cannot constrain the backup worker\n' >&2
	publish failed worker_cgroup_failed
	exit 1
fi

# One App at a time under the deployment lock: every other holder waits only
# while this leaf is captured, so the App cannot change between the running
# state read here and its thaw. The caller tests this function, which turns
# `set -e` off inside it: every step that can fail is checked explicitly.
backup_leaf() {
	taken=$(/bin/busybox date +%s) || return 1
	dest_dir=$backup_root/$app
	archive=$dest_dir/$app-$taken.tar.gz
	if ! /bin/busybox mkdir -p "$dest_dir" ||
		! /bin/busybox chown 1000:1000 "$dest_dir"; then
		return 1
	fi
	# Rootless containers are the operator's; root asks podman through the
	# operator. A failed listing is a failed SWEEP: a running App would be
	# tarred live because nothing said to freeze it -- never an empty list
	# mistaken for an idle host.
	running=$(/bin/busybox su -s /bin/ash ajo-ops -c \
		"podman ps --format '{{.Names}}'" 9>&- 2>/dev/null) || {
		printf '[ajo] [error] backup-apps: cannot list containers through the operator\n' >&2
		publish failed operator_listing_failed
		exit 1
	}
	if printf '%s\n' "$running" | /bin/busybox grep -Fqx "$app"; then
		if ! freeze "$app"; then
			# Running but not freezable means the synchronous launch boundary
			# drifted. This leaf waits rather than get a torn copy.
			printf '[ajo] [error] backup-apps: cannot freeze %s\n' "$app" >&2
			return 1
		fi
		frozen_app=$app
	fi
	# The admin's uploads spool holds transient chunks that alone can exceed
	# the budget; it stays out of the measure and the archive, so it never
	# pushes the accounts database beside it over the budget.
	spool=
	if [ "$app" = admin ] && [ -d "$leaf/uploads" ] && [ ! -L "$leaf/uploads" ]; then
		spool=$leaf/uploads
	fi
	if ! measure_leaf; then
		printf '[ajo] [error] backup-apps: cannot measure the backup budget for %s\n' \
			"$app" >&2
		thaw_leaf
		return 1
	fi
	if [ "$apparent_bytes" -gt "$max_apparent_bytes" ] ||
		[ "$entries" -gt "$max_entries" ]
	then
		printf '[ajo] [error] backup-apps: %s exceeds its backup budget (apparent_bytes=%s/%s entries=%s/%s)\n' \
			"$app" "$apparent_bytes" "$max_apparent_bytes" \
			"$entries" "$max_entries" >&2
		thaw_leaf
		return 1
	fi
	archive_temp=$dest_dir/.partial.$$.tar.gz
	if run_bounded /bin/busybox su -s /bin/ash ajo-ops -c \
		"exec podman unshare tar -czf '$archive_temp' ${spool:+--exclude='$app/uploads'} -C '$data_root' '$app'" \
		>/dev/null 2>&1
	then
		tar_status=0
	else
		tar_status=$?
	fi
	thaw_leaf
	# The archive is only a backup once it read back whole.
	if [ "$tar_status" -ne 0 ] ||
		! /bin/busybox tar -tzf "$archive_temp" >/dev/null 2>&1
	then
		return 1
	fi
	digest=$(/bin/busybox sha256sum "$archive_temp") || digest=
	digest=${digest%% *}
	case $digest in '' | *[!0-9a-f]*) digest=- ;; esac
	bytes=$(/bin/busybox stat -c %s "$archive_temp" 2>/dev/null) || bytes=
	if [ "$digest" = - ] || [ -z "$bytes" ] ||
		! /bin/busybox mv -f -- "$archive_temp" "$archive" ||
		! printf '%s  %s\n' "$digest" "${archive##*/}" > "$archive.sha256" ||
		! /bin/busybox chown 1000:1000 "$archive.sha256"
	then
		return 1
	fi
	archive_temp=
	# Retention: the newest $keep stay, the rest go with their sidecars.
	# Epochs are fixed-width for the next two centuries, so the reverse
	# lexical sort IS the numeric one. A retention failure fails this leaf
	# before its row, so each App gets exactly one row; the new archive stays.
	kept=0
	for candidate in $(/bin/busybox ls -1ar "$dest_dir" 2>/dev/null); do
		case $candidate in
			"$app"-*.tar.gz) ;;
			*) continue ;;
		esac
		kept=$((kept + 1))
		[ "$kept" -le "$keep" ] && continue
		/bin/busybox rm -f -- "$dest_dir/$candidate" \
			"$dest_dir/$candidate.sha256" || return 1
	done
	row "$app" "$taken" "$bytes" "$digest" ok
}

# A thaw that did not land is an outage: stop the sweep and say so.
thaw_leaf() {
	release_freeze "$app" && return 0
	printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
	row "$app" "$taken" 0 - failed
	publish failed thaw_failed
	exit 1
}

sweep_failed=
for leaf in "$data_root"/*; do
	[ -d "$leaf" ] || continue
	app=${leaf##*/}
	case $app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) continue ;;
	esac
	lock_deploy
	# Measured under the lock, right before this leaf writes: another holder
	# may have written while this sweep waited.
	if ! "$boundary" floor backup 9>&-; then
		printf '[ajo] [error] backup-apps: host storage reserve reached before %s\n' \
			"$app" >&2
		exec 9>&-
		row "$app" "$(/bin/busybox date +%s)" 0 - failed
		sweep_failed=yes
		break
	fi
	taken=
	if ! backup_leaf; then
		[ -z "$archive_temp" ] || /bin/busybox rm -f -- "$archive_temp"
		archive_temp=
		row "$app" "${taken:-$(/bin/busybox date +%s)}" 0 - failed
		sweep_failed=yes
	fi
	exec 9>&-
done
if ! stop_workers || ! /bin/busybox rmdir "$archive_cgroup"; then
	printf '[ajo] [error] backup-apps: cannot retire the backup worker cgroup\n' >&2
	publish failed worker_cleanup_failed
	exit 1
fi
archive_cgroup=
if [ -n "$sweep_failed" ]; then
	publish failed leaf_backup_failed
	exit 1
fi
publish ok '' || exit 1
exit 0
