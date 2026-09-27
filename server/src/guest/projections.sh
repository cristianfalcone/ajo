#!/bin/sh
# projections apps|images|data...: publish the operator's rootless Podman
# inventory (apps, images) and bounded App-data usage (data) for read-only
# consumers. Runs as ajo-ops from its crontab: apps and images every minute in
# one run, data every five minutes. Each projection has one writer at a time;
# an overlapping run of it is skipped, never queued. A collection failure
# replaces stale ready data with a degraded projection.
set -eu
LC_ALL=C
export LC_ALL

state_root=/var/lib/ajo-state
data_root=/var/lib/ajo-data
entry_cap=64

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

append() {
	rows=${rows:+$rows
}$1
}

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

collect_apps() {
	apps=$(timeout 45 podman ps --all --sort names --no-trunc \
		--format '{{.Names}}	{{.Image}}	{{.State}}	{{.CreatedAt}}	{{.Status}}' \
		2>/dev/null) || { reason=podman_unavailable; return 1; }
	printf '%s\n' "$apps" | awk -F '\t' '
		NF == 0 { next }
		{
			if (NF != 5 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ ||
			    $2 == "" || $3 == "" || $4 == "" || $5 == "")
				exit 1
		}
	' >/dev/null || { reason=apps_format_invalid; return 1; }
	while IFS= read -r apps_line; do
		[ -n "$apps_line" ] || continue
		measure_app "${apps_line%%	*}"
		append "app	$apps_line	$measured_rss	$measured_ticks"
	done <<AJO_APPS_ROWS
$apps
AJO_APPS_ROWS
}

# Dangling images have no reliable App identity and therefore carry no name.
collect_images() {
	images=$(timeout 45 podman images --all --no-trunc \
		--format '{{.Repository}}	{{.Tag}}	{{.ID}}	{{.CreatedAt}}	{{.Size}}' \
		2>/dev/null) || { reason=podman_unavailable; return 1; }
	rows=$(printf '%s\n' "$images" | awk -F '\t' '
		NF == 0 { next }
		{
			if (NF != 5 || $3 == "" || $4 == "" || $5 == "")
				exit 1
			if ($1 == "<none>") {
				print "dangling\t" $3 "\t" $4 "\t" $5
				next
			}
			if ($1 !~ /^[A-Za-z0-9][A-Za-z0-9\/_.-]*$/ || $2 == "")
				exit 1
			print "image\t" $0
		}
	') || { reason=images_format_invalid; return 1; }
}

# du prints what it could total even when a subtree refused it; the nonzero
# exit is what downgrades coverage, so each producer's own status is kept
# apart from its parsing. A du that printed nothing measurable is absence,
# spelled `-`, never 0.
measure_data() {
	measured_coverage=complete
	measured_kib=$(du -sk -- "$1" 2>/dev/null) || measured_coverage=partial
	measured_kib=${measured_kib%%[!0-9]*}
	case $measured_kib in
		'') measured_kib=- ; measured_coverage=partial ;;
	esac
	# Counted as it streams, never held: find's status rides a last line.
	measured_items=$({
		find "$1" -mindepth 1 2>/dev/null
		printf '%s\n' "$?"
	} | awk '{ n++; s = $0 } END { print n - 1, s }')
	[ "${measured_items#* }" = 0 ] || measured_coverage=partial
	measured_items=${measured_items% *}
	# The App owns its leaf and can date an entry to 0 or before 1970; the
	# consumer admits only a positive time, so anything else is absence.
	measured_modified=$(stat -c %Y -- "$1" 2>/dev/null) || measured_modified=-
	case $measured_modified in
		[1-9][0-9]*) ;;
		*) measured_modified=- ;;
	esac
	if [ "$measured_kib" = - ]; then
		measured_bytes=-
	else
		measured_bytes=$((measured_kib * 1024))
	fi
}

# Rows contain app, path, bytes, items, modified and coverage; path . is the
# whole leaf. Partial coverage means some entries could not be represented.
collect_data() {
	[ -d "$data_root" ] || { reason=data_root_missing; return 1; }
	for app_dir in "$data_root"/*/; do
		[ -d "$app_dir" ] || continue
		app=${app_dir%/}
		app=${app##*/}
		# A leaf that matches nothing a deploy could have created is not an
		# App and gets no row.
		app_name "$app" || continue

		measure_data "$app_dir"
		app_row="$app	.	$measured_bytes	$measured_items	$measured_modified"
		app_coverage=$measured_coverage

		entry_rows=''
		entry_count=0
		# find, not a glob: dotfiles included, and a name with a newline shows
		# up as garbage paths that fail their own stat instead of hiding.
		entries=$(find "$app_dir" -mindepth 1 -maxdepth 1 2>/dev/null) ||
			app_coverage=partial
		old_ifs=$IFS
		IFS='
'
		for entry in $entries; do
			name=${entry##*/}
			case $name in
				'' | *[!A-Za-z0-9._-]*)
					# TSV cannot carry this name. The totals above already
					# counted it; only the breakdown is short.
					app_coverage=partial
					continue
					;;
			esac
			if [ "$entry_count" -ge "$entry_cap" ]; then
				app_coverage=partial
				continue
			fi
			entry_count=$((entry_count + 1))
			IFS=$old_ifs
			measure_data "$entry"
			IFS='
'
			entry_rows=${entry_rows:+$entry_rows
}"data	$app	$name	$measured_bytes	$measured_items	$measured_modified	$measured_coverage"
		done
		IFS=$old_ifs

		append "data	$app_row	$app_coverage"
		[ -z "$entry_rows" ] || append "$entry_rows"
	done
}

usage() {
	printf '[ajo] [error] projections: usage: projections apps|images|data...\n' >&2
	exit 2
}

[ "$#" -gt 0 ] || usage
for kind do
	case $kind in
		apps) schema=ajo.apps.state/v2 ;;
		images) schema=ajo.images.state/v1 ;;
		data) schema=ajo.data.state/v1 ;;
		*) usage ;;
	esac
	state_dir=$state_root/$kind
	[ -d "$state_dir" ] || exit 1
	exec 9> "$state_dir/.lock"
	if flock -n 9; then
		rows=
		reason=
		if "collect_$kind"; then
			publish "$state_dir/$kind.tsv" "$schema" ready '' "$rows"
		else
			publish "$state_dir/$kind.tsv" "$schema" degraded "$reason"
		fi
	fi
	exec 9>&-
done
