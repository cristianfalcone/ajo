#!/bin/sh
set -u

export LC_ALL=C

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

collection_error() {
	error "cannot collect guest $1 metrics"
	exit 1
}

usage() {
	error 'usage: guest-metrics.sh snapshot'
	exit "${1:-2}"
}

is_absolute_path() {
	case $1 in
		/*) return 0 ;;
		*) return 1 ;;
	esac
}

collect_memory_total() {
	awk '
		$1 == "MemTotal:" {
			count++
			if (NF == 3 && $2 ~ /^[0-9]+$/ && $2 > 0 && $3 == "kB")
				value = $2
			else
				invalid = 1
		}
		END {
			if (count == 1 && !invalid) print value
			else exit 1
		}
	' "$proc_root/meminfo" 2>/dev/null
}

collect_filesystem() {
	filesystem_report=$(df -Pk "$filesystem_root" 2>/dev/null) || return 1
	printf '%s\n' "$filesystem_report" | awk '
		NR == 1 { next }
		NR == 2 && NF >= 6 && $2 ~ /^[0-9]+$/ &&
			$3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ &&
			$2 > 0 && $2 >= $3 + $4 {
			printf "%s\t%s\t%s\t%s\n",
				$2, $3, $4, $2 - $3 - $4
			valid = 1
			next
		}
		{ invalid = 1 }
		END {
			if (!valid || invalid || NR != 2) exit 1
		}
	'
}

# The disk an App costs, separated from everything else. Two receipts owed this:
# a running host went from 161 MiB to ~335 MiB and no budget could see it,
# because rootfs_used_kib swallows the container store whole. The store is the
# operator's, not root's -- rootless Podman keeps it under the operator home, so
# /var/lib/containers is empty and reading it reports 8 kB of nothing.
collect_container_store() {
	if [ ! -d "$container_store" ]; then
		printf '0\n'
		return 0
	fi
	container_store_report=$(du -sk "$container_store" 2>/dev/null) || return 1
	printf '%s\n' "$container_store_report" | awk '
		NR == 1 && NF >= 1 && $1 ~ /^[0-9]+$/ { print $1; valid = 1; next }
		{ invalid = 1 }
		END { if (!valid || invalid) exit 1 }
	'
}

collect_packages() {
	awk '
		function reset_record() {
			package = version = installed = ""
			package_seen = version_seen = installed_seen = record_seen = 0
		}
		function finish_record() {
			if (!record_seen) return
			if (package_seen != 1 || version_seen != 1 ||
				installed_seen != 1 ||
				package !~ /^[^[:space:]]+$/ ||
				version !~ /^[^[:space:]]+$/ ||
				installed !~ /^[0-9]+$/ ||
				(package in names)) {
				invalid = 1
			} else {
				names[package] = 1
				count++
				total += installed
			}
			reset_record()
		}
		BEGIN { reset_record() }
		$0 == "" {
			finish_record()
			next
		}
		{
			record_seen = 1
			if (index($0, "P:") == 1) {
				package_seen++
				package = substr($0, 3)
			} else if (index($0, "V:") == 1) {
				version_seen++
				version = substr($0, 3)
			} else if (index($0, "I:") == 1) {
				installed_seen++
				installed = substr($0, 3)
			}
		}
		END {
			finish_record()
			if (invalid || count == 0) exit 1
			printf "%d\t%.0f\n", count, total
		}
	' "$apk_db" 2>/dev/null
}

read_process_parent() {
	awk '
		$1 == "PPid:" {
			count++
			if (NF == 2 && $2 ~ /^[0-9]+$/) value = $2
			else invalid = 1
		}
		END {
			if (count == 1 && !invalid) print value
			else exit 1
		}
	' "$1" 2>/dev/null
}

read_process_sample() {
	awk '
		$1 == "PPid:" {
			parent_count++
			if (NF == 2 && $2 ~ /^[0-9]+$/) parent = $2
			else parent_invalid = 1
		}
		$1 == "VmRSS:" {
			rss_count++
			if (NF == 3 && $2 ~ /^[0-9]+$/ && $3 == "kB") rss = $2
			else rss_invalid = 1
		}
		$1 == "Kthread:" {
			kthread_count++
			if (NF == 2 && $2 ~ /^[01]$/) kthread = $2
			else kthread_invalid = 1
		}
		END {
			parent_valid = parent_count == 1 && !parent_invalid
			rss_valid = rss_count == 1 && !rss_invalid
			if (!rss_count && kthread_count == 1 &&
				!kthread_invalid && kthread == 1) {
				rss = 0
				rss_valid = 1
			}
			if (parent_valid && rss_valid)
				printf "%s\t%s\t1\n", parent, rss
			else
				print "unavailable\tunavailable\t0"
		}
	' "$1" 2>/dev/null
}

build_process_exclusions() {
	process_self=$$
	if [ "${AJO_GUEST_METRICS_SELF_PID+x}" = x ]; then
		[ "$proc_root" != /proc ] || return 1
		process_self=$AJO_GUEST_METRICS_SELF_PID
	fi
	case $process_self in
		''|*[!0-9]*) return 1 ;;
	esac
	[ "$process_self" -gt 1 ] &&
		[ -d "$proc_root/$process_self" ] || return 1

	process_exclusions='|'
	process_expected_excluded=0
	process_ancestry_seen='|'
	process_current=$process_self
	while true; do
		case $process_ancestry_seen in
			*"|$process_current|"*) return 1 ;;
		esac
		process_ancestry_seen=$process_ancestry_seen$process_current'|'
		process_parent=$(read_process_parent \
			"$proc_root/$process_current/status") || return 1
		case $process_parent in
			''|*[!0-9]*) return 1 ;;
		esac
		process_exclusions=$process_exclusions$process_current:$process_parent'|'
		process_expected_excluded=$((process_expected_excluded + 1))
		[ "$process_parent" -gt 1 ] || break
		[ -d "$proc_root/$process_parent" ] || return 1
		process_grandparent=$(read_process_parent \
			"$proc_root/$process_parent/status") || return 1
		case $process_grandparent in
			''|*[!0-9]*) return 1 ;;
		esac
		[ "$process_grandparent" -gt 1 ] || break
		process_current=$process_parent
	done
}

collect_processes() {
	build_process_exclusions || return 1

	process_sampled=0
	process_skipped=0
	process_rss_sum=0
	process_excluded=0
	for process_dir in "$proc_root"/[0-9]*; do
		process_pid=${process_dir##*/}
		case $process_pid in
			''|*[!0-9]*) continue ;;
		esac
		if process_sample=$(read_process_sample "$process_dir/status"); then
			IFS=$tab read -r process_parent process_rss process_valid <<EOF
