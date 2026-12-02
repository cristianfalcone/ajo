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
# Embedded awk/ash bodies expand in their own processes; cleanup is trap-owned.
# shellcheck disable=SC2015,SC2016,SC2329
set -eu
LC_ALL=C
export LC_ALL
cd /

data_root=/var/lib/ajo-data
backup_root=/var/lib/ajo-backups
backup_state_dir=/var/lib/ajo-state/backup
boundary=/usr/local/libexec/ajo/app-boundary
deploy_lock=/var/lib/ajo-ops/deploy/lock
keep=2

# This refusal budget bounds backup measurement and duplication work; the App's
# inode quota bounds its entries. It does not claim to limit what a running
# tenant can write. Apparent bytes deliberately include sparse holes: the
# project quota counts allocated blocks, so a sparse terabyte fits it.
max_apparent_bytes=536870912

# Each worker runs for at most five minutes, inside app-boundary's backup leaf.
operation_timeout=300

rows_file=
apparent_file=
archive_temp=
frozen_app=
worker_live=

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

# Every run publishes its outcome; root writes it, the admin reads it through /ajo/state.
outcome() {
	outcome_rows=$(/bin/busybox cat "$rows_file") || return 1
	publish "$backup_state_dir/last.tsv" ajo.backup.state/v1 "$1" "$2" "$outcome_rows"
}

row() {
	printf 'backup\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" \
		>> "$rows_file"
}

# The freezer is judged by reading it back, both ways: a freeze that did
# not land would tar a live database, and a thaw that did not land is an
# outage wearing a success message.
freeze() {
	freeze_file=/sys/fs/cgroup$(cgroup_of "$1")/cgroup.freeze
	[ -f "$freeze_file" ] || return 1
	echo 1 > "$freeze_file" 2>/dev/null || return 1
	[ "$(/bin/busybox cat "$freeze_file" 2>/dev/null)" = 1 ]
}

thaw() {
	freeze_file=/sys/fs/cgroup$(cgroup_of "$1")/cgroup.freeze
	[ -f "$freeze_file" ] || return 0
	echo 0 > "$freeze_file" 2>/dev/null &&
		[ "$(/bin/busybox cat "$freeze_file" 2>/dev/null)" = 0 ]
}

# Every worker runs in app-boundary's backup leaf, under its memory, CPU and
# process ceilings. The wrapper joins the leaf before exec, so su,
# podman-unshare, tar and every descendant inherit it without a launch race.
# The leaf is drained right after, still under the deployment lock that
# serializes its use: a worker that may still run must never see its App thaw,
# so a drain that fails stops the sweep and leaves the App frozen.
run_bounded() {
	worker_live=yes
	if /bin/busybox timeout -k 5 "$operation_timeout" /bin/busybox ash -c \
		'"$0" backup "$$" || exit 125; exec "$@"' "$boundary" "$@" 9>&-
	then
		operation_status=0
	else
		operation_status=$?
	fi
	if ! drain; then
		printf '[ajo] [error] backup-apps: cannot stop the backup worker\n' >&2
		outcome failed worker_drain_failed
		exit 1
	fi
	return "$operation_status"
}

drain() {
	"$boundary" backup-finish "$$" 9>&- || return 1
	worker_live=
}

release_freeze() {
	[ -n "$frozen_app" ] || return 0
	thaw "$frozen_app" || return 1
	frozen_app=
}

# EXIT owns thaw. HUP/INT/TERM only choose the status and converge here. A
# timeout kills the child, while a signal can interrupt the sweep itself; both
# drain the backup worker before the freezer is released, and a drain that
# fails keeps the App frozen.
cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	if [ -n "$worker_live" ] && ! drain; then
		printf '[ajo] [error] backup-apps: cannot stop the backup worker\n' >&2
		cleanup_status=1
	elif ! release_freeze; then
		printf '[ajo] [error] backup-apps: %s did not thaw during cleanup\n' \
			"$frozen_app" >&2
		cleanup_status=1
	fi
	[ -z "$rows_file" ] || /bin/busybox rm -f -- "$rows_file"
	[ -z "$apparent_file" ] || /bin/busybox rm -f -- "$apparent_file"
	[ -z "$archive_temp" ] || /bin/busybox rm -f -- "$archive_temp"
	exit "$cleanup_status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

rows_file=$(/bin/busybox mktemp) || exit 1
apparent_file=$(/bin/busybox mktemp) || exit 1

# Every holder of the deployment lock (deploys, lifecycle verbs, preview
# retirement, an overlapping sweep) excludes the others. `command` keeps a
# failed open from exiting before the reason is published.
lock_deploy() {
	command exec 9> "$deploy_lock" && /bin/busybox flock 9 && return 0
	printf '[ajo] [error] backup-apps: cannot take the deployment lock\n' >&2
	outcome failed deploy_lock_failed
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
		outcome failed partial_cleanup_failed
		exit 1
	done
done
exec 9>&-

# apparent <path>: its apparent bytes, sparse holes included, from one du line.
# The worker runs in this shell, never a subshell: the leaf's drain names it.
apparent() {
	run_bounded /bin/busybox du -sxb "$1" > "$apparent_file" || return 1
	read -r apparent_value _ < "$apparent_file"
}

# The budget measures what the tar archives: the leaf without its spool.
measure_leaf() {
	apparent "$leaf" || return 1
	apparent_bytes=$apparent_value
	if [ -n "$spool" ]; then
		apparent "$spool" || return 1
		apparent_bytes=$((apparent_bytes - apparent_value))
	fi
}

[ -d "$data_root" ] || { outcome failed no_data_root; exit 1; }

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
	running=$(operator_containers 2>/dev/null) || {
		printf '[ajo] [error] backup-apps: cannot list containers through the operator\n' >&2
		outcome failed operator_listing_failed
		exit 1
	}
	if printf '%s\n' "$running" | /bin/busybox awk -v app="$app" '$2 == app { found = 1 } END { exit !found }'; then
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
	# A measure that is not a number fails this test too: over budget.
	if ! [ "$apparent_bytes" -le "$max_apparent_bytes" ] 2>/dev/null; then
		printf '[ajo] [error] backup-apps: %s exceeds its backup budget (apparent_bytes=%s/%s)\n' \
			"$app" "$apparent_bytes" "$max_apparent_bytes" >&2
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
	digest=$(/bin/busybox sha256sum "$archive_temp") || return 1
	digest=${digest%% *}
	bytes=$(/bin/busybox stat -c %s "$archive_temp") || return 1
	if ! /bin/busybox mv -f -- "$archive_temp" "$archive" ||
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
	release_freeze && return 0
	printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
	row "$app" "$taken" 0 - failed
	outcome failed thaw_failed
	exit 1
}

sweep_failed=
for leaf in "$data_root"/*; do
	[ -d "$leaf" ] || continue
	app=${leaf##*/}
	app_name "$app" || continue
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
if [ -n "$sweep_failed" ]; then
	outcome failed leaf_backup_failed
	exit 1
fi
outcome ok '' || exit 1
exit 0
