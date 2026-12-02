#!/bin/sh
# Concrete, offline HostImage builder for the active DigitalOcean profile.
# image.sh supplies the build context and src/lib.sh; sourcing this module
# does not run it.
# shellcheck disable=SC2154
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

IMAGE_SIZE_BYTES=2147483648
# The host-operation protocol (requests, receipts, journals) this image
# provides. Raise it when a change needs an admin built for the new protocol.
HOST_CONTRACT=1
BUSYBOX=/bin/busybox

work_dir=
work_identity=
stage_dir=
stage_identity=
mount_dir=
cache_mount_dir=
cache_mounted=
root_mounted=
proc_mounted=
disk_dev=
nbd_pid=
pending_signal=

# Directories the image adds or normalizes: guest path, mode, owner. Parents
# precede children; a missing parent is created root owned 0755.
guest_directories='
/ 0755 0:0
/etc 0755 0:0
/etc/apk 0755 0:0
/etc/apk/keys 0755 0:0
/etc/ssh 0755 0:0
/etc/init.d 0755 0:0
/etc/conf.d 0755 0:0
/etc/local.d 0755 0:0
/etc/runlevels 0755 0:0
/etc/doas.d 0755 0:0
/etc/iptables 0755 0:0
# The ACME account key is the one thing renewal cannot regenerate.
/etc/acme 0700 0:0
# acme-client writes the certificate and sets its key mode; nginx traverses.
/etc/ssl/ajo 0755 0:0
# A preview guard carries that preview secret.
/etc/nginx/ajo-guards 0700 0:0
# Port 80 redirects to HTTPS, one per name while its TLS block exists.
/etc/nginx/ajo-https 0755 0:0
/usr 0755 0:0
/usr/local 0755 0:0
/usr/local/libexec 0755 0:0
/usr/local/libexec/ajo 0755 0:0
/var 0755 0:0
/var/lib 0755 0:0
# The ACME webroot nginx serves challenges from as an unprivileged worker.
/var/www 0755 0:0
/var/www/acme 0755 0:0
/home 0755 0:0
/home/ajo-ops 0700 1000:1000
/home/ajo-ops/.ssh 0700 1000:1000
/root 0700 0:0
# What the host publishes: public modes, mounted read-only into every App.
# The operator writes the collections podman state and deployment feed.
/var/lib/ajo-state 0755 0:0
/var/lib/ajo-state/apps 0755 1000:1000
/var/lib/ajo-state/images 0755 1000:1000
/var/lib/ajo-state/data 0755 1000:1000
/var/lib/ajo-state/ports 0755 1000:1000
/var/lib/ajo-state/bkp 0755 1000:1000
/var/lib/ajo-state/security 0755 0:0
/var/lib/ajo-state/storage 0755 0:0
/var/lib/ajo-state/contain 0755 0:0
/var/lib/ajo-state/backup 0755 0:0
/var/lib/ajo-state/previews 0755 0:0
/var/lib/ajo-state/certs 0755 0:0
/var/lib/ajo-state/domains 0755 0:0
# What the Apps own: each leaf is created at deploy time inside the operator
# user namespace. Logs are what conmon writes from App stdout.
/var/lib/ajo-data 0755 1000:1000
/var/lib/ajo-logs 0755 1000:1000
# Copies of App data, secrets and backup credentials stay operator private.
/var/lib/ajo-backups 0700 1000:1000
/var/lib/ajo-env 0700 1000:1000
/var/lib/ajo-bkp 0700 1000:1000
/var/lib/ajo-deploy 0700 1000:1000
# Domain ownership never enters an App mount.
/var/lib/ajo-domains 0700 0:0
/var/lib/ajo-origins 0755 0:0
# Private operations state. The receipts and view leaves are readable
# through the explicit admin mount while their parents stay private; journals
# and the import workspace never enter that mount, and only the request leaf
# is writable through --ops.
/var/lib/ajo-ops 0700 1000:1000
/var/lib/ajo-ops/results 0755 1000:1000
/var/lib/ajo-ops/deploy 0700 1000:1000
/var/lib/ajo-ops/deploy/journals 0700 1000:1000
/var/lib/ajo-ops/deploy/env 0700 1000:1000
/var/lib/ajo-ops/config 0700 1000:1000
/var/lib/ajo-ops/config/private 0700 1000:1000
/var/lib/ajo-ops/config/requests 0700 1000:1000
/var/lib/ajo-ops/config/views 0755 1000:1000
'

# Every file in src/guest and where it is installed: source, guest path, mode,
# owner.
guest_sources='
lib.sh /usr/local/libexec/ajo/lib.sh 0644 0:0
first-boot.sh /usr/local/libexec/ajo/first-boot 0755 0:0
first-boot-service.sh /etc/init.d/ajo-first-boot 0755 0:0
ops-agent-service.sh /etc/init.d/ajo-ops-agent 0755 0:0
shared-root.sh /etc/local.d/mount-rshared.start 0755 0:0
# local.d runs these in lexical order: the runroot is cleared before Apps
# restart from their recorded restart policy, and the shipped admin is
# installed last when none exists.
podman-run.sh /etc/local.d/podman-run.start 0755 0:0
restart-apps.sh /etc/local.d/restart-apps.start 0755 0:0
admin-install.sh /etc/local.d/setup-admin.start 0755 0:0
resource-limits.conf /etc/ajo-resource-limits.conf 0644 0:0
projections.sh /usr/local/libexec/ajo/projections 0755 0:0
port.sh /usr/local/libexec/ajo/port 0755 0:0
security-check.sh /usr/local/libexec/ajo/security-check 0755 0:0
security-update.sh /usr/local/libexec/ajo/security-update 0755 0:0
app-boundary.sh /usr/local/libexec/ajo/app-boundary 0755 0:0
contain-apps.sh /usr/local/libexec/ajo/contain-apps 0755 0:0
backup-apps.sh /usr/local/libexec/ajo/backup-apps 0755 0:0
app-restore.sh /usr/local/libexec/ajo/app-restore 0755 0:0
preview-sweep.sh /usr/local/libexec/ajo/preview-sweep 0755 0:0
app-vhost.sh /usr/local/libexec/ajo/app-vhost 0755 0:0
app-launch.sh /usr/local/libexec/ajo/app-launch 0755 0:0
backup-connect.sh /usr/local/libexec/ajo/backup-connect 0755 0:0
backup-kit.sh /usr/local/libexec/ajo/backup-kit 0755 0:0
ops-agent.sh /usr/local/libexec/ajo/ops-agent 0755 0:0
app-deploy.sh /usr/local/libexec/ajo/app-deploy 0755 0:0
app-import.sh /usr/local/libexec/ajo/app-import 0755 0:0
app-domain.sh /usr/local/libexec/ajo/app-domain 0755 0:0
domain.sh /usr/local/libexec/ajo/domain 0755 0:0
app-env.sh /usr/local/libexec/ajo/app-env 0755 0:0
renew-cert.sh /usr/local/libexec/ajo/renew-cert 0755 0:0
first-cert.sh /usr/local/libexec/ajo/first-cert 0755 0:0
'

# ajo-ops has no password, so a password rule could never apply.
doas_policy='# ajo-ops has no password by design; a password rule cannot work, and baking one is forbidden.
permit nopass ajo-ops as root'

handle_signal() {
	signal_status=$1
	if [ "${nbd_pid:-}" = pending ]; then
		pending_signal=$signal_status
		return 0
	fi
	exit "$signal_status"
}

