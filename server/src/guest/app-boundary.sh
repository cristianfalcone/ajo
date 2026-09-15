#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# app-boundary initialize
# app-boundary floor deploy|backup|import
# app-boundary prepare <app> <launcher-pid>
# app-boundary verify <app>
# app-boundary import <worker-pid>
# app-boundary import-finish <supervisor-pid>
#
# Root assigns the App's durable project quota, prepares a bounded delegated
# parent and places only the synchronous one-shot operator launcher inside it.
# crun then creates the tenant leaf before exec. This helper also publishes a
# mounted-filesystem free-block and free-inode admission check before deploy
# and backup writes. Every quota and cgroup value written is read back before
# success.
# shellcheck disable=SC1091
set -eu
LC_ALL=C
export LC_ALL
cd /

config=/etc/ajo-resource-limits.conf
storage_state_dir=/var/lib/ajo-state/storage
cgroup_base=/sys/fs/cgroup/ajo
port_state=/var/lib/ajo-state/ports/ports.tsv
data_root=/var/lib/ajo-data
backup_root=/var/lib/ajo-backups
import_root=/var/lib/ajo-deploy
import_cgroup=/sys/fs/cgroup/ajo-import
import_lock=/run/ajo-import.lock

[ "$(/bin/busybox id -u)" = 0 ] || {
	printf '[ajo] [error] app-boundary: root is required\n' >&2
	exit 1
}
[ -f "$config" ] && [ ! -L "$config" ] &&
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$config")" = '0:0:644' ] || {
	printf '[ajo] [error] app-boundary: resource limit configuration is unsafe\n' >&2
	exit 1
}
# shellcheck source=/etc/ajo-resource-limits.conf
. "$config"

for unsigned_value in \
	"$AJO_APP_MEMORY_MAX" \
	"$AJO_APP_PIDS_MAX" \
	"$AJO_APP_PROJECT_ID_BASE" \
	"$AJO_APP_QUOTA_KIB" \
	"$AJO_APP_QUOTA_INODES" \
	"$AJO_BACKUP_PROJECT_ID" \
	"$AJO_BACKUP_QUOTA_KIB" \
	"$AJO_BACKUP_QUOTA_INODES" \
	"$AJO_IMPORT_PROJECT_ID" \
	"$AJO_IMPORT_QUOTA_KIB" \
	"$AJO_IMPORT_QUOTA_INODES" \
	"$AJO_IMPORT_MEMORY_MAX" \
	"$AJO_IMPORT_PIDS_MAX" \
	"$AJO_HOST_FREE_KIB_FLOOR" \
	"$AJO_HOST_FREE_INODE_FLOOR" \
	"$AJO_DEPLOY_WRITE_KIB_HEADROOM" \
	"$AJO_DEPLOY_WRITE_INODE_HEADROOM" \
	"$AJO_BACKUP_WRITE_KIB_HEADROOM" \
	"$AJO_BACKUP_WRITE_INODE_HEADROOM"
do
	case $unsigned_value in
		'' | *[!0-9]* | 0)
			printf '[ajo] [error] app-boundary: invalid resource limit configuration\n' >&2
			exit 1
			;;
	esac
done
for cpu_value in "$AJO_APP_CPU_MAX" "$AJO_IMPORT_CPU_MAX"; do
	printf '%s\n' "$cpu_value" | /bin/busybox awk '
		NF == 2 && $1 ~ /^[1-9][0-9]*$/ && $2 ~ /^[1-9][0-9]*$/ { valid = 1 }
		END { exit valid ? 0 : 1 }
	' || {
		printf '[ajo] [error] app-boundary: invalid CPU limit configuration\n' >&2
		exit 1
	}
done
[ "$AJO_IMPORT_PROJECT_ID" -ne "$AJO_BACKUP_PROJECT_ID" ] || exit 1
[ "$AJO_IMPORT_PROJECT_ID" -lt "$((AJO_APP_PROJECT_ID_BASE + 8080))" ] ||
	[ "$AJO_IMPORT_PROJECT_ID" -gt "$((AJO_APP_PROJECT_ID_BASE + 8099))" ] ||
	exit 1

valid_app() {
	case $1 in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) return 1 ;;
	esac
	case ${1#*.} in *.*) return 1 ;; esac
}

read_claimed_port() {
	claimed_app=$1
	valid_app "$claimed_app" || return 1
	[ -f "$port_state" ] && [ ! -L "$port_state" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$port_state")" = '1000:1000:644' ] ||
		return 1
	/bin/busybox awk -F '\t' -v expected="$claimed_app" '
		function valid_name(name, rest) {
			if (name == "" || name ~ /[^a-z0-9.-]/ ||
			    name ~ /^[-.]/ || name ~ /[-.]$/ || name ~ /\.\./ ||
			    name ~ /\.-/ || name ~ /-\./)
				return 0
			rest = name
			sub(/^[^.]*\./, "", rest)
			return rest !~ /\./
		}
		NR == 1 {
			if (NF != 2 || $1 != "schema" || $2 != "ajo.ports.state/v1")
				exit 1
			next
		}
		NR == 2 {
			if (NF != 2 || $1 != "generated" || $2 !~ /^[1-9][0-9]*$/)
				exit 1
			next
		}
		NR == 3 {
			if (NF != 2 || $1 != "result" || $2 != "ready")
				exit 1
			next
		}
		NR == 4 {
			if (NF != 2 || $1 != "reason" || $2 != "")
				exit 1
			next
		}
		{
			if (NF != 3 || $1 != "port" || !valid_name($2) ||
			    $3 !~ /^80(8[0-9]|9[0-9])$/ || seen_name[$2]++ || seen_port[$3]++)
				exit 1
			if ($2 == expected) {
				claimed = $3
				matches++
			}
		}
		END {
			if (NR < 4 || matches != 1)
				exit 1
			print claimed
		}
	' "$port_state"
}

