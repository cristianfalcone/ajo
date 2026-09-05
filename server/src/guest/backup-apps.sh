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
	' ajo-backup "$archive_cgroup" "$@"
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

if ! "$boundary" floor backup; then
	printf '[ajo] [error] backup-apps: host storage reserve is unavailable\n' >&2
	publish failed host_floor_low
	exit 1
fi

measure_leaf() {
	: > "$apparent_file"
	: > "$entries_file"
	if ! run_bounded /bin/busybox du -sxb "$leaf" > "$apparent_file"; then
		return 1
	fi
	apparent_bytes=$(/bin/busybox awk '
		NR == 1 && $1 ~ /^[0-9]+$/ { value = $1 }
		END { if (NR != 1 || value == "") exit 1; print value }
	' "$apparent_file") || return 1
	# One byte per entry, batched through find's `+` form: hostile path lengths
	# and newlines never become output, and even a huge tree cannot amplify the
	# counting scratch beyond its own entry count.
	if ! run_bounded /bin/busybox find "$leaf" -xdev -exec \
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

# Rootless containers are the operator's; root asks podman through the
# operator. A failed listing is a failed SWEEP: a running App would be
# tarred live because nothing said to freeze it -- never an empty list
# mistaken for an idle host.
running=$(/bin/busybox su -s /bin/ash ajo-ops -c \
	"podman ps --format '{{.Names}}'" 2>/dev/null) || {
	printf '[ajo] [error] backup-apps: cannot list containers through the operator\n' >&2
	publish failed operator_listing_failed
	exit 1
}

sweep_failed=
for leaf in "$data_root"/*; do
	[ -d "$leaf" ] || continue
	app=${leaf##*/}
	case $app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) continue ;;
	esac
	if ! "$boundary" floor backup; then
		printf '[ajo] [error] backup-apps: host storage reserve reached before %s\n' \
			"$app" >&2
		row "$app" "$(/bin/busybox date +%s)" 0 - failed
		sweep_failed=yes
		break
	fi
	taken=$(/bin/busybox date +%s)
	dest_dir=$backup_root/$app
	archive=$dest_dir/$app-$taken.tar.gz
	archive_temp=$dest_dir/.partial.$$.tar.gz
	if ! /bin/busybox mkdir -p "$dest_dir" ||
		! /bin/busybox chown 1000:1000 "$dest_dir"; then
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		continue
	fi
	frozen=
	if printf '%s\n' "$running" | /bin/busybox grep -Fqx "$app"; then
		if freeze "$app"; then
			frozen=yes
			frozen_app=$app
		else
			# Running but not freezable means the synchronous launch boundary
			# drifted. This leaf waits rather than get a torn copy.
			printf '[ajo] [error] backup-apps: cannot freeze %s\n' "$app" >&2
			row "$app" "$taken" 0 - failed
			sweep_failed=yes
			continue
		fi
	fi
	if ! measure_leaf; then
		printf '[ajo] [error] backup-apps: cannot measure the backup budget for %s\n' \
			"$app" >&2
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		if [ -n "$frozen" ] && ! release_freeze "$app"; then
			printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
			publish failed thaw_failed
			exit 1
		fi
		continue
	fi
	if [ "$apparent_bytes" -gt "$max_apparent_bytes" ] ||
		[ "$entries" -gt "$max_entries" ]
	then
		printf '[ajo] [error] backup-apps: %s exceeds its backup budget (apparent_bytes=%s/%s entries=%s/%s)\n' \
			"$app" "$apparent_bytes" "$max_apparent_bytes" \
			"$entries" "$max_entries" >&2
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		if [ -n "$frozen" ] && ! release_freeze "$app"; then
			printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
			publish failed thaw_failed
			exit 1
		fi
		continue
	fi
	if run_bounded /bin/busybox su -s /bin/ash ajo-ops -c \
		"exec podman unshare tar -czf '$archive_temp' -C '$data_root' '$app'" \
		>/dev/null 2>&1
	then
		tar_status=0
	else
		tar_status=$?
	fi
	if [ -n "$frozen" ] && ! release_freeze "$app"; then
		printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
		row "$app" "$taken" 0 - failed
		publish failed thaw_failed
		exit 1
	fi
	# The archive is only a backup once it read back whole.
	if [ "$tar_status" -ne 0 ] ||
		! /bin/busybox tar -tzf "$archive_temp" >/dev/null 2>&1
	then
		/bin/busybox rm -f -- "$archive_temp"
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		continue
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
		/bin/busybox rm -f -- "$archive_temp"
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		continue
	fi
	row "$app" "$taken" "$bytes" "$digest" ok
	# Retention: the newest $keep stay, the rest go with their sidecars.
	# Epochs are fixed-width for the next two centuries, so the reverse
	# lexical sort IS the numeric one.
	kept=0
	for candidate in $(/bin/busybox ls -1r "$dest_dir" 2>/dev/null); do
		case $candidate in
			"$app"-*.tar.gz) ;;
			*) continue ;;
		esac
		kept=$((kept + 1))
		[ "$kept" -le "$keep" ] && continue
		/bin/busybox rm -f -- "$dest_dir/$candidate" \
			"$dest_dir/$candidate.sha256"
	done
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