$process_sample
EOF
		else
			process_parent=unavailable
			process_rss=unavailable
			process_valid=0
		fi

		case $process_exclusions in
			*"|$process_pid:"*)
				case $process_exclusions:$process_parent:$process_rss:$process_valid in
					*"|$process_pid:$process_parent|"*:[0-9]*:[0-9]*:1) ;;
					*) return 1 ;;
				esac
				process_excluded=$((process_excluded + 1))
				;;
			*)
				if [ "$process_valid" -eq 1 ]; then
					process_sampled=$((process_sampled + 1))
					process_rss_sum=$((process_rss_sum + process_rss))
				else
					process_skipped=$((process_skipped + 1))
				fi
				;;
		esac
	done
	[ "$process_excluded" -eq "$process_expected_excluded" ] || return 1

}

service_name_is_valid() {
	case $1 in
		''|[!A-Za-z0-9]*|*[!A-Za-z0-9_.:-]*) return 1 ;;
		*) return 0 ;;
	esac
}

collect_openrc() {
	service_links=$(find "$etc_root/runlevels" -type l -print 2>/dev/null) ||
		return 1
	service_link_count=0
	service_enabled_count=0
	service_started_count=0
	service_seen='|'

	while IFS= read -r service_link || [ -n "$service_link" ]; do
		[ -n "$service_link" ] || continue
		case $service_link in
			"$etc_root/runlevels/"*)
				service_relative=${service_link#"$etc_root/runlevels/"}
				;;
			*) return 1 ;;
		esac
		service_runlevel=${service_relative%%/*}
		service_name=${service_relative#*/}
		[ "$service_name" != "$service_relative" ] &&
			service_name_is_valid "$service_runlevel" &&
			service_name_is_valid "$service_name" || return 1
		case $service_name in
			*/*) return 1 ;;
		esac
		service_link_count=$((service_link_count + 1))
		[ -e "$service_link" ] || continue
		case $service_seen in
			*"|$service_name|"*) continue ;;
		esac
		service_seen=$service_seen$service_name'|'
		service_enabled_count=$((service_enabled_count + 1))
		if rc-service "$service_name" status >/dev/null 2>&1; then
			service_started_count=$((service_started_count + 1))
		else
			service_status=$?
			[ "$service_status" -eq 3 ] || return 1
		fi
	done <<EOF
$service_links
EOF

	printf '%s\t%s\t%s\n' \
		"$service_link_count" "$service_enabled_count" "$service_started_count"
}

[ "$#" -eq 1 ] || usage 2
[ "$1" = snapshot ] || usage 2

command -v awk >/dev/null 2>&1 || collection_error memory
command -v df >/dev/null 2>&1 || collection_error filesystem
command -v find >/dev/null 2>&1 || collection_error OpenRC
command -v rc-service >/dev/null 2>&1 || collection_error OpenRC

proc_root=${AJO_GUEST_METRICS_PROC_ROOT:-/proc}
filesystem_root=${AJO_GUEST_METRICS_FILESYSTEM_ROOT:-/}
apk_db=${AJO_GUEST_METRICS_APK_DB:-/lib/apk/db/installed}
etc_root=${AJO_GUEST_METRICS_ETC_ROOT:-/etc}
container_store=${AJO_GUEST_METRICS_CONTAINER_STORE:-/home/ajo-ops/.local/share/containers/storage}

is_absolute_path "$proc_root" && [ -d "$proc_root" ] ||
	collection_error memory
is_absolute_path "$filesystem_root" && [ -d "$filesystem_root" ] ||
	collection_error filesystem
is_absolute_path "$apk_db" && [ -f "$apk_db" ] && [ ! -L "$apk_db" ] ||
	collection_error package
is_absolute_path "$etc_root" && [ -d "$etc_root/runlevels" ] ||
	collection_error OpenRC
is_absolute_path "$container_store" ||
	collection_error container-store

tab=$(printf '\tX')
tab=${tab%X}

memory_total_kib=$(collect_memory_total) ||
	collection_error memory
filesystem_metrics=$(collect_filesystem) ||
	collection_error filesystem
package_metrics=$(collect_packages) ||
	collection_error package
container_store_kib=$(collect_container_store) ||
	collection_error container-store
collect_processes ||
	collection_error process
openrc_metrics=$(collect_openrc) ||
	collection_error OpenRC

IFS=$tab read -r filesystem_total_kib filesystem_used_kib \
	filesystem_available_kib filesystem_reserved_kib <<EOF
$filesystem_metrics
EOF
IFS=$tab read -r package_count package_installed_bytes <<EOF
$package_metrics
EOF
process_sampled_count=$process_sampled
process_skipped_count=$process_skipped
process_rss_sum_kib=$process_rss_sum
process_excluded_count=$process_excluded
IFS=$tab read -r openrc_runlevel_link_count openrc_enabled_service_count \
	openrc_started_service_count <<EOF
$openrc_metrics
EOF

printf '%s\n' \
	"schema${tab}ajo.metrics.guest.v1" \
	"memory_total_kib${tab}$memory_total_kib" \
	"filesystem_total_kib${tab}$filesystem_total_kib" \
	"filesystem_used_kib${tab}$filesystem_used_kib" \
	"filesystem_available_kib${tab}$filesystem_available_kib" \
	"filesystem_reserved_kib${tab}$filesystem_reserved_kib" \
	"container_store_kib${tab}$container_store_kib" \
	"package_count${tab}$package_count" \
	"package_installed_bytes${tab}$package_installed_bytes" \
	"process_sampled_count${tab}$process_sampled_count" \
	"process_skipped_count${tab}$process_skipped_count" \
	"process_rss_sum_kib${tab}$process_rss_sum_kib" \
	"process_excluded_count${tab}$process_excluded_count" \
	"openrc_runlevel_link_count${tab}$openrc_runlevel_link_count" \
	"openrc_enabled_service_count${tab}$openrc_enabled_service_count" \
	"openrc_started_service_count${tab}$openrc_started_service_count"