verify_project_limit() {
	limit_project=$1
	limit_kib=$2
	limit_inodes=$3
	quota_report=$(/usr/sbin/repquota -P -n -O csv /) || {
		printf '[ajo] [error] app-boundary: repquota refused the project report\n' >&2
		return 1
	}
	printf '%s\n' "$quota_report" | /bin/busybox awk -F ',' \
		-v expected_project="$limit_project" \
		-v expected_kib="$limit_kib" \
		-v expected_inodes="$limit_inodes" '
		NR == 1 {
			header = $0 == "Project,BlockStatus,FileStatus,BlockUsed,BlockSoftLimit,BlockHardLimit,BlockGrace,FileUsed,FileSoftLimit,FileHardLimit,FileGrace"
			next
		}
		NF == 11 {
			project = $1
			sub(/^#/, "", project)
			if (project == expected_project) {
				matches++
				valid = $5 == 0 && $6 == expected_kib &&
					$9 == 0 && $10 == expected_inodes
			}
		}
		END { exit header && matches == 1 && valid ? 0 : 1 }
	'
}

set_project_limit() {
	limit_project=$1
	limit_kib=$2
	limit_inodes=$3
	/usr/sbin/setquota -P "$limit_project" 0 "$limit_kib" \
		0 "$limit_inodes" / || {
		printf '[ajo] [error] app-boundary: setquota refused project %s\n' \
			"$limit_project" >&2
		return 1
	}
}

verify_project_tree() {
	project_root=$1
	expected_project=$2
	/bin/busybox find "$project_root" -xdev -exec /bin/ash -c '
		expected=$1
		shift
		for project_path do
			attributes=$(/bin/lsattr -pd "$project_path") || exit 1
			# The first two fields are the decimal project and attribute set.
			set -- $attributes
			[ "$1" = "$expected" ] || exit 1
		done
	' ash "$expected_project" {} + || return 1
	/bin/busybox find "$project_root" -xdev -type d -exec /bin/ash -c '
		expected=$1
		shift
		for project_path do
			attributes=$(/bin/lsattr -pd "$project_path") || exit 1
			set -- $attributes
			[ "$1" = "$expected" ] || exit 1
			case $2 in *P*) ;; *) exit 1 ;; esac
		done
	' ash "$expected_project" {} +
}

verify_project_root() {
	project_root=$1
	expected_project=$2
	attributes=$(/bin/lsattr -pd "$project_root") || return 1
	# The first two fields are the decimal project and attribute set.
	# shellcheck disable=SC2086
	set -- $attributes
	[ "$1" = "$expected_project" ] || return 1
	case $2 in *P*) ;; *) return 1 ;; esac
}

normalize_project_tree() {
	project_root=$1
	project_id=$2
	project_kib=$3
	project_inodes=$4
	# Each step names itself on failure: a bare refusal here reaches the
	# operator as a degraded boot with nothing to act on.
	[ -d "$project_root" ] && [ ! -L "$project_root" ] || {
		printf '[ajo] [error] app-boundary: %s is not a project root\n' \
			"$project_root" >&2
		return 1
	}
	# The tree is claimed before the limit is written: a project that owns no
	# inode yet does not appear in the quota report, so verifying a limit
	# before the assignment would be verifying something that cannot exist.
	/bin/chattr -R -p "$project_id" "$project_root" || {
		printf '[ajo] [error] app-boundary: cannot assign project %s to %s\n' \
			"$project_id" "$project_root" >&2
		return 1
	}
	/bin/busybox find "$project_root" -xdev -type d \
		-exec /bin/chattr +P {} + || {
		printf '[ajo] [error] app-boundary: cannot inherit project %s under %s\n' \
			"$project_id" "$project_root" >&2
		return 1
	}
	verify_project_tree "$project_root" "$project_id" || {
		printf '[ajo] [error] app-boundary: project %s did not land under %s\n' \
			"$project_id" "$project_root" >&2
		return 1
	}
	set_project_limit "$project_id" "$project_kib" "$project_inodes" || {
		printf '[ajo] [error] app-boundary: cannot set project %s limits\n' \
			"$project_id" >&2
		return 1
	}
	verify_project_limit "$project_id" "$project_kib" "$project_inodes" || {
		printf '[ajo] [error] app-boundary: project %s limits did not read back\n' \
			"$project_id" >&2
		return 1
	}
}