path_identity() {
	stat -c '%d:%i:%u:%a:%F' -- "$1" 2>/dev/null
}

remove_owned_directory() {
	owned_path=$1
	owned_identity=$2
	owned_prefix=$3
	case $owned_path in
		"$owned_prefix"??????) ;;
		*)
			error "refusing to remove unexpected directory: $owned_path"
			return 1
			;;
	esac
	[ -e "$owned_path" ] || [ -L "$owned_path" ] || return 0
	[ "$(path_identity "$owned_path")" = "$owned_identity" ] || {
		error "owned directory identity changed: $owned_path"
		return 1
	}
	if awk -v root="$owned_path" '
		$5 == root || index($5, root "/") == 1 { found = 1 }
		END { exit found ? 0 : 1 }
	' /proc/self/mountinfo
	then
		error "owned directory still contains a mount: $owned_path"
		return 1
	fi
	rm -rf -- "$owned_path" || {
		error "cannot remove owned directory: $owned_path"
		return 1
	}
}

read_process_tgid() {
	process_pid=$1
	case $process_pid in
		''|*[!0-9]*|0) return 1 ;;
	esac
	awk '
		$1 == "Tgid:" && $2 ~ /^[1-9][0-9]*$/ {
			print $2
			found = 1
		}
		END { exit found ? 0 : 1 }
	' "/proc/$process_pid/status" 2>/dev/null
}

read_nbd_pid() {
	nbd_sysfs=/sys/class/block/${disk_dev##*/}
	[ -r "$nbd_sysfs/pid" ] || return 1
	IFS= read -r observed_thread < "$nbd_sysfs/pid" || return 1
	read_process_tgid "$observed_thread"
}

read_nbd_size() {
	blockdev --getsize64 "$disk_dev" 2>/dev/null
}

wait_for_owned_nbd() {
	attempt=0
	while [ "$attempt" -lt 100 ]; do
		observed_pid=$(read_nbd_pid 2>/dev/null || :)
		observed_size=$(read_nbd_size 2>/dev/null || :)
		if [ "$observed_pid" = "$nbd_pid" ] &&
			[ "$observed_size" = "$IMAGE_SIZE_BYTES" ]
		then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 0.1
	done
	return 1
}

wait_for_released_nbd() {
	attempt=0
	while [ "$attempt" -lt 100 ]; do
		observed_pid=$(read_nbd_pid 2>/dev/null || :)
		observed_size=$(read_nbd_size 2>/dev/null || :)
		if [ -z "$observed_pid" ] && [ "$observed_size" = 0 ]; then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 0.1
	done
	return 1
}

disconnect_nbd() {
	[ -n "$disk_dev" ] || return 0
	owned_nbd_pid=$nbd_pid
	observed_pid=$(read_nbd_pid 2>/dev/null || :)
	observed_size=$(read_nbd_size 2>/dev/null || :)
	if [ -z "$observed_pid" ] && [ "$observed_size" = 0 ]; then
		wait "$owned_nbd_pid" 2>/dev/null || :
		disk_dev=
		nbd_pid=
		return 0
	fi
	[ "$observed_pid" = "$nbd_pid" ] || {
		error "refusing to disconnect NBD with changed ownership: $disk_dev"
		return 1
	}
	timeout -s KILL 10 qemu-nbd --disconnect "$disk_dev" >/dev/null ||
		return 1
	wait_for_released_nbd || return 1
	wait "$owned_nbd_pid" 2>/dev/null || :
	disk_dev=
	nbd_pid=
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	cd /
	# Unmount innermost first; the device and workspace go only once nothing
	# is mounted from them.
	retained=
	for mounted in "$proc_mounted" "$root_mounted" "$cache_mounted"; do
		[ -n "$mounted" ] || continue
		umount "$mounted" || {
			error "cannot unmount owned path: $mounted"
			retained=true
		}
	done
	if [ -n "$retained" ]; then
		[ -z "$disk_dev" ] ||
			error "retaining owned NBD because a mount remains: $disk_dev"
	elif ! disconnect_nbd; then
		error 'cannot release the owned NBD device'
		retained=true
	fi
	if [ -n "$stage_dir" ] && ! remove_owned_directory \
		"$stage_dir" "$stage_identity" "$output_parent/.hostimage."
	then
		retained=true
	fi
	if [ -n "$work_dir" ]; then
		if [ -n "$retained" ]; then
			error "retaining owned image workspace: $work_dir"
		elif ! remove_owned_directory \
			"$work_dir" "$work_identity" /tmp/ajo-image.
		then
			retained=true
		fi
	fi
	[ -z "$retained" ] || [ "$cleanup_status" -ne 0 ] || cleanup_status=1
	exit "$cleanup_status"
}

trap_cleanup() {
	trap cleanup EXIT
	trap 'handle_signal 129' HUP
	trap 'handle_signal 130' INT
	trap 'handle_signal 143' TERM
}

# Run phase: what the invocation needs before entering the namespaces.
check_invocation() {
	# Staging and cleanup match this path as a literal prefix.
	case $output_parent in
		/|*[!A-Za-z0-9_./-]*) die "image output directory is unsupported: $output_parent" ;;
	esac
	[ "$(id -u)" -eq 0 ] || die 'the HostImage build requires root'
	# shellcheck disable=SC2086
	require $builder_tools
	tar --version 2>/dev/null | grep -Fq 'GNU tar' ||
		die 'GNU tar is required for reproducible image inspection'
	"$BUSYBOX" touch --help 2>&1 | grep -Fq "Don't follow links" ||
		die "BusyBox touch with -h is required at $BUSYBOX"
	[ -r /sys/module/nbd/parameters/max_part ] ||
		die 'NBD support must be provisioned before the build'
	IFS= read -r nbd_max_part < /sys/module/nbd/parameters/max_part ||
		die 'cannot inspect NBD partition support'
	case $nbd_max_part in
		''|*[!0-9]*|0) die 'NBD max_part must be configured before the build' ;;
	esac
}

# Both phases run from the source build.sh captured into this workspace.
open_workspace() {
	work_dir=${AJO_WORK_DIR:-}
	case $work_dir in
		/tmp/ajo-image.??????) ;;
		*) die 'private image workspace path is invalid' ;;
	esac
	[ "$repo_root" = "$work_dir/source" ] ||
		die 'image phases must run from the captured source'
	work_identity=$(path_identity "$work_dir") ||
		die 'private image workspace is unavailable'
}

