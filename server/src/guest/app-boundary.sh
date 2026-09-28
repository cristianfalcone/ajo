#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# app-boundary initialize
# app-boundary floor deploy|backup|import
# app-boundary prepare <app> <launcher-pid>
# app-boundary verify <app>
# app-boundary import|backup <worker-pid>
# app-boundary import-finish|backup-finish <supervisor-pid>
#
# Root assigns the App's durable project quota, prepares a bounded delegated
# parent and places only the synchronous one-shot operator launcher inside it.
# crun then creates the tenant leaf before exec. Tenant parents live under
# /ajo, whose memory ceiling is MemTotal minus the host reserve; the admin's
# parent is /ajo-admin, outside it (lib.sh cgroup_of). Root gives each
# launcher its OOM score; verify finds the App's network helpers and lowers a
# tenant's running processes. The OCI importer and the backup worker each run
# in one root-owned worker leaf with its named limit set, which their
# supervisor drains from outside. This helper also publishes a
# mounted-filesystem free-block and free-inode admission check before deploy
# and backup writes.
# Every quota, cgroup and OOM value written is read back before success. Its
# only callers are root and the root-equivalent operator: App names are
# checked once at the verb, and a launcher or supervisor PID is trusted as
# given, then proven by its cgroup membership.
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
backup_cgroup=/sys/fs/cgroup/ajo-backup
backup_lock=/run/ajo-backup.lock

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

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

# The port becomes the App's project ID, so root reads the operator's registry
# whole: a port claimed twice would share one quota, and a row out of range is
# drift for every App, as the admin's reader of the same file holds.
read_claimed_port() {
	claimed_app=$1
	[ -f "$port_state" ] && [ ! -L "$port_state" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$port_state")" = '1000:1000:644' ] ||
		return 1
	claimed_ports=$(/bin/busybox awk -F '\t' -v expected="$claimed_app" '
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
			if (NF != 3 || $1 != "port" ||
			    $3 !~ /^[1-9][0-9]*$/ || seen_name[$2]++ || seen_port[$3]++)
				exit 1
			if ($2 == expected) {
				claimed = $3
				matches++
			}
			print $3
		}
		END {
			if (NR < 4 || matches != 1)
				exit 1
			print claimed
		}
	' "$port_state") || return 1
	# Every row's port, then the App's own last. Intentional splitting: the
	# awk printed canonical integers only.
	for claimed_port in $claimed_ports; do
		port_valid "$claimed_port" || return 1
	done
	printf '%s\n' "$claimed_port"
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
			# The first two fields are the decimal project and attribute set;
			# directories also carry inheritance.
			set -- $attributes
			[ "$1" = "$expected" ] || exit 1
			[ ! -d "$project_path" ] || [ -L "$project_path" ] ||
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
	claimed_port=$(read_claimed_port "$project_app") || return 1
	project_id=$((AJO_APP_PROJECT_ID_BASE + claimed_port))
	[ "$project_id" -ne "$AJO_BACKUP_PROJECT_ID" ] || return 1
	[ "$project_id" -ne "$AJO_IMPORT_PROJECT_ID" ] || return 1
	printf '%s\n' "$project_id"
}

prepare_app_quota() {
	quota_app=$1
	[ -d "$data_root" ] && [ ! -L "$data_root" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$data_root")" = '1000:1000:755' ] ||
		return 1
	quota_project=$(app_project_id "$quota_app") || return 1
	normalize_project_tree "$data_root/$quota_app" "$quota_project" \
		"$AJO_APP_QUOTA_KIB" "$AJO_APP_QUOTA_INODES"
}