app_project_id() {
	project_app=$1
	valid_app "$project_app" || return 1
	claimed_port=$(read_claimed_port "$project_app") || return 1
	case $claimed_port in 80[8-9][0-9]) ;; *) return 1 ;; esac
	project_id=$((AJO_APP_PROJECT_ID_BASE + claimed_port))
	[ "$project_id" -ne "$AJO_BACKUP_PROJECT_ID" ] || return 1
	[ "$project_id" -ne "$AJO_IMPORT_PROJECT_ID" ] || return 1
	printf '%s\n' "$project_id"
}

prepare_app_quota() {
	quota_app=$1
	valid_app "$quota_app" || return 1
	[ -d "$data_root" ] && [ ! -L "$data_root" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$data_root")" = '1000:1000:755' ] ||
		return 1
	quota_project=$(app_project_id "$quota_app") || return 1
	normalize_project_tree "$data_root/$quota_app" "$quota_project" \
		"$AJO_APP_QUOTA_KIB" "$AJO_APP_QUOTA_INODES"
}

verify_app_quota() {
	quota_app=$1
	valid_app "$quota_app" || return 1
	quota_project=$(app_project_id "$quota_app") || return 1
	verify_project_root "$data_root/$quota_app" "$quota_project" || return 1
	verify_project_limit "$quota_project" "$AJO_APP_QUOTA_KIB" \
		"$AJO_APP_QUOTA_INODES"
}

initialize_backup_quota() {
	[ -d "$backup_root" ] && [ ! -L "$backup_root" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$backup_root")" = '1000:1000:700' ] ||
		return 1
	normalize_project_tree "$backup_root" "$AJO_BACKUP_PROJECT_ID" \
		"$AJO_BACKUP_QUOTA_KIB" "$AJO_BACKUP_QUOTA_INODES"
}

verify_import_root() {
	[ -d "$import_root" ] && [ ! -L "$import_root" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$import_root")" = '1000:1000:700' ] ||
		return 1
	# Project quota commands below address the root filesystem.
	[ "$(/bin/busybox stat -c '%d' "$import_root")" = \
		"$(/bin/busybox stat -c '%d' /)" ] || return 1
}

verify_import_quota() {
	verify_import_root || return 1
	verify_project_root "$import_root" "$AJO_IMPORT_PROJECT_ID" || return 1
	verify_project_limit "$AJO_IMPORT_PROJECT_ID" "$AJO_IMPORT_QUOTA_KIB" \
		"$AJO_IMPORT_QUOTA_INODES"
}

initialize_import_quota() {
	verify_import_root || return 1
	if verify_project_root "$import_root" "$AJO_IMPORT_PROJECT_ID"; then
		verify_import_quota
		return
	fi
	# Only the empty provider-created directory may be assigned. Stale OCI
	# content must not be recursively repaired by a privileged boot helper.
	import_entries=$(/bin/busybox find "$import_root" -mindepth 1 \
		-maxdepth 1 -print -quit) || return 1
	[ -z "$import_entries" ] || return 1
	normalize_project_tree "$import_root" "$AJO_IMPORT_PROJECT_ID" \
		"$AJO_IMPORT_QUOTA_KIB" "$AJO_IMPORT_QUOTA_INODES"
}

publish_storage() {
	storage_result=$1
	storage_reason=$2
	storage_context=$3
	[ -d "$storage_state_dir" ] && [ ! -L "$storage_state_dir" ] || return 1
	storage_temp=$(/bin/busybox mktemp "$storage_state_dir/.storage.XXXXXX") ||
		return 1
	if {
		{
			printf 'schema\tajo.storage.state/v1\n'
			printf 'generated\t%s\n' "$(/bin/busybox date +%s)"
			printf 'context\t%s\n' "$storage_context"
			printf 'result\t%s\n' "$storage_result"
			printf 'reason\t%s\n' "$storage_reason"
			printf 'free_kib\t%s\n' "$free_kib"
			printf 'free_inodes\t%s\n' "$free_inodes"
			printf 'required_free_kib\t%s\n' "$required_free_kib"
			printf 'required_free_inodes\t%s\n' "$required_free_inodes"
			printf 'host_floor_kib\t%s\n' "$AJO_HOST_FREE_KIB_FLOOR"
			printf 'host_floor_inodes\t%s\n' "$AJO_HOST_FREE_INODE_FLOOR"
		} > "$storage_temp" &&
			/bin/busybox chmod 0644 "$storage_temp" &&
			/bin/busybox mv -f -- "$storage_temp" \
				"$storage_state_dir/last.tsv"
	}; then
		:
	else
		/bin/busybox rm -f -- "$storage_temp"
		return 1
	fi
}

