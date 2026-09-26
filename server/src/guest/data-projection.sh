#!/bin/sh
# Publish bounded App-data usage every five minutes.
# Rows contain app, path, bytes, items, modified and coverage; path . is the
# whole leaf. Partial coverage means some entries could not be represented.
set -eu
LC_ALL=C
export LC_ALL

data_root=/var/lib/ajo-data
state_dir=/var/lib/ajo-state/data
state_path=$state_dir/data.tsv
lock_path=$state_dir/.lock
entry_cap=64

[ -d "$state_dir" ] || exit 1

# One writer at a time; an overlapping run is skipped, never queued.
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
	publish "$state_path" "schema	ajo.data.state/v1
generated	$generated
result	degraded
reason	$1"
	exit 0
}

[ -d "$data_root" ] || degrade data_root_missing

# du prints what it could total even when a subtree refused it; the nonzero
# exit is what downgrades coverage, so each producer's own status is kept
# apart from its parsing. A du that printed nothing measurable is absence,
# spelled `-`, never 0.
measure() {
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
	case $measured_items in
		'' | *[!0-9]*) measured_items=- ; measured_coverage=partial ;;
	esac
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

rows=''
append() {
	if [ -n "$rows" ]; then
		rows="$rows
$1"
	else
		rows=$1
	fi
}

for app_dir in "$data_root"/*/; do
	[ -d "$app_dir" ] || continue
	app=${app_dir%/}
	app=${app##*/}
	# The deploy name pattern. A leaf that matches nothing a deploy could
	# have created is not an App and gets no row.
	case $app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) continue ;;
	esac

	measure "$app_dir"
	app_bytes=$measured_bytes
	app_items=$measured_items
	app_modified=$measured_modified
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
		IFS=$old_ifs
		name=${entry##*/}
		case $name in
			'' | *[!A-Za-z0-9._-]*)
				# TSV cannot carry this name. The totals above already
				# counted it; only the breakdown is short.
				app_coverage=partial
				IFS='
'
				continue
				;;
		esac
		if [ "$entry_count" -ge "$entry_cap" ]; then
			app_coverage=partial
			IFS='
'
			continue
		fi
		entry_count=$((entry_count + 1))
		measure "$entry"
		append_row="data	$app	$name	$measured_bytes	$measured_items	$measured_modified	$measured_coverage"
		if [ -n "$entry_rows" ]; then
			entry_rows="$entry_rows
$append_row"
		else
			entry_rows=$append_row
		fi
		IFS='
'
	done
	IFS=$old_ifs

	append "data	$app	.	$app_bytes	$app_items	$app_modified	$app_coverage"
	[ -z "$entry_rows" ] || append "$entry_rows"
done

header="schema	ajo.data.state/v1
generated	$generated
result	ready
reason	"
if [ -n "$rows" ]; then
	publish "$state_path" "$header
$rows"
else
	publish "$state_path" "$header"
fi