# The builder identity binds commit, tree and builder inputs.
identify_builder() {
	builder_packages=$(apk_packages /lib/apk/db/installed) ||
		die 'cannot parse builder APK inventory'
	builder_packages_sha256=$(printf '%s\n' "$builder_packages" | sha256sum) ||
		die 'cannot hash builder APK inventory'
	builder_packages_sha256=${builder_packages_sha256%% *}

	# Each tool is a root-owned system binary nobody else can rewrite.
	builder_toolchain=$(
		for tool_name in $builder_tools; do
			tool_path=$(command -v "$tool_name") || exit 1
			tool_resolved=$(readlink -f "$tool_path") || exit 1
			for tool_location in "$tool_path" "$tool_resolved"; do
				case $tool_location in
					/bin/*|/sbin/*|/usr/bin/*|/usr/sbin/*) ;;
					*) exit 1 ;;
				esac
			done
			tool_state=$(stat -c '%u %a' "$tool_resolved") || exit 1
			case $tool_state in
				'0 '*[2367]? | '0 '*[2367]) exit 1 ;;
				'0 '*) ;;
				*) exit 1 ;;
			esac
			[ -f "$tool_resolved" ] && [ -x "$tool_resolved" ] || exit 1
			tool_sha256=$(sha256_file "$tool_resolved") || exit 1
			printf '%s\t%s\t%s\t%s\n' "$tool_name" "$tool_path" \
				"$tool_resolved" "$tool_sha256"
		done
	) || die 'cannot identify trusted builder toolchain'
	builder_toolchain_sha256=$(printf '%s\n' "$builder_toolchain" | sha256sum) ||
		die 'cannot hash builder toolchain inventory'
	builder_toolchain_sha256=${builder_toolchain_sha256%% *}

	builder_mke2fs_config=$(
		cat <<'EOF'
[defaults]
	base_features = sparse_super,large_file,filetype,resize_inode,dir_index,ext_attr
	default_mntopts = acl,user_xattr
	enable_periodic_fsck = 0
	blocksize = 4096
	inode_size = 256
	inode_ratio = 16384

[fs_types]
	ext4 = {
		features = has_journal,extent,huge_file,flex_bg,metadata_csum,metadata_csum_seed,64bit,dir_nlink,extra_isize,orphan_file
	}
EOF
	)
	builder_mke2fs_config_sha256=$(printf '%s\n' "$builder_mke2fs_config" | sha256sum) ||
		die 'cannot hash the sealed mke2fs configuration'
	builder_mke2fs_config_sha256=${builder_mke2fs_config_sha256%% *}

	builder_kernel_release=$(uname -r) || die 'cannot identify builder kernel'

	build_identity=$(
		printf 'ajo.hostimage.build/v5\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$source_commit" \
			"$source_tree" \
			"$source_date_epoch" \
			"$admin_sha256" \
			"$builder_packages_sha256" \
			"$builder_toolchain_sha256" \
			"$builder_mke2fs_config_sha256" \
			"$builder_kernel_release" |
			sha256sum
	) || die 'cannot derive build identity'
	build_identity=${build_identity%% *}
	release_tag=hostimage-$(printf '%.16s' "$build_identity")
	release_dir=$output_parent/$release_tag
}

uuid_from_label() {
	uuid_digest=$(printf '%s:%s\n' "$1" "$build_identity" | sha256sum) ||
		die 'cannot derive deterministic UUID'
	printf '%s\n' "$uuid_digest" | awk '{
		print substr($1, 1, 8) "-" substr($1, 9, 4) "-" substr($1, 13, 4) "-" \
			substr($1, 17, 4) "-" substr($1, 21, 12)
	}'
}

prepare_private_cache() {
	case $input_cache in
		/*) ;;
		*) die 'input cache must be absolute' ;;
	esac
	[ -d "$input_cache" ] && [ ! -L "$input_cache" ] &&
		[ "$(CDPATH='' cd -- "$input_cache" && pwd -P)" = "$input_cache" ] ||
		die 'input cache must be a canonical directory'
	cache_mount_dir=$work_dir/cache
	mkdir -m 0700 "$cache_mount_dir" ||
		die 'cannot create the input cache mount point'
	mount --bind "$input_cache" "$cache_mount_dir" ||
		die 'cannot bind the sealed input cache'
	cache_mounted=$cache_mount_dir
	mount -o remount,bind,ro "$cache_mount_dir" ||
		die 'cannot make the sealed input cache read-only'
}

connect_image() {
	image_path=$work_dir/image.raw
	qemu-img create -q -f raw "$image_path" "$IMAGE_SIZE_BYTES" ||
		die 'cannot create the private raw image'

	for candidate in /dev/nbd[0-9]*; do
		[ -b "$candidate" ] || continue
		candidate_size=$(blockdev --getsize64 "$candidate" 2>/dev/null || :)
		[ "$candidate_size" = 0 ] || continue
		candidate_name=${candidate##*/}
		[ ! -r "/sys/class/block/$candidate_name/pid" ] || continue
		claim_log=$work_dir/qemu-nbd.log
		pid_file=$work_dir/qemu-nbd.pid
		: > "$claim_log"
		rm -f -- "$pid_file"
		disk_dev=$candidate
		nbd_pid=pending
		if timeout -s KILL 10 qemu-nbd \
			--fork \
			--pid-file="$pid_file" \
			--connect="$candidate" \
			--format=raw \
			--cache=writeback \
			"$image_path" > "$claim_log" 2>&1
		then
			claim_status=0
		else
			claim_status=$?
		fi

		candidate_pid=
		if [ -f "$pid_file" ]; then
			IFS= read -r candidate_pid < "$pid_file" || candidate_pid=
			candidate_pid=$(read_process_tgid "$candidate_pid" \
				2>/dev/null || :)
		fi
		if [ -z "$candidate_pid" ] && [ "$claim_status" -eq 0 ]; then
			candidate_pid=$(read_nbd_pid 2>/dev/null || :)
		fi
		nbd_pid=$candidate_pid
		if [ -n "$pending_signal" ]; then
			exit "$pending_signal"
		fi
		if [ -n "$candidate_pid" ] && wait_for_owned_nbd; then
			rm -f -- "$claim_log" "$pid_file"
			log "using owned NBD device: $disk_dev"
			return 0
		fi

		observed_pid=$(read_nbd_pid 2>/dev/null || :)
		if [ -n "$nbd_pid" ] && [ "$observed_pid" = "$nbd_pid" ]; then
			disconnect_nbd ||
				die "cannot release failed NBD claim: $candidate"
		elif [ -n "$observed_pid" ] ||
			[ "$(read_nbd_size 2>/dev/null || :)" != 0 ]
		then
			nbd_pid=unidentified
			die "ambiguous NBD claim retained for inspection: $candidate"
		else
			disk_dev=
			nbd_pid=
		fi
	done
	die 'no available NBD device could be claimed'
}

wait_for_partition() {
	partition_path=$1
	partition_name=${partition_path##*/}
	partition_sysfs=/sys/class/block/$partition_name
	attempt=0
	stable_count=0
	last_partition_identity=
	while [ "$attempt" -lt 100 ]; do
		if [ -b "$partition_path" ] &&
			[ -r "$partition_sysfs/dev" ] &&
			[ -r "$partition_sysfs/partition" ] &&
			[ "$(cat "$partition_sysfs/partition" 2>/dev/null)" = 1 ]
		then
			partition_size=$(blockdev --getsize64 "$partition_path" \
				2>/dev/null || :)
			partition_major_hex=$(stat -c '%t' "$partition_path" \
				2>/dev/null || :)
			partition_minor_hex=$(stat -c '%T' "$partition_path" \
				2>/dev/null || :)
			case \
				$partition_size:$partition_major_hex:$partition_minor_hex
			in
				:*|*:|*::*|*[!0-9a-f:]*|0:*)
					partition_identity=
					;;
				*)
					partition_kernel_dev=$(cat "$partition_sysfs/dev" \
						2>/dev/null || :)
					partition_identity=$partition_size:$((0x$partition_major_hex)):$((0x$partition_minor_hex))
					[ "${partition_identity#*:}" = \
						"$partition_kernel_dev" ] ||
						partition_identity=
					;;
			esac
			if [ -n "$partition_identity" ] &&
				[ "$partition_identity" = "$last_partition_identity" ]
			then
				stable_count=$((stable_count + 1))
				[ "$stable_count" -ge 3 ] && return 0
			else
				last_partition_identity=$partition_identity
				stable_count=1
			fi
		else
			stable_count=0
			last_partition_identity=
		fi
		attempt=$((attempt + 1))
		sleep 0.1
	done
	return 1
}