check_floor() {
	floor_context=$1
	case $floor_context in
		initialize)
			write_kib=0
			write_inodes=0
			;;
		deploy)
			# The arriving App must fit its complete quota after the delivery
			# archive and image layers have consumed their headroom.
			write_kib=$((AJO_APP_QUOTA_KIB + AJO_DEPLOY_WRITE_KIB_HEADROOM))
			write_inodes=$((AJO_APP_QUOTA_INODES + AJO_DEPLOY_WRITE_INODE_HEADROOM))
			;;
		import)
			# Both the bounded private store and the promoted image may exist
			# until shared-store import succeeds.
			write_kib=$((AJO_APP_QUOTA_KIB + AJO_DEPLOY_WRITE_KIB_HEADROOM + AJO_IMPORT_QUOTA_KIB))
			write_inodes=$((AJO_APP_QUOTA_INODES + AJO_DEPLOY_WRITE_INODE_HEADROOM + AJO_IMPORT_QUOTA_INODES))
			;;
		backup)
			write_kib=$AJO_BACKUP_WRITE_KIB_HEADROOM
			write_inodes=$AJO_BACKUP_WRITE_INODE_HEADROOM
			;;
		*) return 1 ;;
	esac
	required_free_kib=$((AJO_HOST_FREE_KIB_FLOOR + write_kib))
	required_free_inodes=$((AJO_HOST_FREE_INODE_FLOOR + write_inodes))
	free_kib=$(/bin/busybox df -Pk / | /bin/busybox awk '
		$6 == "/" && $4 ~ /^[0-9]+$/ { value = $4; count++ }
		END { if (count == 1) print value; else exit 1 }
	') || return 1
	free_inodes=$(/bin/busybox df -Pi / | /bin/busybox awk '
		$6 == "/" && $4 ~ /^[0-9]+$/ { value = $4; count++ }
		END { if (count == 1) print value; else exit 1 }
	') || return 1
	if [ "$free_kib" -lt "$required_free_kib" ]; then
		publish_storage refused free_space_below_reserve "$floor_context" || return 1
		printf '[ajo] [error] app-boundary: %s needs %s free KiB; only %s remain\n' \
			"$floor_context" "$required_free_kib" "$free_kib" >&2
		return 1
	fi
	if [ "$free_inodes" -lt "$required_free_inodes" ]; then
		publish_storage refused free_inodes_below_reserve "$floor_context" || return 1
		printf '[ajo] [error] app-boundary: %s needs %s free inodes; only %s remain\n' \
			"$floor_context" "$required_free_inodes" "$free_inodes" >&2
		return 1
	fi
	publish_storage ready '' "$floor_context"
}

controllers_ready() {
	[ -d /sys/fs/cgroup ] && [ ! -L /sys/fs/cgroup ] || return 1
	[ -d "$cgroup_base" ] && [ ! -L "$cgroup_base" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$cgroup_base")" = '0:0:755' ] ||
		return 1
	for controller in memory cpu pids; do
		/bin/busybox grep -qw "$controller" /sys/fs/cgroup/cgroup.controllers ||
			return 1
		/bin/busybox grep -qw "$controller" \
			/sys/fs/cgroup/cgroup.subtree_control || return 1
		/bin/busybox grep -qw "$controller" \
			"$cgroup_base/cgroup.subtree_control" || return 1
	done
}

parent_process_free() {
	process_parent=$1
	parent_processes=$(/bin/busybox cat "$process_parent/cgroup.procs") ||
		return 1
	[ -z "$parent_processes" ]
}

enable_controllers() {
	[ -d /sys/fs/cgroup ] && [ ! -L /sys/fs/cgroup ] || return 1
	for controller in memory cpu pids; do
		/bin/busybox grep -qw "$controller" /sys/fs/cgroup/cgroup.controllers ||
			return 1
	done
	printf '%s\n' '+memory +cpu +pids' \
		> /sys/fs/cgroup/cgroup.subtree_control || return 1
	for controller in memory cpu pids; do
		/bin/busybox grep -qw "$controller" \
			/sys/fs/cgroup/cgroup.subtree_control || return 1
	done
	/bin/busybox mkdir -p "$cgroup_base" || return 1
	[ -d "$cgroup_base" ] && [ ! -L "$cgroup_base" ] || return 1
	/bin/busybox chown 0:0 "$cgroup_base" || return 1
	/bin/busybox chmod 0755 "$cgroup_base" || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$cgroup_base")" = '0:0:755' ] ||
		return 1
	parent_process_free "$cgroup_base" || return 1
	printf '%s\n' '+memory +cpu +pids' > "$cgroup_base/cgroup.subtree_control" ||
		return 1
	controllers_ready
}

limit_can_tighten() {
	limit_kind=$1
	current_limit=$2
	expected_limit=$3
	case $limit_kind in
		count)
			case $current_limit in
				max) return 0 ;;
				'' | *[!0-9]*) return 1 ;;
			esac
			[ "$current_limit" -ge "$expected_limit" ]
			;;
		cpu)
			printf '%s\n%s\n' "$current_limit" "$expected_limit" |
				/bin/busybox awk '
					NR == 1 && NF == 2 &&
						($1 == "max" || $1 ~ /^[1-9][0-9]*$/) &&
						$2 ~ /^[1-9][0-9]*$/ {
						current_quota = $1
						current_period = $2
						current_valid = 1
					}
					NR == 2 && NF == 2 && $1 ~ /^[1-9][0-9]*$/ &&
						$2 ~ /^[1-9][0-9]*$/ {
						expected_quota = $1
						expected_period = $2
						expected_valid = 1
					}
					END {
						if (!current_valid || !expected_valid)
							exit 1
						if (current_quota == "max")
							exit 0
						exit current_quota * expected_period >=
							expected_quota * current_period ? 0 : 1
					}
				'
			;;
		*) return 1 ;;
	esac
}