verify_app_quota() {
	quota_app=$1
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

# The tenant ceiling in bytes: MemTotal minus the host reserve. Past it the
# kernel reclaims and then OOM-kills inside /ajo. It bounds only the tenants:
# host work that outgrows the reserve meets the global OOM killer, which takes
# the admin last (set_oom_score).
tenant_memory() {
	memory_total_kib=$(/bin/busybox awk '
		$1 == "MemTotal:" && $2 ~ /^[1-9][0-9]*$/ && $3 == "kB" { value = $2; count++ }
		END { if (count == 1) print value; else exit 1 }
	' /proc/meminfo) || return 1
	tenant_memory_max=$((memory_total_kib * 1024 - AJO_HOST_MEMORY_RESERVE))
	[ "$tenant_memory_max" -gt 0 ]
}

# tenant <app>: the App's parent lies under /ajo. Only such an App depends on
# the tenant ceiling; the admin's launch and verification never read it.
tenant() {
	case $(cgroup_of "$1") in /ajo/*) ;; *) return 1 ;; esac
}

# The ceiling only tightens: a MemTotal that grew at runtime keeps the old one
# and refuses tenant launches until the next boot.
set_ceiling() {
	tenant_memory || return 1
	write_limit "$cgroup_base/memory.max" "$tenant_memory_max" count
}

ceiling_ready() {
	tenant_memory || return 1
	[ "$(/bin/busybox cat "$cgroup_base/memory.max")" = "$tenant_memory_max" ]
}

# set_oom_score <pid> <score>: root writes a process's OOM score in one write
# without a newline, which the kernel would parse alone and refuse, and reads
# it back. The kernel lets a process raise its own score but not lower it below
# the one root last wrote, and children inherit both. The admin's launcher gets
# a low score, so a global OOM takes host or tenant work before the control
# plane; a tenant's launcher gets the highest, so a launch at the tenant
# ceiling is killed before any running App (resource-limits.conf).
set_oom_score() {
	case $1 in '' | *[!0-9]*) return 1 ;; esac
	printf '%s' "$2" > "/proc/$1/oom_score_adj" || return 1
	[ "$(/bin/busybox cat "/proc/$1/oom_score_adj")" = "$2" ]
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

# Enable the three controllers down to the App base; controllers_ready is the
# one check that they landed.
enable_controllers() {
	[ -d /sys/fs/cgroup ] && [ ! -L /sys/fs/cgroup ] || return 1
	printf '%s\n' '+memory +cpu +pids' \
		> /sys/fs/cgroup/cgroup.subtree_control || return 1
	/bin/busybox mkdir -p "$cgroup_base" || return 1
	[ -d "$cgroup_base" ] && [ ! -L "$cgroup_base" ] || return 1
	/bin/busybox chown 0:0 "$cgroup_base" || return 1
	/bin/busybox chmod 0755 "$cgroup_base" || return 1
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

# delegate <parent> chown|verify: hand the kernel's delegatable files and the
# parent to the operator, or verify they are handed over. The limits are never
# delegated, and no other file of the parent may belong to the operator.
delegate() {
	delegation_parent=$1
	delegate_names=$(read_delegate_names) || return 1
	required=0
	delegated_set=' '
	for delegate_name in $delegate_names; do
		case $delegate_name in
			memory.max | cpu.max | pids.max) return 1 ;;
			cgroup.procs | cgroup.threads | cgroup.subtree_control) required=$((required + 1)) ;;
		esac
		delegate_path=$delegation_parent/$delegate_name
		[ -f "$delegate_path" ] && [ ! -L "$delegate_path" ] || return 1
		[ "$2" = verify ] || /bin/busybox chown 1000:1000 "$delegate_path" || return 1
		[ "$(/bin/busybox stat -c '%u:%g' "$delegate_path")" = \
			'1000:1000' ] || return 1
		delegated_set=$delegated_set$delegate_name' '
	done
	# read_delegate_names refuses duplicates, so three means all three.
	[ "$required" -eq 3 ] || return 1
	[ "$2" = verify ] || /bin/busybox chown 1000:1000 "$delegation_parent" || return 1
	[ "$(/bin/busybox stat -c '%u:%g' "$delegation_parent")" = \
		'1000:1000' ] || return 1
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

verify_membership() {
	membership_pid=$1
	membership_path=$2
	[ -d "/proc/$membership_pid" ] || return 1
	/bin/busybox awk -F: -v expected="$membership_path" '
		$1 == "0" && $2 == "" && $3 == expected { found++ }
		END { exit found == 1 ? 0 : 1 }
	' "/proc/$membership_pid/cgroup"
}

# worker_set import|backup: the leaf, lock, membership path and limits of one
# worker.
worker_set() {
	worker_name=$1
	case $worker_name in
		import)
			worker_cgroup=$import_cgroup
			worker_lock=$import_lock
			worker_memory=$AJO_IMPORT_MEMORY_MAX
			worker_cpu=$AJO_IMPORT_CPU_MAX
			worker_pids=$AJO_IMPORT_PIDS_MAX
			;;
		backup)
			worker_cgroup=$backup_cgroup
			worker_lock=$backup_lock
			worker_memory=$AJO_BACKUP_MEMORY_MAX
			worker_cpu=$AJO_BACKUP_CPU_MAX
			worker_pids=$AJO_BACKUP_PIDS_MAX
			;;
		*) return 1 ;;
	esac
	worker_member=/ajo-$worker_name
}

lock_worker() {
	# Never unlink this inode: joining and draining serialize their empty
	# check and mutation even when two helpers arrive concurrently.
	if [ ! -e "$worker_lock" ] && [ ! -L "$worker_lock" ]; then
		(umask 077; /bin/busybox touch "$worker_lock") || return 1
	fi
	[ -f "$worker_lock" ] && [ ! -L "$worker_lock" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$worker_lock")" = '0:0:600' ] ||
		return 1
	exec 9>"$worker_lock" || return 1
	/bin/busybox flock -n 9
}

verify_worker_leaf() {
	[ -d "$worker_cgroup" ] && [ ! -L "$worker_cgroup" ] || return 1
	[ "$(/bin/busybox stat -c '%u:%g:%a' "$worker_cgroup")" = '0:0:755' ] ||
		return 1
	for worker_control in cgroup.type cgroup.procs cgroup.threads \
		cgroup.subtree_control cgroup.kill memory.max cpu.max pids.max
	do
		[ -f "$worker_cgroup/$worker_control" ] &&
			[ ! -L "$worker_cgroup/$worker_control" ] || return 1
		[ "$(/bin/busybox stat -c '%u:%g' \
			"$worker_cgroup/$worker_control")" = '0:0' ] || return 1
	done
	[ "$(/bin/busybox cat "$worker_cgroup/cgroup.type")" = domain ] ||
		return 1
	[ -z "$(/bin/busybox cat "$worker_cgroup/cgroup.subtree_control")" ] ||
		return 1
	worker_children=$(/bin/busybox find "$worker_cgroup" -mindepth 1 \
		-maxdepth 1 \( -type d -o -type l \) -print) || return 1
	[ -z "$worker_children" ]
}

prepare_worker() {
	worker_set "$1" || return 1
	worker_pid=$2
	lock_worker || return 1
	if [ "$worker_name" = import ]; then
		verify_import_quota || return 1
	fi
	enable_controllers || return 1
	if [ ! -e "$worker_cgroup" ] && [ ! -L "$worker_cgroup" ]; then
		/bin/busybox mkdir "$worker_cgroup" || return 1
		/bin/busybox chmod 0755 "$worker_cgroup" || return 1
	fi
	verify_worker_leaf || return 1
	# Only root writes this leaf's processes; one check before any change.
	parent_process_free "$worker_cgroup" || return 1
	write_limit "$worker_cgroup/memory.max" "$worker_memory" count || return 1
	write_limit "$worker_cgroup/cpu.max" "$worker_cpu" cpu || return 1
	write_limit "$worker_cgroup/pids.max" "$worker_pids" count || return 1
	printf '%s\n' "$worker_pid" > "$worker_cgroup/cgroup.procs" || return 1
	verify_membership "$worker_pid" "$worker_member"
}

verify_outside_worker() {
	outside_pid=$1
	/bin/busybox awk -F: -v leaf="$worker_member" '
		$1 == "0" && $2 == "" && NF == 3 && $3 ~ /^\// {
			found++
			outside = $3 != leaf && index($3, leaf "/") != 1
		}
		END { exit found == 1 && outside ? 0 : 1 }
	' "/proc/$outside_pid/cgroup"
}

finish_worker() {
	worker_set "$1" || return 1
	worker_supervisor=$2
	lock_worker || return 1
	if [ ! -e "$worker_cgroup" ] && [ ! -L "$worker_cgroup" ]; then
		return 0
	fi
	verify_worker_leaf || return 1
	# The supervisor must survive group-wide cleanup to observe its result.
	verify_outside_worker "$worker_supervisor" || return 1
	printf '1\n' > "$worker_cgroup/cgroup.kill" || return 1
	worker_wait=0
	while [ "$worker_wait" -lt 50 ]; do
		parent_process_free "$worker_cgroup" && return 0
		/bin/busybox sleep 0.1 || return 1
		worker_wait=$((worker_wait + 1))
	done
	parent_process_free "$worker_cgroup"
}

prepare_parent() {
	prepare_app_name=$1
	app_cgroup=/sys/fs/cgroup$(cgroup_of "$prepare_app_name")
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
	delegate "$app_cgroup" chown || return 1
	verify_parent_limits "$app_cgroup"
}

prepare_app() {
	prepare_app_name=$1
	launcher_pid=$2
	prepare_app_quota "$prepare_app_name" || return 1
	enable_controllers || return 1
	if tenant "$prepare_app_name"; then
		set_ceiling || return 1
	fi
	prepare_parent "$prepare_app_name" || return 1
	# The App parent holds no process of its own; only the launcher enters,
	# through its child.
	parent_process_free "$app_cgroup" || return 1
	launch_score=$AJO_ADMIN_OOM_SCORE_ADJ
	if tenant "$prepare_app_name"; then
		launch_score=$AJO_LAUNCH_OOM_SCORE_ADJ
	fi
	set_oom_score "$launcher_pid" "$launch_score" || return 1
	printf '%s\n' "$launcher_pid" > "$launcher_cgroup/cgroup.procs" || return 1
	verify_membership "$launcher_pid" "$(cgroup_of "$prepare_app_name")/.launcher"
}

verify_app() {
	verify_app_name=$1
	container_record=$(/bin/busybox su -s /bin/ash ajo-ops -c \
		"podman inspect --format '{{.Id}} {{.State.Pid}} {{.State.ConmonPid}} {{.State.Running}}' '$verify_app_name'" \
		2>/dev/null) || return 1
	# Intentional splitting: podman emits one full ID, two PIDs and one boolean.
	# shellcheck disable=SC2086
	set -- $container_record
	[ "$#" -eq 4 ] || return 1
	container_id=$1
	container_pid=$2
	conmon_pid=$3
	container_running=$4
	[ "${#container_id}" -eq 64 ] || return 1
	case $container_id in '' | *[!0-9a-f]*) return 1 ;; esac
	case $container_pid in '' | *[!0-9]* | 0) return 1 ;; esac
	case $conmon_pid in '' | *[!0-9]* | 0) return 1 ;; esac
	[ "$container_running" = true ] || return 1
	verify_app_quota "$verify_app_name" || return 1
	controllers_ready || return 1
	if tenant "$verify_app_name"; then
		ceiling_ready || return 1
	fi
	app_cgroup=/sys/fs/cgroup$(cgroup_of "$verify_app_name")
	[ -d "$app_cgroup" ] && [ ! -L "$app_cgroup" ] || return 1
	verify_parent_limits "$app_cgroup" || return 1
	parent_process_free "$app_cgroup" || return 1
	for controller in memory cpu pids; do
		/bin/busybox grep -qw "$controller" \
			"$app_cgroup/cgroup.subtree_control" || return 1
	done
	delegate "$app_cgroup" verify || return 1
	verify_exact_topology "$app_cgroup" "$container_id" || return 1
	verify_membership "$container_pid" \
		"$(cgroup_of "$verify_app_name")/libpod-$container_id"
}

# score_member <pid> <cgroup> <score>: root scores a process only while it is
# in the cgroup it was found in. One that exited meanwhile freed its PID for any
# process, a tenant's included, which must not keep a floor it could never set
# itself: a PID that left the cgroup by the write gets back the score, and with
# it the floor, it had just before.
score_member() {
	verify_membership "$1" "$2" || return 1
	member_score=$(/bin/busybox cat "/proc/$1/oom_score_adj") || return 1
	if set_oom_score "$1" "$3" && verify_membership "$1" "$2"; then
		return 0
	fi
	set_oom_score "$1" "$member_score"
	return 1
}

# network_helpers <app>, after verify_app: the verified container's conmon, by
# the PID podman recorded, and its pasta, any other process of the launcher
# cgroup with an open file that is the container's network namespace (pasta
# keeps it open for its lifetime), both in the launcher cgroup. A tenant's
# pasta gets the helper's low OOM score, and its engine and conmon the running
# App's: the restart policy relaunches an engine that exits from under conmon,
# and the relaunch inherits conmon's floor, the lowest score it may set itself.
# Without its pasta the App runs but its loopback port is gone.
network_helpers() {
	helper_procs=$app_cgroup/.launcher/cgroup.procs
	helper_pids=$(/bin/busybox cat "$helper_procs") || return 1
	# pasta opened the namespace by its bind-mounted path, so the files are
	# compared by device and inode, not by link text.
	helper_netns=$(/bin/busybox stat -L -c '%d:%i' \
		"/proc/$container_pid/ns/net") || return 1
	case $helper_netns in [0-9]*:[0-9]*) ;; *) return 1 ;; esac
	helper_conmon=
	helper_pasta=
	# Intentional splitting: cgroup.procs holds one decimal PID per line.
	for helper_pid in $helper_pids; do
		if [ "$helper_pid" = "$conmon_pid" ]; then
			helper_conmon=$helper_pid
			continue
		fi
		# A descriptor closed after the glob fails its own stat; the match
		# decides.
		if /bin/busybox stat -L -c '%d:%i' "/proc/$helper_pid/fd/"* 2>/dev/null |
			/bin/busybox grep -Fqx "$helper_netns"
		then
			helper_pasta="$helper_pasta $helper_pid"
		fi
	done
	[ -n "$helper_conmon" ] && [ -n "$helper_pasta" ] || return 1
	tenant "$1" || return 0
	# A helper gone by its write is a lost helper.
	score_member "$helper_conmon" "$(cgroup_of "$1")/.launcher" \
		"$AJO_APP_OOM_SCORE_ADJ" || return 1
	for helper_pid in $helper_pasta; do
		score_member "$helper_pid" "$(cgroup_of "$1")/.launcher" \
			"$AJO_HELPER_OOM_SCORE_ADJ" || return 1
	done
	score_member "$container_pid" \
		"$(cgroup_of "$1")/libpod-$container_id" "$AJO_APP_OOM_SCORE_ADJ"
}

stop_app() {
	stop_app_name=$1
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

verb=${1:?usage: app-boundary initialize | floor deploy|backup|import | prepare <app> <launcher-pid> | verify <app> | import|backup <worker-pid> | import-finish|backup-finish <supervisor-pid>}
case $verb in
	initialize)
		[ "$#" -eq 1 ] || exit 1
		enable_controllers || {
			printf '[ajo] [error] app-boundary: cgroup controllers are unavailable\n' >&2
			exit 1
		}
		set_ceiling || {
			printf '[ajo] [error] app-boundary: the tenant memory ceiling is unavailable\n' >&2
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
		if [ "$#" -ne 3 ] || ! app_name "$2"; then
			printf '[ajo] [error] app-boundary: invalid App preparation request\n' >&2
			exit 1
		fi
		if ! prepare_app "$2" "$3"; then
			printf '[ajo] [error] app-boundary: preparation did not land for %s\n' \
				"$2" >&2
			exit 1
		fi
		;;
	import | backup)
		[ "$#" -eq 2 ] || exit 1
		prepare_worker "$1" "$2" || {
			printf '[ajo] [error] app-boundary: %s preparation failed\n' "$1" >&2
			exit 1
		}
		;;
	import-finish | backup-finish)
		[ "$#" -eq 2 ] || exit 1
		finish_worker "${1%-finish}" "$2" || {
			printf '[ajo] [error] app-boundary: %s cleanup failed\n' "${1%-finish}" >&2
			exit 1
		}
		;;
	verify)
		if [ "$#" -ne 2 ] || ! app_name "$2"; then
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
		# Contained but unreachable: status 2 leaves the App running for its
		# caller to restart (contain-apps) or remove (app-launch).
		if ! network_helpers "$2"; then
			printf '[ajo] [error] app-boundary: %s lost its network helper\n' \
				"$2" >&2
			exit 2
		fi
		;;
	*)
		printf '[ajo] [error] app-boundary: unknown verb\n' >&2
		exit 1
		;;
esac