partition_image() {
	disk_uuid=$(uuid_from_label disk)
	partition_uuid=$(uuid_from_label partition)
	root_uuid=$(uuid_from_label rootfs)
	printf '%s\n' \
		'label: gpt' \
		"label-id: $disk_uuid" \
		'unit: sectors' \
		"name=root,type=L,uuid=$partition_uuid,attrs=LegacyBIOSBootable" |
		sfdisk --lock=yes --wipe=always --wipe-partitions=always \
			"$disk_dev" >/dev/null ||
		die 'cannot create the deterministic GPT'
	partx_log=$work_dir/partx.log
	if partx -a "$disk_dev" > "$partx_log" 2>&1; then
		partx_status=0
	else
		partx_status=$?
	fi
	root_dev=${disk_dev}p1
	wait_for_partition "$root_dev" ||
		die_with_log "root partition did not become ready (partx status $partx_status)" "$partx_log"
	rm -f -- "$partx_log"
}

# Walk a guest path below the mounted root, creating missing parents root
# owned 0755. A symlink anywhere on the way is refused, so no install can be
# redirected outside the image.
guest_parents() {
	parent_path=$mount_dir
	parent_rest=${1#/}
	while [ "$parent_rest" != "${parent_rest#*/}" ]; do
		parent_path=$parent_path/${parent_rest%%/*}
		parent_rest=${parent_rest#*/}
		[ ! -L "$parent_path" ] || die "guest path crosses a symlink: $1"
		[ -d "$parent_path" ] || mkdir -m 0755 "$parent_path" ||
			die "cannot create guest directory: ${parent_path#"$mount_dir"}"
	done
}

guest_dir() {
	guest_parents "$1"
	dir_target=$mount_dir$1
	[ ! -L "$dir_target" ] || die "guest directory is a symlink: $1"
	[ -d "$dir_target" ] || mkdir "$dir_target" ||
		die "cannot create guest directory: $1"
	{ chown "$3" "$dir_target" && chmod "$2" "$dir_target"; } ||
		die "cannot set guest directory ownership or mode: $1"
}

# Replace a guest file with stdin at an exact mode and owner.
guest_file() {
	guest_parents "$1"
	file_target=$mount_dir$1
	[ ! -L "$file_target" ] && [ ! -d "$file_target" ] ||
		die "guest file path is a symlink or directory: $1"
	{
		rm -f -- "$file_target" &&
			cat > "$file_target" &&
			chown "$3" "$file_target" &&
			chmod "$2" "$file_target"
	} || die "cannot install guest file: $1"
}

# Rewrite a shipped guest file in place with a command's output given that
# file, keeping its owner and mode.
guest_edit() {
	edit_path=$1
	shift
	guest_parents "$edit_path"
	edit_target=$mount_dir$edit_path
	[ -f "$edit_target" ] && [ ! -L "$edit_target" ] ||
		die "guest file is unavailable: $edit_path"
	{
		"$@" "$edit_target" > "$work_dir/guest-edit" &&
			cat "$work_dir/guest-edit" > "$edit_target"
	} || die "cannot edit guest file: $edit_path"
}

install_guest() {
	while read -r dir_path dir_mode dir_owner; do
		case $dir_path in ''|'#'*) continue ;; esac
		guest_dir "$dir_path" "$dir_mode" "$dir_owner"
	done <<EOF
$guest_directories
EOF
	while read -r file_source file_path file_mode file_owner; do
		case $file_source in ''|'#'*) continue ;; esac
		guest_file "$file_path" "$file_mode" "$file_owner" \
			< "$repo_root/src/guest/$file_source" ||
			die "cannot read guest source: $file_source"
	done <<EOF
$guest_sources
EOF
}

write_guest_config() {
	# One subordinate range for rootless podman, the same for users and groups.
	for id_map in /etc/subuid /etc/subgid; do
		guest_file "$id_map" 0644 0:0 <<'EOF'
ajo-ops:100000:65536
EOF
	done
	# Rootless pasta requires /dev/net/tun. xt_owner backs the owner match that
	# keeps tenants off IMDS: the seal fails closed, so it is loaded at boot.
	guest_file /etc/modules 0644 0:0 <<'EOF'
tun
xt_owner
EOF
	guest_file /etc/network/interfaces 0644 0:0 <<'EOF'
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF
	guest_file /etc/hostname 0644 0:0 <<'EOF'
ajo-server
EOF
	guest_file /etc/fstab 0644 0:0 <<'EOF'
LABEL=root	/		ext4	relatime,prjquota	0 1
EOF
	# The image ships an empty ruleset: first boot reads IMDS and then seals
	# the route for the operator UID itself.
	guest_file /etc/iptables/rules-save 0644 0:0 <<'EOF'
*filter
:INPUT ACCEPT [0:0]
:FORWARD ACCEPT [0:0]
:OUTPUT ACCEPT [0:0]
COMMIT
EOF
	# TLS validation and renewal need an accurate clock.
	guest_file /etc/conf.d/ntpd 0644 0:0 <<'EOF'
NTPD_OPTS="-N -p pool.ntp.org"
EOF
	# sshd and nginx start only after first boot rendered their configuration.
	guest_file /etc/conf.d/sshd 0644 0:0 <<'EOF'
sshd_disable_keygen=yes
rc_need="ajo-first-boot"
EOF
	guest_file /etc/conf.d/nginx 0644 0:0 <<'EOF'
rc_need="ajo-first-boot"
EOF
	# One per-address ceiling shared by the admin and every tenant vhost, so
	# another hostname cannot bypass it.
	# shellcheck disable=SC2016
	guest_file /etc/nginx/http.d/01-connection-limits.conf 0644 0:0 <<'EOF'
limit_conn_zone $binary_remote_addr zone=ajo_per_ip:1m;
limit_conn_status 429;
EOF
	# Unknown hosts and direct-IP requests select no App: HTTP gets no
	# response and TLS is refused before certificate selection. The vhost that
	# accepts belongs to first boot, which learns the name from metadata.
	guest_file /etc/nginx/http.d/00-default.conf 0644 0:0 <<'EOF'
# Baked by the image builder. First boot adds the vhost that accepts;
# this one is what everything else gets.
server {
	listen 80 default_server;
	listen [::]:80 default_server;
	server_name _;
	return 444;
}

server {
	listen 443 ssl default_server;
	listen [::]:443 ssl default_server;
	server_name _;
	ssl_reject_handshake on;
}
EOF
	guest_file /etc/crontabs/ajo-ops 0600 0:0 <<'EOF'
# BusyBox crond runs this file as ajo-ops: the projections must see
# the operator rootless podman state, which root cannot.
* * * * * /usr/local/libexec/ajo/projections apps images
*/5 * * * * /usr/local/libexec/ajo/projections data
EOF
	# alpine-baselayout's root crontab already runs /etc/periodic/15min and
	# /etc/periodic/daily.
	guest_file /etc/periodic/15min/ajo-renew-cert 0755 0:0 <<'EOF'
#!/bin/sh
# Every 15 minutes. A current name costs nothing: acme-client decides from
# the local certificate. A name without one is requested once it reaches this
# host, and failures retry with a doubling backoff. Output goes to syslog.
renew_output=$(/usr/local/libexec/ajo/renew-cert 2>&1)
renew_status=$?
[ -z "$renew_output" ] || printf '%s\n' "$renew_output" | /bin/busybox logger -t renew-cert
exit "$renew_status"
EOF
	guest_file /etc/periodic/daily/ajo-security-check 0755 0:0 <<'EOF'
#!/bin/sh
# Daily. Publishes the security projection; the admin alerts on its
# findings, and on this file aging -- a run that never happened.
exec /usr/local/libexec/ajo/security-check
EOF
	guest_file /etc/periodic/daily/ajo-preview-sweep 0755 0:0 <<'EOF'
#!/bin/sh
# Daily. Retires expired previews whole and publishes what survives.
exec /usr/local/libexec/ajo/preview-sweep
EOF
	guest_file /etc/doas.conf 0400 0:0 <<EOF
$doas_policy
EOF
}