write_limit() {
	limit_path=$1
	expected_limit=$2
	limit_kind=$3
	[ -f "$limit_path" ] && [ ! -L "$limit_path" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g' "$limit_path")" = '0:0' ] || return 1
	current_limit=$(/bin/busybox cat "$limit_path") || return 1
	limit_can_tighten "$limit_kind" "$current_limit" "$expected_limit" ||
		return 1
	printf '%s\n' "$expected_limit" > "$limit_path" || return 1
	[ "$(/bin/busybox cat "$limit_path")" = "$expected_limit" ]
}

verify_parent_limits() {
	limit_parent=$1
	for limit_file in memory.max cpu.max pids.max; do
		[ -f "$limit_parent/$limit_file" ] &&
			[ ! -L "$limit_parent/$limit_file" ] || return 1
		[ "$(/bin/busybox stat -c '%u:%g' \
			"$limit_parent/$limit_file")" = '0:0' ] || return 1
	done
	[ "$(/bin/busybox cat "$limit_parent/memory.max")" = \
		"$AJO_APP_MEMORY_MAX" ] || return 1
	[ "$(/bin/busybox cat "$limit_parent/cpu.max")" = \
		"$AJO_APP_CPU_MAX" ] || return 1
	[ "$(/bin/busybox cat "$limit_parent/pids.max")" = \
		"$AJO_APP_PIDS_MAX" ]
}

valid_libpod_name() {
	libpod_id=${1#libpod-}
	[ "$libpod_id" != "$1" ] && [ "${#libpod_id}" -eq 64 ] || return 1
	case $libpod_id in '' | *[!0-9a-f]*) return 1 ;; esac
}

verify_known_topology() {
	topology_parent=$1
	topology_dirs=$(/bin/busybox find "$topology_parent" -mindepth 1 \
		-maxdepth 1 \( -type d -o -type l \) -print) || return 1
	# Intentional splitting: cgroupfs child names are constrained below and
	# cannot contain whitespace.
	for topology_path in $topology_dirs; do
		[ -d "$topology_path" ] && [ ! -L "$topology_path" ] || return 1
		topology_name=${topology_path##*/}
		case $topology_name in
			.launcher) ;;
			libpod-*) valid_libpod_name "$topology_name" || return 1 ;;
			*) return 1 ;;
		esac
	done
}

verify_exact_topology() {
	topology_parent=$1
	expected_id=$2
	launcher_found=
	payload_found=
	topology_dirs=$(/bin/busybox find "$topology_parent" -mindepth 1 \
		-maxdepth 1 \( -type d -o -type l \) -print) || return 1
	# Intentional splitting: the only accepted names are literals or a full
	# lowercase container ID.
	for topology_path in $topology_dirs; do
		[ -d "$topology_path" ] && [ ! -L "$topology_path" ] || return 1
		topology_name=${topology_path##*/}
		case $topology_name in
			.launcher) launcher_found=yes ;;
			libpod-"$expected_id") payload_found=yes ;;
			*) return 1 ;;
		esac
	done
	[ -n "$launcher_found" ] && [ -n "$payload_found" ]
}

read_delegate_names() {
	delegate_source=/sys/kernel/cgroup/delegate
	[ -f "$delegate_source" ] && [ ! -L "$delegate_source" ] || return 1
	/bin/busybox awk '
		{
			for (field = 1; field <= NF; field++) {
				name = $field
				if (name !~ /^[a-z0-9][a-z0-9._-]*$/ || seen[name]++)
					exit 1
				names = names (count ? " " : "") name
				count++
			}
		}
		END {
			if (count)
				print names
			else
				exit 1
		}
	' "$delegate_source"
}

verify_delegation() {
	delegation_parent=$1
	[ "$(/bin/busybox stat -c '%u:%g' "$delegation_parent")" = \
		'1000:1000' ] || return 1
	delegate_names=$(read_delegate_names) || return 1
	required_procs=
	required_threads=
	required_subtree=
	delegated_set=' '
	for delegate_name in $delegate_names; do
		case $delegate_name in
			memory.max | cpu.max | pids.max) return 1 ;;
			cgroup.procs) required_procs=yes ;;
			cgroup.threads) required_threads=yes ;;
			cgroup.subtree_control) required_subtree=yes ;;
		esac
		delegate_path=$delegation_parent/$delegate_name
		[ -f "$delegate_path" ] && [ ! -L "$delegate_path" ] || return 1
		[ "$(/bin/busybox stat -c '%u:%g' "$delegate_path")" = \
			'1000:1000' ] || return 1
		delegated_set=$delegated_set$delegate_name' '
	done
	[ -n "$required_procs" ] && [ -n "$required_threads" ] &&
		[ -n "$required_subtree" ] || return 1
	parent_files=$(/bin/busybox find "$delegation_parent" -mindepth 1 \
		-maxdepth 1 -type f -print) || return 1
	# Intentional splitting: cgroup control filenames cannot contain whitespace.
	for parent_file in $parent_files; do
		[ "$(/bin/busybox stat -c '%u:%g' "$parent_file")" = \
			'1000:1000' ] || continue
		parent_name=${parent_file##*/}
		case $delegated_set in
			*" $parent_name "*) ;;
			*) return 1 ;;
		esac
	done
}

