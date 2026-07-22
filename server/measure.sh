#!/bin/sh
set -eu

export LC_ALL=C

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

help() {
	printf '%s\n' \
		'[ajo] usage: ./measure.sh host [--format text|json]' \
		'[ajo]        ./measure.sh --help'
}

usage_error() {
	error 'usage: ./measure.sh host [--format text|json]'
	exit 2
}

is_uint() {
	case $1 in
		''|*[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

read_release() {
	awk '
		NR == 1 { value = $0 }
		END {
			if (NR != 1 || length(value) > 128 ||
			    value !~ /^[A-Za-z0-9][A-Za-z0-9._+-]*$/) {
				exit 1
			}
			print value
		}
	' "$1" 2>/dev/null
}

read_uptime() {
	awk '
		NR == 1 {
			if (NF != 2 || $1 !~ /^[0-9]+([.][0-9]+)?$/ ||
			    $2 !~ /^[0-9]+([.][0-9]+)?$/) {
				bad = 1
				next
			}
			split($1, parts, ".")
			value = parts[1]
		}
		END {
			if (NR != 1 || bad || value == "") exit 1
			print value
		}
	' "$1" 2>/dev/null
}

read_cpu_count() {
	awk '
		$1 ~ /^cpu[0-9]+$/ {
			if (NF < 2) bad = 1
			count++
		}
		END {
			if (bad || count < 1) exit 1
			print count
		}
	' "$1" 2>/dev/null
}

read_memory() {
	awk '
		$1 == "MemTotal:" {
			total_count++
			if (NF != 3 || $2 !~ /^[0-9]+$/ || $3 != "kB") bad = 1
			total = $2
		}
		$1 == "MemAvailable:" {
			available_count++
			if (NF != 3 || $2 !~ /^[0-9]+$/ || $3 != "kB") bad = 1
			available = $2
		}
		END {
			if (bad || total_count != 1 || available_count != 1 ||
			    total < 1 || available > total) {
				exit 1
			}
			printf "%s %s\n", total, available
		}
	' "$1" 2>/dev/null
}

read_process_rss() {
	awk '
		$1 == "VmRSS:" {
			count++
			if (NF != 3 || $2 !~ /^[0-9]+$/ || $3 != "kB") bad = 1
			value = $2
		}
		END {
			if (bad || count != 1) exit 1
			print value
		}
	' "$1" 2>/dev/null
}

read_root_filesystem() {
	awk '
		NR == 1 {
			if (NF < 6 || $1 != "Filesystem" || $2 != "1024-blocks" ||
			    $3 != "Used" || $4 != "Available") bad = 1
			next
		}
		NR == 2 {
			if (NF != 6 || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ ||
			    $4 !~ /^[0-9]+$/ || $2 < 1 || $3 > $2 || $4 > $2 ||
			    $3 + $4 > $2) {
				bad = 1
			}
			total = $2
			used = $3
			available = $4
			next
		}
		NR > 2 { bad = 1 }
		END {
			if (bad || NR != 2) exit 1
			printf "%s %s %s\n", total, used, available
		}
	' 2>/dev/null
}

count_apk_packages() {
	awk 'NF { count++ } END { print count + 0 }' 2>/dev/null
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
			if [ -L "$entry" ]; then
				openrc_runlevel_links=$((openrc_runlevel_links + 1))
			fi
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
	kernel_release=$(read_release "$proc_root/sys/kernel/osrelease") || return 1
	alpine_release_path=$etc_root/alpine-release
	if [ -e "$alpine_release_path" ] || [ -L "$alpine_release_path" ]; then
		alpine_release_file_status=present
		alpine_release=$(read_release "$alpine_release_path") || return 1
	else
		alpine_release_file_status=absent
		alpine_release=
	fi
	uptime_seconds=$(read_uptime "$proc_root/uptime") || return 1
	cpu_logical_count=$(read_cpu_count "$proc_root/stat") || return 1
	memory_values=$(read_memory "$proc_root/meminfo") || return 1
	IFS=' ' read -r memory_total_kib memory_available_kib <<EOF
$memory_values
EOF

	processes_sampled=0
	processes_skipped=0
	process_rss_sum_kib=0
	for process_dir in "$proc_root"/[0-9]*; do
		[ -d "$process_dir" ] || continue
		process_name=${process_dir##*/}
		case $process_name in
			''|*[!0-9]*) continue ;;
		esac

		if process_rss=$(read_process_rss "$process_dir/status") &&
			[ "$process_rss" -le "$memory_total_kib" ] 2>/dev/null
		then
			processes_sampled=$((processes_sampled + 1))
			process_rss_sum_kib=$((process_rss_sum_kib + process_rss))
		else
			processes_skipped=$((processes_skipped + 1))
		fi
	done

	root_df=$(df -Pk "$root_path" 2>/dev/null) || return 1
	root_values=$(read_root_filesystem <<EOF
$root_df
EOF
	) || return 1
	IFS=' ' read -r root_total_kib root_used_kib root_available_kib <<EOF
$root_values
EOF

	apk_output=$(apk info 2>/dev/null) || return 1
	apk_installed_packages=$(count_apk_packages <<EOF
$apk_output
EOF
	) || return 1
	is_uint "$apk_installed_packages" || return 1

	count_openrc_links "$etc_root/runlevels" || return 1
}

emit_text() {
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

emit_json() {
	case $alpine_release_file_status in
		present) alpine_release_json="\"$alpine_release\"" ;;
		absent) alpine_release_json=null ;;
	esac
	printf '%s\n' \
		'{' \
		'  "schema": "ajo.metrics.host.v2",' \
		"  \"captured_at_unix\": $captured_at_unix," \
		"  \"kernel_release\": \"$kernel_release\"," \
		"  \"alpine_release_file_status\": \"$alpine_release_file_status\"," \
		"  \"alpine_release\": $alpine_release_json," \
		"  \"uptime_seconds\": $uptime_seconds," \
		"  \"cpu_logical_count\": $cpu_logical_count," \
		"  \"memory_total_kib\": $memory_total_kib," \
		"  \"memory_available_kib\": $memory_available_kib," \
		"  \"processes_sampled\": $processes_sampled," \
		"  \"processes_skipped\": $processes_skipped," \
		"  \"process_rss_sum_kib\": $process_rss_sum_kib," \
		"  \"root_total_kib\": $root_total_kib," \
		"  \"root_used_kib\": $root_used_kib," \
		"  \"root_available_kib\": $root_available_kib," \
		"  \"apk_installed_packages\": $apk_installed_packages," \
		"  \"openrc_runlevel_links\": $openrc_runlevel_links" \
		'}'
}

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
	help
	exit 0
fi

[ "$#" -eq 1 ] || [ "$#" -eq 3 ] || usage_error
[ "$1" = host ] || usage_error

format=text
if [ "$#" -eq 3 ]; then
	[ "$2" = --format ] || usage_error
	case $3 in
		text|json) format=$3 ;;
		*) usage_error ;;
	esac
fi

if ! collect_host; then
	error 'cannot collect host metrics'
	exit 1
fi

case $format in
	text) emit_text ;;
	json) emit_json ;;
esac