# Edits of shipped configuration; everything else they hold stays.
# shellcheck disable=SC2016
edit_guest_config() {
	guest_edit /etc/rc.conf awk '
		{
			candidate = $0
			sub(/^[[:space:]]*/, "", candidate)
			if (candidate !~ /^rc_cgroup_mode[[:space:]]*=/)
				print
		}
		END { print "rc_cgroup_mode=\"unified\"" }
	'
	guest_edit /etc/securetty awk '
		$0 != "ttyS0" { print }
		END { print "ttyS0" }
	'
	guest_edit /etc/inittab awk '
		$0 !~ /^[[:space:]]*ttyS0:/ { print }
		END { print "ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100" }
	'
	# sshd uses the first matching directive, so each managed one replaces
	# every shipped or commented occurrence and is written before any Match
	# block. Passwords stay disabled because ajo-ops has a "*" shadow field on
	# the non-PAM server. Forwarding is local only, to the loopback port of the
	# admin tunnel.
	sshd_directives='PermitRootLogin no'
	sshd_directives="$sshd_directives\\nPasswordAuthentication no"
	sshd_directives="$sshd_directives\\nKbdInteractiveAuthentication no"
	sshd_directives="$sshd_directives\\nChallengeResponseAuthentication no"
	sshd_directives="$sshd_directives\\nHostKey /etc/ssh/ssh_host_ed25519_key"
	sshd_directives="$sshd_directives\\nAllowTcpForwarding local"
	sshd_directives="$sshd_directives\\nPermitOpen 127.0.0.1:8080"
	guest_edit /etc/ssh/sshd_config awk -v directives="$sshd_directives" '
		BEGIN {
			count = split(directives, lines, "\n")
			for (line = 1; line <= count; line++) {
				split(lines[line], words, " ")
				managed[tolower(words[1])] = 1
			}
			print directives
		}
		{
			candidate = $0
			sub(/^[[:space:]]*/, "", candidate)
			sub(/^#[[:space:]]*/, "", candidate)
			split(candidate, fields, /[[:space:]]+/)
			if (!(tolower(fields[1]) in managed))
				print
		}
	'
	# Alpine's nginx.conf keeps its skeleton; one worker counts client and
	# upstream sockets against 1024 connections, and 2048 descriptors leave
	# room for logs, listeners and reload overlap.
	guest_edit /etc/nginx/nginx.conf awk '
		/^[[:space:]]*worker_rlimit_nofile[[:space:]]/ { invalid = 1 }
		/^[[:space:]]*worker_connections[[:space:]]+[0-9]+;[[:space:]]*$/ {
			print "\tworker_connections 1024;"
			found++
			next
		}
		{ print }
		END {
			if (invalid || found != 1)
				exit 1
			print "worker_rlimit_nofile 2048;"
		}
	'
	# nginx's post-install catch-all also declares `listen 80 default_server`;
	# two of those stop nginx, and a stray server block could outrank the
	# default deny.
	rm -f -- "$mount_dir/etc/nginx/http.d/default.conf" ||
		die 'cannot remove the shipped guest nginx catch-all'
	ingress_stray=$(find "$mount_dir/etc/nginx/http.d" -mindepth 1 -maxdepth 1 \
		! -name 00-default.conf ! -name 01-connection-limits.conf -print) ||
		die 'cannot inspect guest nginx site directory'
	[ -z "$ingress_stray" ] ||
		die 'guest nginx site directory holds an unaccounted file'
	# Containment every minute and backups daily run as root.
	guest_edit /etc/crontabs/root awk '
		{ print }
		END {
			print "# ajo: the containment sweep -- see /usr/local/libexec/ajo/contain-apps"
			print "* * * * * /usr/local/libexec/ajo/contain-apps"
			print "# ajo: the host certificate once its name resolves here -- see /usr/local/libexec/ajo/first-cert"
			print "* * * * * /usr/local/libexec/ajo/first-cert"
			print "# ajo: the App data backup sweep -- see /usr/local/libexec/ajo/backup-apps"
			print "17 3 * * * /usr/local/libexec/ajo/backup-apps"
		}
	'

	{
		awk -F: '$1 == "ajo-ops" || $3 == "1000" { exit 1 }' \
			"$mount_dir/etc/passwd" "$mount_dir/etc/group" &&
			awk -F: '$1 == "ajo-ops" { exit 1 }' "$mount_dir/etc/shadow"
	} ||
		die 'guest ajo-ops name, UID or GID 1000 is already in use'
	guest_edit /etc/passwd awk '
		{ print }
		END { print "ajo-ops:x:1000:1000::/home/ajo-ops:/bin/ash" }
	'
	guest_edit /etc/group awk '{ print } END { print "ajo-ops:x:1000:" }'
	# "*", never "!": both deny password login, but "!" marks the account
	# locked and OpenSSH without PAM then refuses public keys too.
	guest_edit /etc/shadow awk '
		{
			sub(/^root:[^:]*:/, "root:!:")
			print
		}
		END { print "ajo-ops:*:::::::" }
	'
}

enable_services() {
	for runlevel in sysinit boot default shutdown; do
		guest_parents "/etc/runlevels/$runlevel"
		rm -rf -- "$mount_dir/etc/runlevels/$runlevel" ||
			die "cannot reset guest OpenRC runlevel: $runlevel"
		guest_dir "/etc/runlevels/$runlevel" 0755 0:0
	done
	for runlevel_service in \
		sysinit:devfs \
		sysinit:mdev \
		sysinit:cgroups \
		boot:modules \
		boot:sysctl \
		boot:bootmisc \
		boot:syslog \
		boot:hostname \
		boot:iptables \
		default:local \
		default:networking \
		default:ajo-first-boot \
		default:sshd \
		default:nginx \
		default:crond \
		default:ntpd \
		default:ajo-ops-agent \
		shutdown:killprocs \
		shutdown:mount-ro
	do
		runlevel=${runlevel_service%%:*}
		service=${runlevel_service#*:}
		[ -f "$mount_dir/etc/init.d/$service" ] &&
			[ -x "$mount_dir/etc/init.d/$service" ] ||
			die "required OpenRC service is missing: /etc/init.d/$service"
		ln -s "/etc/init.d/$service" \
			"$mount_dir/etc/runlevels/$runlevel/$service" ||
			die "cannot enable guest OpenRC service: $runlevel_service"
	done
}

configure_guest() {
	# build.sh copied the admin archive admin.sh prepared into this workspace
	# with its recorded SHA-256; the image takes only those bytes, and
	# admin-install deploys them at boot.
	[ "$(sha256_file "$work_dir/admin.oci")" = "$admin_sha256" ] ||
		die 'the admin archive does not match its recorded SHA-256'
	install_guest
	guest_file /usr/local/share/ajo/admin.oci 0644 0:0 < "$work_dir/admin.oci"
	# The host's release, which the operator reads over SSH.
	guest_file /usr/local/share/ajo/release.tsv 0644 0:0 <<EOF
release	$release_tag
host_contract	$HOST_CONTRACT
EOF
	write_guest_config
	edit_guest_config
	enable_services
}

guest_kernel_release() {
	guest_kernel_release_value=
	for guest_kernel_modules in "$mount_dir"/lib/modules/*; do
		[ -d "$guest_kernel_modules" ] && [ ! -L "$guest_kernel_modules" ] ||
			continue
		[ -z "$guest_kernel_release_value" ] ||
			die 'multiple guest kernel module trees are unsupported'
		guest_kernel_release_value=${guest_kernel_modules##*/}
	done
	[ -n "$guest_kernel_release_value" ] ||
		die 'guest kernel module tree is unavailable'
	printf '%s\n' "$guest_kernel_release_value"
}

# Print the project quota module path below the kernel module tree.
guest_quota_module() {
	guest_quota_module=
	for guest_quota_candidate in \
		"$mount_dir/lib/modules/$1/kernel/fs/quota/$2.ko" \
		"$mount_dir/lib/modules/$1/kernel/fs/quota/$2.ko.gz" \
		"$mount_dir/lib/modules/$1/kernel/fs/quota/$2.ko.xz" \
		"$mount_dir/lib/modules/$1/kernel/fs/quota/$2.ko.zst"
	do
		[ -f "$guest_quota_candidate" ] && [ ! -L "$guest_quota_candidate" ] ||
			continue
		[ -z "$guest_quota_module" ] ||
			die "guest kernel package provides multiple $2 modules"
		guest_quota_module=${guest_quota_candidate#"$mount_dir/lib/modules/$1/"}
	done
	[ -n "$guest_quota_module" ] ||
		die "guest kernel package omits required project quota module: $2"
	printf '%s\n' "$guest_quota_module"
}

configure_root_initramfs() {
	kernel_release=$(guest_kernel_release) || exit 1
	quota_tree=$(guest_quota_module "$kernel_release" quota_tree) || exit 1
	quota_v2=$(guest_quota_module "$kernel_release" quota_v2) || exit 1
	guest_file /etc/mkinitfs/features.d/ajo-root.modules 0644 0:0 <<EOF
$quota_tree
$quota_v2
EOF
	# Only the reviewed shipped feature list is extended.
	grep -Fqx \
		'features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio"' \
		"$mount_dir/etc/mkinitfs/mkinitfs.conf" ||
		die 'guest mkinitfs feature configuration is unexpected'
	guest_file /etc/mkinitfs/mkinitfs.conf 0644 0:0 <<'EOF'
features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio ajo-root"
EOF
	mkinitfs_log=$work_dir/mkinitfs.log
	if SOURCE_DATE_EPOCH=$source_date_epoch \
		chroot "$mount_dir" /sbin/mkinitfs "$kernel_release" \
			> "$mkinitfs_log" 2>&1
	then
		prefix_stream '[ajo] ' < "$mkinitfs_log"
	else
		die_with_log 'cannot regenerate guest initramfs with project quota support' \
			"$mkinitfs_log"
	fi
	rm -f -- "$mkinitfs_log"
}

install_bootloader() {
	kernel_file=
	for candidate in "$mount_dir"/boot/vmlinuz-*; do
		[ -f "$candidate" ] || continue
		[ -z "$kernel_file" ] || die 'multiple kernels are unsupported'
		kernel_file=${candidate##*/}
	done
	initrd_file=
	for candidate in "$mount_dir"/boot/initramfs-*; do
		[ -f "$candidate" ] || continue
		[ -z "$initrd_file" ] || die 'multiple initramfs files are unsupported'
		initrd_file=${candidate##*/}
	done
	[ -n "$kernel_file" ] && [ -n "$initrd_file" ] ||
		die 'kernel or initramfs is unavailable'
	# rootflags replaces the initramfs default mount options wholesale, so ro
	# must be restated: without it the root mounts read-write and the boot
	# fsck silently skips the only filesystem it exists to check.
	guest_file /boot/extlinux.conf 0644 0:0 <<EOF
SERIAL 0 115200
TIMEOUT 10
PROMPT 0
DEFAULT virt

LABEL virt
	MENU LABEL Linux virt
	LINUX $kernel_file
	INITRD $initrd_file
	APPEND root=LABEL=root rootflags=ro,prjquota console=ttyS0,115200 modules=quota_tree,quota_v2,ext4,virtio_pci,virtio_blk quiet
EOF
	guest_dir /proc 0755 0:0
	guest_dir /dev 0755 0:0
	mount -t proc -o nosuid,nodev,noexec proc "$mount_dir/proc" ||
		die 'cannot mount the minimal extlinux process view'
	proc_mounted=$mount_dir/proc
	root_numbers=$(stat -c '%t %T' "$root_dev") ||
		die 'cannot inspect the root device numbers'
	extlinux_device=$mount_dir/dev/${root_dev##*/}
	mknod "$extlinux_device" b "$((0x${root_numbers% *}))" \
		"$((0x${root_numbers#* }))" ||
		die 'cannot create the temporary extlinux device'
	extlinux_log=$work_dir/extlinux.log
	if chroot "$mount_dir" extlinux --install /boot > "$extlinux_log" 2>&1; then
		prefix_stream '[ajo] ' < "$extlinux_log"
	else
		die_with_log 'cannot install extlinux' "$extlinux_log"
	fi
	rm -f -- "$extlinux_log" "$extlinux_device" ||
		die 'cannot remove the temporary extlinux device'
	umount "$mount_dir/proc" ||
		die 'cannot release the extlinux process mount'
	proc_mounted=
	dd bs=440 count=1 conv=notrunc \
		if="$mount_dir/usr/share/syslinux/gptmbr.bin" \
		of="$disk_dev" 2>/dev/null ||
		die 'cannot install the GPT MBR bootstrap'

	rm -rf \
		"$mount_dir/var/cache/apk/"* \
		"$mount_dir/var/cache/misc/"* \
		"$mount_dir/tmp/"* \
		"$mount_dir/var/tmp/"*
	rm -f \
		"$mount_dir"/boot/System.map-* \
		"$mount_dir"/boot/config-* \
		"$mount_dir/root/.ash_history"
	rm -rf \
		"$mount_dir/usr/share/syslinux" \
		"$mount_dir/usr/share/man" \
		"$mount_dir/root/.cache"
	ldlinux_path=$mount_dir/boot/ldlinux.sys
	[ -f "$ldlinux_path" ] && [ ! -L "$ldlinux_path" ] ||
		die 'extlinux loader is unavailable'
	chattr -i "$ldlinux_path" ||
		die 'cannot prepare the extlinux loader timestamp'
	timestamp_failure=$work_dir/timestamp.failed
	find "$mount_dir" -xdev -exec sh -c '
		"$1" touch -h -d "@$2" "$3" || {
			: > "$4"
		}
	' sh "$BUSYBOX" "$source_date_epoch" {} "$timestamp_failure" \; ||
		die 'cannot normalize guest timestamps'
	[ ! -e "$timestamp_failure" ] ||
		die 'cannot normalize every guest timestamp'
	chattr +i "$ldlinux_path" ||
		die 'cannot protect the extlinux loader'
	sync
}

configure_root() {
	configure_guest
	configure_root_initramfs
	install_bootloader
}

inspect_initramfs_quota() {
	kernel_release=$(guest_kernel_release) || exit 1
	quota_tree=$(guest_quota_module "$kernel_release" quota_tree) || exit 1
	quota_v2=$(guest_quota_module "$kernel_release" quota_v2) || exit 1
	initramfs_path=
	for initramfs_candidate in "$mount_dir"/boot/initramfs-*; do
		[ -f "$initramfs_candidate" ] && [ ! -L "$initramfs_candidate" ] ||
			continue
		[ -z "$initramfs_path" ] ||
			die 'multiple sealed initramfs files are unsupported'
		initramfs_path=$initramfs_candidate
	done
	[ -n "$initramfs_path" ] ||
		die 'sealed initramfs is unavailable for quota inspection'

	initramfs_archive=$work_dir/initramfs.cpio
	initramfs_listing=$work_dir/initramfs.list
	"$BUSYBOX" gzip -dc "$initramfs_path" > "$initramfs_archive" ||
		die 'sealed initramfs is not a valid gzip archive'
	"$BUSYBOX" cpio -t < "$initramfs_archive" \
		> "$initramfs_listing" 2> "$work_dir/initramfs.errors" ||
		die_with_log 'cannot inspect sealed initramfs contents' \
			"$work_dir/initramfs.errors"
	rm -f -- "$initramfs_archive" "$work_dir/initramfs.errors"
	for initramfs_module in "$quota_tree" "$quota_v2"; do
		initramfs_entry=lib/modules/$kernel_release/$initramfs_module
		# The sealed root keeps modules under /lib while the initramfs it
		# produces is merged-usr, so either name is accepted.
		initramfs_module_count=$(awk -v required="$initramfs_entry" '
			$0 == required || $0 == "usr/" required { count++ }
			END { print count + 0 }
		' "$initramfs_listing") ||
			die 'cannot inspect sealed initramfs quota module inventory'
		if [ "$initramfs_module_count" -ne 1 ]; then
			awk '/quota/ { print "sealed initramfs holds: " $0 }' \
				"$initramfs_listing" | prefix_stream '[ajo] [error] ' >&2
			die "sealed initramfs does not contain required project quota module: /$initramfs_entry"
		fi
	done
	rm -f -- "$initramfs_listing"
}

# The sealed-image invariants: nothing reusable, nothing unlocked, the one
# doas rule and an unsealed metadata route for first boot.
inspect_invariants() {
	for host_key in "$mount_dir"/etc/ssh/ssh_host_*; do
		[ ! -e "$host_key" ] && [ ! -L "$host_key" ] ||
			die 'guest contains a reusable SSH host identity'
	done
	for identity_path in \
		"$mount_dir/etc/machine-id" \
		"$mount_dir/var/lib/dbus/machine-id"
	do
		[ ! -s "$identity_path" ] ||
			die 'guest contains a reusable machine identity'
	done
	unlocked_accounts=$(awk -F: '$2 !~ /^[!*]+$/ { print $1 }' \
		"$mount_dir/etc/shadow") ||
		die 'cannot inspect guest password state'
	[ -z "$unlocked_accounts" ] ||
		die "guest contains an unlocked or reusable password: $unlocked_accounts"
	for authorized_keys in \
		"$mount_dir/root/.ssh/authorized_keys" \
		"$mount_dir/home/ajo-ops/.ssh/authorized_keys"
	do
		[ ! -e "$authorized_keys" ] && [ ! -L "$authorized_keys" ] ||
			die 'guest contains baked authorized_keys'
	done
	[ "$(cat "$mount_dir/etc/doas.conf")" = "$doas_policy" ] ||
		die 'guest doas policy is not the reviewed rule'
	# First boot has to reach IMDS before it seals the route.
	! grep -Fq '169.254.169.254' "$mount_dir/etc/iptables/rules-save" ||
		die 'guest packet filter ruleset seals metadata before first boot'
}

inspect_root() {
	apk_packages "$mount_dir/lib/apk/db/installed" > "$work_dir/packages.tsv" ||
		die 'cannot inspect the guest package inventory'
	packages_match_lock "$work_dir/packages.tsv" "$repo_root/src/inputs.lock" ||
		die 'guest package inventory does not match inputs.lock'
	package_count=$(awk 'END { print NR }' "$work_dir/packages.tsv")

	for required_path in \
		usr/sbin/sshd \
		usr/bin/ssh-keygen \
		usr/bin/wget \
		usr/bin/jq \
		sbin/sfdisk \
		usr/sbin/dumpe2fs \
		usr/sbin/partx \
		usr/sbin/resize2fs \
		usr/sbin/setquota \
		usr/sbin/repquota \
		usr/sbin/iptables \
		usr/sbin/iptables-save \
		bin/chattr \
		bin/lsattr \
		usr/bin/podman \
		usr/sbin/nginx \
		usr/bin/acme-client
	do
		[ -x "$mount_dir/$required_path" ] ||
			die "required guest command is unavailable: /$required_path"
	done
	[ ! -e "$mount_dir/usr/bin/ssh" ] ||
		die 'guest unexpectedly contains the OpenSSH client'
	inspect_invariants
	inspect_initramfs_quota
	extlinux_attributes=$(lsattr -d "$mount_dir/boot/ldlinux.sys") ||
		die 'cannot inspect the extlinux loader attributes'
	extlinux_flags=${extlinux_attributes%% *}
	case $extlinux_flags in
		*i*) ;;
		*) die 'extlinux loader is not immutable' ;;
	esac
	rootfs_used_kib=$(du -sk -x "$mount_dir") ||
		die 'cannot measure the guest root filesystem'
	rootfs_used_kib=${rootfs_used_kib%%[!0-9]*}
	tar --sort=name --format=gnu --numeric-owner --xattrs --xattrs-include='*' \
		--acls -C "$mount_dir" -cf "$work_dir/rootfs-tree.tar" . ||
		die 'cannot inspect the guest root filesystem tree'
	rootfs_tree_sha256=$(sha256_file "$work_dir/rootfs-tree.tar") || exit 1
	rm -f -- "$work_dir/rootfs-tree.tar"
}

write_manifest() {
	artifact_sha256=$(sha256_file "$work_dir/image.raw.bz2") || exit 1
	artifact_bytes=$(stat -c '%s' "$work_dir/image.raw.bz2") ||
		die 'cannot measure the final image'
	{
		printf 'format\tajo.hostimage.manifest/v3\n'
		printf 'release\t%s\n' "$release_tag"
		# The admin is built from the same commit, for this contract.
		printf 'host_contract\t%s\n' "$HOST_CONTRACT"
		printf 'admin_contract\t%s\n' "$HOST_CONTRACT"
		printf 'profile\tdigitalocean\n'
		printf 'source_commit\t%s\n' "$source_commit"
		printf 'source_tree\t%s\n' "$source_tree"
		printf 'source_date_epoch\t%s\n' "$source_date_epoch"
		printf 'admin_sha256\t%s\n' "$admin_sha256"
		printf 'build_identity_sha256\t%s\n' "$build_identity"
		printf 'builder_packages_sha256\t%s\n' "$builder_packages_sha256"
		printf 'builder_toolchain_sha256\t%s\n' "$builder_toolchain_sha256"
		printf 'builder_mke2fs_config_sha256\t%s\n' \
			"$builder_mke2fs_config_sha256"
		printf 'builder_kernel_release\t%s\n' "$builder_kernel_release"
		printf 'alpine_release\t%s\n' "$ALPINE_RELEASE"
		printf 'architecture\t%s\n' "$ALPINE_ARCH"
		printf 'boot_mode\tbios\n'
		printf 'partition_table\tgpt\n'
		printf 'root_partition\t1\n'
		printf 'root_filesystem\text4\n'
		printf 'disk_uuid\t%s\n' "$disk_uuid"
		printf 'partition_uuid\t%s\n' "$partition_uuid"
		printf 'root_uuid\t%s\n' "$root_uuid"
		printf 'virtual_size_bytes\t%s\n' "$IMAGE_SIZE_BYTES"
		printf 'artifact\timage.raw.bz2\n'
		printf 'artifact_size_bytes\t%s\n' "$artifact_bytes"
		printf 'artifact_sha256\t%s\n' "$artifact_sha256"
		printf 'rootfs_used_kib\t%s\n' "$rootfs_used_kib"
		printf 'package_count\t%s\n' "$package_count"
		printf 'rootfs_tree_sha256\t%s\n' "$rootfs_tree_sha256"
		printf 'rootfs_tree_scope\t%s\n' \
			'gnu-tar-path-content-owner-mode-mtime-link-device-xattrs-acls'
		printf '%s\n' \
			'equivalence_basis	guest-visible-disk-bytes+rootfs_tree_sha256+extlinux_flags+manifest' \
			'nondeterministic_scope	bzip2-representation'
		printf 'nondeterministic_field\tartifact_size_bytes\n'
		printf 'nondeterministic_field\tartifact_sha256\n'
		printf 'extlinux_flags\t%s\n' "$extlinux_flags"
		printf 'host_contract_ready\ttrue\n'
		awk '{ print "package\t" $0 }' "$work_dir/packages.tsv"
		printf 'result\tpass\n'
	} > "$work_dir/manifest.tsv" || die 'cannot write the image manifest'
}

# The release directory is named by its tag, and checksums.sha256 names each
# asset <tag>/<asset>, the tail of its versioned download URL, so sha256sum -c
# runs from the directory's parent. release.sh signs that one file.
stage_release() {
	stage_dir=$(mktemp -d "$output_parent/.hostimage.XXXXXX") ||
		die 'cannot create image publication staging'
	stage_identity=$(path_identity "$stage_dir") ||
		die 'cannot identify image publication staging'
	cp "$work_dir/image.raw.bz2" "$work_dir/admin.oci" "$work_dir/manifest.tsv" \
		"$repo_root/src/inputs.lock" "$stage_dir/" ||
		die 'cannot stage the image release'
	for asset in image.raw.bz2 admin.oci manifest.tsv inputs.lock; do
		asset_sha256=$(sha256_file "$stage_dir/$asset") || exit 1
		printf '%s  %s/%s\n' "$asset_sha256" "$release_tag" "$asset" ||
			die 'cannot write the release checksums'
	done > "$stage_dir/checksums.sha256" ||
		die 'cannot write the release checksums'
	{
		chmod 0644 "$stage_dir"/image.raw.bz2 "$stage_dir"/admin.oci \
			"$stage_dir"/manifest.tsv "$stage_dir"/inputs.lock \
			"$stage_dir"/checksums.sha256 &&
			chmod 0755 "$stage_dir"
	} || die 'cannot stage the image release'
	stage_identity=$(path_identity "$stage_dir") ||
		die 'cannot reidentify image publication staging'
}

publish_release() {
	[ "$(path_identity "$output_parent")" = "$output_parent_identity" ] ||
		die 'image output directory identity changed'
	[ ! -e "$release_dir" ] && [ ! -L "$release_dir" ] ||
		die 'image release appeared during the build'
	[ "$(path_identity "$stage_dir")" = "$stage_identity" ] ||
		die 'image publication staging identity changed'
	mv -T -n -- "$stage_dir" "$release_dir" ||
		die 'cannot publish the image release'
	[ "$(path_identity "$release_dir")" = "$stage_identity" ] ||
		die 'image release publication lost a create-only race'
	stage_dir=
	stage_identity=
	log "image release: $release_dir"
}

# Snapshot phase: the private namespaces, then the build itself.
run_snapshot() {
	[ "$(readlink /proc/self/ns/mnt)" != "$(readlink /proc/1/ns/mnt)" ] ||
		die 'image snapshot must run in a private mount namespace'
	awk 'NR > 1 { exit 1 }' /proc/net/route ||
		die 'image snapshot still has a network route'
	open_workspace
	[ "$work_identity" = "${AJO_WORK_IDENTITY:-}" ] ||
		die 'private image workspace identity changed'
	trap_cleanup

	identify_builder
	output_parent_identity=$(path_identity "$output_parent") ||
		die 'image output directory is unavailable'
	[ ! -e "$release_dir" ] && [ ! -L "$release_dir" ] ||
		die "image release already exists: $release_dir"

	# shellcheck source=/dev/null
	. "$repo_root/src/inputs.conf"
	# shellcheck source=/dev/null
	. "$repo_root/src/providers/digitalocean.conf"
	prepare_private_cache
	connect_image
	partition_image

	mount_dir=$work_dir/root
	mkdir -m 0755 "$mount_dir" ||
		die 'cannot create the image root mount point'
	printf '%s\n' "$builder_mke2fs_config" > "$work_dir/mke2fs.conf" ||
		die 'cannot write the private mke2fs configuration'
	E2FSPROGS_FAKE_TIME=$source_date_epoch \
		MKE2FS_CONFIG="$work_dir/mke2fs.conf" \
		mkfs.ext4 -q -F -L root -U "$root_uuid" -m 1 \
		-O quota,project,^64bit \
		-E nodiscard,lazy_itable_init=0,lazy_journal_init=0,quotatype=prjquota \
		"$root_dev" ||
		die 'cannot create the ext4 root filesystem'
	mount -o prjquota "$root_dev" "$mount_dir" ||
		die 'cannot mount the image root filesystem'
	root_mounted=$mount_dir

	"$repo_root/src/inputs.sh" materialize \
		--cache "$cache_mount_dir" \
		--root "$mount_dir"
	umount "$cache_mount_dir" ||
		die 'cannot release the sealed input cache mount'
	cache_mounted=

	configure_root
	inspect_root
	cd /
	umount "$mount_dir" || die 'cannot release the image root mount'
	root_mounted=
	e2fsck -fn "$root_dev" > "$work_dir/e2fsck.log" 2>&1 ||
		die_with_log 'completed root filesystem is inconsistent' \
			"$work_dir/e2fsck.log"
	disconnect_nbd || die 'cannot disconnect the completed image'

	bzip2 -9 -c "$image_path" > "$work_dir/image.raw.bz2" ||
		die 'cannot compress the final DigitalOcean image'
	write_manifest
	stage_release
	publish_release
}