delegate_parent() {
	delegation_parent=$1
	delegate_names=$(read_delegate_names) || return 1
	required_procs=
	required_threads=
	required_subtree=
	for delegate_name in $delegate_names; do
		case $delegate_name in
			memory.max | cpu.max | pids.max) return 1 ;;
			cgroup.procs) required_procs=yes ;;
			cgroup.threads) required_threads=yes ;;
			cgroup.subtree_control) required_subtree=yes ;;
		esac
		delegate_path=$delegation_parent/$delegate_name
		[ -f "$delegate_path" ] && [ ! -L "$delegate_path" ] || return 1
		/bin/busybox chown 1000:1000 "$delegate_path" || return 1
	done
	[ -n "$required_procs" ] && [ -n "$required_threads" ] &&
		[ -n "$required_subtree" ] || return 1
	/bin/busybox chown 1000:1000 "$delegation_parent" || return 1
	verify_delegation "$delegation_parent"
}

read_process_identity() {
	identity_pid=$1
	case $identity_pid in '' | *[!0-9]* | 0) return 1 ;; esac
	[ -f "/proc/$identity_pid/status" ] || return 1
	/bin/busybox awk '
		/^Pid:/ {
			if (NF != 2 || $2 !~ /^[1-9][0-9]*$/) exit 1
			pid = $2
			pid_count++
		}
		/^PPid:/ {
			if (NF != 2 || $2 !~ /^[0-9]+$/) exit 1
			ppid = $2
			ppid_count++
		}
		/^Uid:/ {
			if (NF != 5 || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ ||
				$4 !~ /^[0-9]+$/ || $5 !~ /^[0-9]+$/) exit 1
			ruid = $2
			euid = $3
			suid = $4
			fsuid = $5
			uid_count++
		}
		END {
			if (pid_count == 1 && ppid_count == 1 && uid_count == 1)
				print pid, ppid, ruid, euid, suid, fsuid
			else
				exit 1
		}
	' "/proc/$identity_pid/status"
}

validate_launcher_pid() {
	requested_launcher=$1
	case $requested_launcher in '' | *[!0-9]* | 0) return 1 ;; esac
	walk_pid=$$
	ancestry_depth=0
	while [ "$ancestry_depth" -lt 64 ]; do
		process_identity=$(read_process_identity "$walk_pid") || return 1
		# Intentional splitting: the parser emits exactly six decimal fields.
		# shellcheck disable=SC2086
		set -- $process_identity
		[ "$#" -eq 6 ] && [ "$1" = "$walk_pid" ] || return 1
		parent_pid=$2
		process_ruid=$3
		process_euid=$4
		process_suid=$5
		process_fsuid=$6
		if [ "$process_euid" -eq 1000 ]; then
			[ "$walk_pid" = "$requested_launcher" ] &&
				[ "$process_ruid" -eq 1000 ] &&
				[ "$process_suid" -eq 1000 ] &&
				[ "$process_fsuid" -eq 1000 ]
			return
		fi
		[ "$process_euid" -eq 0 ] || return 1
		case $parent_pid in '' | *[!0-9]* | 0) return 1 ;; esac
		walk_pid=$parent_pid
		ancestry_depth=$((ancestry_depth + 1))
	done
	return 1
}

verify_membership() {
	membership_pid=$1
	membership_path=$2
	[ -d "/proc/$membership_pid" ] || return 1
	/bin/busybox awk -F: -v expected="$membership_path" '
		$1 == "0" && $2 == "" && $3 == expected { found++ }
		END { exit found == 1 ? 0 : 1 }
	' "/proc/$membership_pid/cgroup"
}

lock_import() {
	# Never unlink this inode: import and finish serialize their empty check
	# and mutation even when two operator helpers arrive concurrently.
	if [ ! -e "$import_lock" ] && [ ! -L "$import_lock" ]; then
		(umask 077; /bin/busybox touch "$import_lock") || return 1
	fi
	[ -f "$import_lock" ] && [ ! -L "$import_lock" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$import_lock")" = '0:0:600' ] ||
		return 1
	exec 9>"$import_lock" || return 1
	/bin/busybox flock -n 9
}

verify_import_leaf() {
	[ -d "$import_cgroup" ] && [ ! -L "$import_cgroup" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$import_cgroup")" = '0:0:755' ] ||
		return 1
	for import_control in cgroup.type cgroup.procs cgroup.threads \
		cgroup.subtree_control cgroup.kill memory.max cpu.max pids.max
	do
		[ -f "$import_cgroup/$import_control" ] &&
			[ ! -L "$import_cgroup/$import_control" ] || return 1
		[ "$(/bin/busybox stat -c '%u:%g' \
			"$import_cgroup/$import_control")" = '0:0' ] || return 1
	done
	[ "$(/bin/busybox cat "$import_cgroup/cgroup.type")" = domain ] ||
		return 1
	[ -z "$(/bin/busybox cat "$import_cgroup/cgroup.subtree_control")" ] ||
		return 1
	import_children=$(/bin/busybox find "$import_cgroup" -mindepth 1 \
		-maxdepth 1 \( -type d -o -type l \) -print) || return 1
	[ -z "$import_children" ]
}

