#!/bin/sh
# Publish rootless Podman inventory for read-only consumers.
# A collection failure replaces stale ready data with a degraded projection.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/apps
state_path=$state_dir/apps.tsv
lock_path=$state_dir/.lock

[ -d "$state_dir" ] || exit 1

# One writer at a time; an overlapping minute is skipped, never queued.
exec 9> "$lock_path"
flock -n 9 || exit 0

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

# shellcheck source=projection.sh
. /usr/local/libexec/ajo/projection.sh

degrade() {
	publish "$state_path" "schema	ajo.apps.state/v2
generated	$generated
result	degraded
reason	$1"
	exit 0
}

apps=$(timeout 45 podman ps --all --sort names --no-trunc \
	--format '{{.Names}}	{{.Image}}	{{.State}}	{{.CreatedAt}}	{{.Status}}' \
	2>/dev/null) || degrade podman_unavailable
apps=$(printf '%s\n' "$apps" | awk -F '\t' '
	{
		marker = index($1, ".ajo-legacy-")
		id = marker ? substr($1, marker + 12) : ""
		if (marker > 1 && length(id) == 32 && id !~ /[^0-9a-f]/) next
		print
	}
') || degrade apps_filter_failed

printf '%s\n' "$apps" | awk -F '\t' '
	NF == 0 { next }
	{
		if (NF != 5 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ ||
		    $2 == "" || $3 == "" || $4 == "" || $5 == "")
			exit 1
	}
' >/dev/null || degrade apps_format_invalid

# Sum RSS and cumulative CPU ticks over the container init's process subtree.
# Stopped or disappearing processes are unavailable (-), not zero.
measure_app() {
	measured_rss=-
	measured_ticks=-
	app_pid=$(timeout 10 podman inspect --format '{{.State.Pid}}' "$1" 2>/dev/null) ||
		return 0
	case $app_pid in
		'' | 0 | *[!0-9]*) return 0 ;;
	esac
	rss_total=0
	ticks_total=0
	measured_any=
	queue=$app_pid
	while [ -n "$queue" ]; do
		queue_next=''
		for walk_pid in $queue; do
			case $walk_pid in
				'' | *[!0-9]*) continue ;;
			esac
			[ -d "/proc/$walk_pid" ] || continue
			walk_rss=$(awk '/^VmRSS:/ { print $2 }' "/proc/$walk_pid/status" 2>/dev/null) ||
				walk_rss=
			case $walk_rss in
				[0-9]*) rss_total=$((rss_total + walk_rss)); measured_any=yes ;;
			esac
			walk_ticks=$(awk '{ print $14 + $15 }' "/proc/$walk_pid/stat" 2>/dev/null) ||
				walk_ticks=
			case $walk_ticks in
				[0-9]*) ticks_total=$((ticks_total + walk_ticks)) ;;
			esac
			walk_children=$(cat "/proc/$walk_pid/task/"*/children 2>/dev/null) ||
				walk_children=
			queue_next="$queue_next $walk_children"
		done
		queue=$queue_next
	done
	[ -n "$measured_any" ] || return 0
	measured_rss=$rss_total
	measured_ticks=$ticks_total
}

rows=''
while IFS= read -r apps_line; do
	[ -n "$apps_line" ] || continue
	measure_app "${apps_line%%	*}"
	if [ -n "$rows" ]; then
		rows="$rows
app	$apps_line	$measured_rss	$measured_ticks"
	else
		rows="app	$apps_line	$measured_rss	$measured_ticks"
	fi
done <<AJO_APPS_ROWS
$apps
AJO_APPS_ROWS

header="schema	ajo.apps.state/v2
generated	$generated
result	ready
reason	"
if [ -n "$rows" ]; then
	publish "$state_path" "$header
$rows"
else
	publish "$state_path" "$header"
fi
