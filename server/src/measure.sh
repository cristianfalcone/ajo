#!/bin/sh
set -eu
export LC_ALL=C

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

show_help() {
	printf '%s\n' \
		'[ajo] usage: ./src/measure.sh host' \
		'[ajo]        ./src/measure.sh --help'
}

usage_error() {
	error 'usage: ./src/measure.sh host'
	exit 2
}

is_uint() {
	case ${1:-} in
		''|*[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

# The first line of a file, which must not be empty.
read_line() {
	IFS= read -r line_value < "$1" 2>/dev/null && [ -n "$line_value" ] || return 1
	printf '%s\n' "$line_value"
}

# The value of a /proc `<key>: <n> kB` field, which must be an integer.
read_kib() {
	kib_value=$(awk -v key="$1" '$1 == key { print $2; exit }' "$2" 2>/dev/null) || return 1
	is_uint "$kib_value" || return 1
	printf '%s\n' "$kib_value"
}

count_openrc_links() {
	runlevels_root=$1
	[ -d "$runlevels_root" ] && [ -r "$runlevels_root" ] &&
		[ -x "$runlevels_root" ] || return 1

	openrc_runlevel_links=0
	for runlevel in \
		"$runlevels_root"/* \
		"$runlevels_root"/.[!.]* \
		"$runlevels_root"/..?*
	do
		[ -e "$runlevel" ] || [ -L "$runlevel" ] || continue
		[ -d "$runlevel" ] || continue
		[ -r "$runlevel" ] && [ -x "$runlevel" ] || return 1
		for entry in \
			"$runlevel"/* \
			"$runlevel"/.[!.]* \
			"$runlevel"/..?*
		do
			[ -e "$entry" ] || [ -L "$entry" ] || continue
			[ ! -L "$entry" ] ||
				openrc_runlevel_links=$((openrc_runlevel_links + 1))
		done
	done
}

collect_host() {
	proc_root=${AJO_METRICS_PROC_ROOT:-/proc}
	etc_root=${AJO_METRICS_ETC_ROOT:-/etc}
	root_path=${AJO_METRICS_ROOT:-/}

	for required_command in awk apk date df; do
		command -v "$required_command" >/dev/null 2>&1 || return 1
	done
	[ -d "$proc_root" ] && [ -d "$etc_root" ] && [ -d "$root_path" ] ||
		return 1

	captured_at_unix=$(date +%s 2>/dev/null) || return 1
	is_uint "$captured_at_unix" || return 1
	kernel_release=$(read_line "$proc_root/sys/kernel/osrelease") || return 1
	alpine_release_path=$etc_root/alpine-release
	if [ -e "$alpine_release_path" ] || [ -L "$alpine_release_path" ]; then
		alpine_release_file_status=present
		alpine_release=$(read_line "$alpine_release_path") || return 1
	else
		alpine_release_file_status=absent
		alpine_release=
	fi
	uptime_seconds=$(read_line "$proc_root/uptime") || return 1
	uptime_seconds=${uptime_seconds%%[!0-9]*}
	is_uint "$uptime_seconds" || return 1
	cpu_logical_count=$(awk '$1 ~ /^cpu[0-9]+$/ { count++ } END { print count + 0 }' \
		"$proc_root/stat" 2>/dev/null) || return 1
	[ "$cpu_logical_count" -gt 0 ] || return 1
	memory_total_kib=$(read_kib MemTotal: "$proc_root/meminfo") || return 1
	memory_available_kib=$(read_kib MemAvailable: "$proc_root/meminfo") || return 1

	processes_sampled=0
	processes_skipped=0
	process_rss_sum_kib=0
	for process_dir in "$proc_root"/[0-9]*; do
		[ -d "$process_dir" ] || continue
		process_name=${process_dir##*/}
		case $process_name in
			''|*[!0-9]*) continue ;;
		esac
		if process_rss=$(read_kib VmRSS: "$process_dir/status"); then
			processes_sampled=$((processes_sampled + 1))
			process_rss_sum_kib=$((process_rss_sum_kib + process_rss))
		else
			processes_skipped=$((processes_skipped + 1))
		fi
	done

	root_df=$(df -Pk "$root_path" 2>/dev/null) || return 1
	# The second line: filesystem, total, used and available KiB.
	root_line=$(printf '%s\n' "$root_df" | awk 'NR == 2') || return 1
	IFS=' ' read -r _ root_total_kib root_used_kib root_available_kib _ <<EOF
$root_line
EOF
	for root_value in "$root_total_kib" "$root_used_kib" "$root_available_kib"; do
		is_uint "$root_value" || return 1
	done

	apk_output=$(apk info 2>/dev/null) || return 1
	apk_installed_packages=$(printf '%s\n' "$apk_output" | awk 'NF { count++ } END { print count + 0 }') ||
		return 1
	count_openrc_links "$etc_root/runlevels" || return 1
}

emit_host() {
	printf '%s\n' \
		'schema=ajo.metrics.host.v2' \
		"captured_at_unix=$captured_at_unix" \
		"kernel_release=$kernel_release" \
		"alpine_release_file_status=$alpine_release_file_status" \
		"alpine_release=$alpine_release" \
		"uptime_seconds=$uptime_seconds" \
		"cpu_logical_count=$cpu_logical_count" \
		"memory_total_kib=$memory_total_kib" \
		"memory_available_kib=$memory_available_kib" \
		"processes_sampled=$processes_sampled" \
		"processes_skipped=$processes_skipped" \
		"process_rss_sum_kib=$process_rss_sum_kib" \
		"root_total_kib=$root_total_kib" \
		"root_used_kib=$root_used_kib" \
		"root_available_kib=$root_available_kib" \
		"apk_installed_packages=$apk_installed_packages" \
		"openrc_runlevel_links=$openrc_runlevel_links"
}

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
	show_help
	exit 0
fi
[ "$#" -eq 1 ] && [ "$1" = host ] || usage_error

if ! collect_host; then
	error 'cannot collect host metrics'
	exit 1
fi
emit_host