prepare_import() {
	import_pid=$1
	validate_launcher_pid "$import_pid" || return 1
	lock_import || return 1
	verify_import_quota || return 1
	enable_controllers || return 1
	if [ ! -e "$import_cgroup" ] && [ ! -L "$import_cgroup" ]; then
		/bin/busybox mkdir "$import_cgroup" || return 1
		/bin/busybox chmod 0755 "$import_cgroup" || return 1
	fi
	verify_import_leaf || return 1
	parent_process_free "$import_cgroup" || return 1
	write_limit "$import_cgroup/memory.max" "$AJO_IMPORT_MEMORY_MAX" count ||
		return 1
	write_limit "$import_cgroup/cpu.max" "$AJO_IMPORT_CPU_MAX" cpu || return 1
	write_limit "$import_cgroup/pids.max" "$AJO_IMPORT_PIDS_MAX" count ||
		return 1
	validate_launcher_pid "$import_pid" || return 1
	parent_process_free "$import_cgroup" || return 1
	printf '%s\n' "$import_pid" > "$import_cgroup/cgroup.procs" || return 1
	verify_membership "$import_pid" /ajo-import
}

verify_outside_import() {
	outside_pid=$1
	/bin/busybox awk -F: '
		$1 == "0" && $2 == "" && NF == 3 && $3 ~ /^\// {
			found++
			outside = $3 != "/ajo-import" && $3 !~ /^\/ajo-import\//
		}
		END { exit found == 1 && outside ? 0 : 1 }
	' "/proc/$outside_pid/cgroup"
}

finish_import() {
	import_supervisor=$1
	validate_launcher_pid "$import_supervisor" || return 1
	# The supervisor must survive group-wide cleanup to observe its result.
	verify_outside_import "$import_supervisor" || return 1
	lock_import || return 1
	if [ ! -e "$import_cgroup" ] && [ ! -L "$import_cgroup" ]; then
		return 0
	fi
	verify_import_leaf || return 1
	validate_launcher_pid "$import_supervisor" || return 1
	verify_outside_import "$import_supervisor" || return 1
	printf '1\n' > "$import_cgroup/cgroup.kill" || return 1
	import_wait=0
	while [ "$import_wait" -lt 50 ]; do
		parent_process_free "$import_cgroup" && return 0
		/bin/busybox sleep 0.1 || return 1
		import_wait=$((import_wait + 1))
	done
	parent_process_free "$import_cgroup"
}

prepare_parent() {
	prepare_app_name=$1
	app_cgroup=$cgroup_base/$prepare_app_name
	if [ -e "$app_cgroup" ] || [ -L "$app_cgroup" ]; then
		[ -d "$app_cgroup" ] && [ ! -L "$app_cgroup" ] || return 1
		case $(/bin/busybox stat -c '%u:%g' "$app_cgroup") in
			0:0 | 1000:1000) ;;
			*) return 1 ;;
		esac
	else
		/bin/busybox mkdir "$app_cgroup" || return 1
	fi
	[ -f "$app_cgroup/cgroup.type" ] && [ ! -L "$app_cgroup/cgroup.type" ] ||
		return 1
	verify_known_topology "$app_cgroup" || return 1
	parent_process_free "$app_cgroup" || return 1
	write_limit "$app_cgroup/memory.max" "$AJO_APP_MEMORY_MAX" count ||
		return 1
	write_limit "$app_cgroup/cpu.max" "$AJO_APP_CPU_MAX" cpu || return 1
	write_limit "$app_cgroup/pids.max" "$AJO_APP_PIDS_MAX" count || return 1
	launcher_cgroup=$app_cgroup/.launcher
	if [ -e "$launcher_cgroup" ] || [ -L "$launcher_cgroup" ]; then
		[ -d "$launcher_cgroup" ] && [ ! -L "$launcher_cgroup" ] || return 1
		[ "$(/bin/busybox stat -c '%u:%g' "$launcher_cgroup")" = '0:0' ] ||
			return 1
	else
		/bin/busybox mkdir "$launcher_cgroup" || return 1
	fi
	printf '%s\n' '+memory +cpu +pids' > "$app_cgroup/cgroup.subtree_control" ||
		return 1
	for controller in memory cpu pids; do
		/bin/busybox grep -qw "$controller" \
			"$app_cgroup/cgroup.subtree_control" || return 1
	done
	parent_process_free "$app_cgroup" || return 1
	delegate_parent "$app_cgroup" || return 1
	verify_parent_limits "$app_cgroup" || return 1
	parent_process_free "$app_cgroup"
}

prepare_app() {
	prepare_app_name=$1
	launcher_pid=$2
	valid_app "$prepare_app_name" || return 1
	validate_launcher_pid "$launcher_pid" || return 1
	prepare_app_quota "$prepare_app_name" || return 1
	enable_controllers || return 1
	prepare_parent "$prepare_app_name" || return 1
	validate_launcher_pid "$launcher_pid" || return 1
	launcher_cgroup=$cgroup_base/$prepare_app_name/.launcher
	printf '%s\n' "$launcher_pid" > "$launcher_cgroup/cgroup.procs" || return 1
	verify_membership "$launcher_pid" "/ajo/$prepare_app_name/.launcher" ||
		return 1
	parent_process_free "$cgroup_base/$prepare_app_name"
}

verify_app() {
	verify_app_name=$1
	valid_app "$verify_app_name" || return 1
	container_record=$(/bin/busybox su -s /bin/ash ajo-ops -c \
		"podman inspect --format '{{.Id}} {{.State.Pid}} {{.State.Running}}' '$verify_app_name'" \
		2>/dev/null) || return 1
	# Intentional splitting: podman emits one full ID, one PID and one boolean.
	# shellcheck disable=SC2086
	set -- $container_record
	[ "$#" -eq 3 ] || return 1
	container_id=$1
	container_pid=$2
	container_running=$3
	[ "${#container_id}" -eq 64 ] || return 1
	case $container_id in '' | *[!0-9a-f]*) return 1 ;; esac
	case $container_pid in '' | *[!0-9]* | 0) return 1 ;; esac
	[ "$container_running" = true ] || return 1
	verify_app_quota "$verify_app_name" || return 1
	controllers_ready || return 1
	app_cgroup=$cgroup_base/$verify_app_name
	[ -d "$app_cgroup" ] && [ ! -L "$app_cgroup" ] || return 1
	verify_parent_limits "$app_cgroup" || return 1
	parent_process_free "$app_cgroup" || return 1
	for controller in memory cpu pids; do
		/bin/busybox grep -qw "$controller" \
			"$app_cgroup/cgroup.subtree_control" || return 1
	done
	verify_delegation "$app_cgroup" || return 1
	verify_exact_topology "$app_cgroup" "$container_id" || return 1
	verify_membership "$container_pid" \
		"/ajo/$verify_app_name/libpod-$container_id"
}

stop_app() {
	stop_app_name=$1
	valid_app "$stop_app_name" || return 1
	container_running=$(/bin/busybox su -s /bin/ash ajo-ops -c \
		"podman inspect --format '{{.State.Running}}' '$stop_app_name'" \
		2>/dev/null) || return 1
	case $container_running in
		false) return 0 ;;
		true) ;;
		*) return 1 ;;
	esac
	if /bin/busybox su -s /bin/ash ajo-ops -c \
		"podman stop --time 5 '$stop_app_name'" >/dev/null 2>&1
	then
		:
	elif /bin/busybox su -s /bin/ash ajo-ops -c \
		"podman kill --signal KILL '$stop_app_name'" >/dev/null 2>&1
	then
		:
	else
		return 1
	fi
	container_running=$(/bin/busybox su -s /bin/ash ajo-ops -c \
		"podman inspect --format '{{.State.Running}}' '$stop_app_name'" \
		2>/dev/null) || return 1
	[ "$container_running" = false ]
}

verb=${1:?usage: app-boundary initialize | floor deploy|backup|import | prepare <app> <launcher-pid> | verify <app> | import <worker-pid> | import-finish <supervisor-pid>}
case $verb in
	initialize)
		[ "$#" -eq 1 ] || exit 1
		enable_controllers || {
			printf '[ajo] [error] app-boundary: cgroup controllers are unavailable\n' >&2
			exit 1
		}
		initialize_backup_quota || {
			printf '[ajo] [error] app-boundary: backup project quota is unavailable\n' >&2
			exit 1
		}
		initialize_import_quota || {
			printf '[ajo] [error] app-boundary: import project quota is unavailable\n' >&2
			exit 1
		}
		check_floor initialize || {
			printf '[ajo] [error] app-boundary: host storage floor is unavailable\n' >&2
			exit 1
		}
		printf '[ajo] resource-boundaries-ready cgroup=memory,cpu,pids quota=project storage_floor=measured\n'
		;;
	floor)
		[ "$#" -eq 2 ] || exit 1
		case $2 in deploy | backup | import) ;; *) exit 1 ;; esac
		check_floor "$2" || exit 1
		;;
	prepare)
		if [ "$#" -ne 3 ] || ! valid_app "$2"; then
			printf '[ajo] [error] app-boundary: invalid App preparation request\n' >&2
			exit 1
		fi
		if ! prepare_app "$2" "$3"; then
			printf '[ajo] [error] app-boundary: preparation did not land for %s\n' \
				"$2" >&2
			exit 1
		fi
		;;
	import)
		[ "$#" -eq 2 ] || exit 1
		prepare_import "$2" || {
			printf '[ajo] [error] app-boundary: import preparation failed\n' >&2
			exit 1
		}
		;;
	import-finish)
		[ "$#" -eq 2 ] || exit 1
		finish_import "$2" || {
			printf '[ajo] [error] app-boundary: import cleanup failed\n' >&2
			exit 1
		}
		;;
	verify)
		if [ "$#" -ne 2 ] || ! valid_app "$2"; then
			printf '[ajo] [error] app-boundary: invalid App verification request\n' >&2
			exit 1
		fi
		if ! verify_app "$2"; then
			if ! stop_app "$2"; then
				printf '[ajo] [error] app-boundary: cannot stop drifted %s\n' \
					"$2" >&2
			fi
			printf '[ajo] [error] app-boundary: verification failed for %s\n' \
				"$2" >&2
			exit 1
		fi
		;;
	*)
		printf '[ajo] [error] app-boundary: unknown verb\n' >&2
		exit 1
		;;
esac
