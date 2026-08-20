#!/bin/sh
# Concrete, offline HostImage builder for the active DigitalOcean profile.
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

IMAGE_SIZE_BYTES=2147483648
BUSYBOX=/bin/busybox

work_dir=
work_identity=
stage_dir=
stage_identity=
mount_dir=
root_mount_record=
proc_mount_record=
cache_mount_dir=
cache_mount_record=
disk_dev=
nbd_pid=
pending_signal=
build_module_sha256=
profile_config_sha256=
inputs_config_sha256=
lock_sha256=
inputs_module_sha256=
builder_packages_sha256=
builder_toolchain_sha256=
builder_mke2fs_config=
builder_mke2fs_config_sha256=
builder_kernel_release=
mke2fs_config_path=

prefix_stream() {
	prefix=$1
	line=
	while IFS= read -r line || [ -n "$line" ]; do
		printf '%s%s\n' "$prefix" "$line"
	done
}

log() {
	printf '%s\n' "$@" | prefix_stream '[ajo] '
}

error() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}

die() {
	error "$@"
	exit 1
}

handle_signal() {
	signal_status=$1
	if [ "${nbd_pid:-}" = pending ]; then
		pending_signal=$signal_status
		return 0
	fi
	exit "$signal_status"
}

replay_log() {
	replay_kind=$1
	replay_path=$2
	[ -f "$replay_path" ] && [ ! -L "$replay_path" ] || return 0
	while IFS= read -r replay_line || [ -n "$replay_line" ]; do
		case $replay_kind in
			error) error "$replay_line" ;;
			log) log "$replay_line" ;;
			*) return 1 ;;
		esac
	done < "$replay_path"
}

require_command() {
	command -v "$1" >/dev/null 2>&1 ||
		die "required build command is unavailable: $1"
}

sha256_file() {
	hash_output=$(sha256sum "$1") ||
		die "cannot hash $1"
	hash_value=${hash_output%% *}
	[ "${#hash_value}" -eq 64 ] ||
		die 'SHA-256 command returned an invalid digest'
	case $hash_value in
		*[!0-9a-f]*) die 'SHA-256 command returned an invalid digest' ;;
	esac
	printf '%s\n' "$hash_value"
}

sha512_file() {
	hash_output=$(sha512sum "$1") ||
		die "cannot hash $1"
	hash_value=${hash_output%% *}
	[ "${#hash_value}" -eq 128 ] ||
		die 'SHA-512 command returned an invalid digest'
	case $hash_value in
		*[!0-9a-f]*) die 'SHA-512 command returned an invalid digest' ;;
	esac
	printf '%s\n' "$hash_value"
}

path_identity() {
	identity=$(stat -c '%d:%i:%u:%a:%F' -- "$1" 2>/dev/null) ||
		return 1
	IFS=: read -r identity_device identity_inode identity_owner \
		identity_mode identity_type identity_extra <<EOF
$identity
EOF
	[ -n "$identity_device" ] && [ -n "$identity_inode" ] &&
		[ -n "$identity_owner" ] && [ -n "$identity_mode" ] &&
		[ "$identity_type" = directory ] && [ -z "$identity_extra" ] ||
		return 1
	case $identity_device:$identity_inode:$identity_owner:$identity_mode in
		:*|*:|*:*:*:*:*|*[!0-9:]*) return 1 ;;
	esac
	printf '%s\n' "$identity"
}

mount_record() {
	mount_path=$1
	awk -v target="$mount_path" '
		$5 == target {
			if (++matches == 1)
				record = $0
		}
		END {
			if (matches != 1)
				exit 1
			print record
		}
	' /proc/self/mountinfo
}

mount_path_present() {
	mount_path=$1
	awk -v target="$mount_path" '
		$5 == target { found = 1 }
		END { exit found ? 0 : 1 }
	' /proc/self/mountinfo
}

remove_owned_directory() {
	owned_path=$1
	owned_identity=$2
	owned_prefix=$3
	[ -n "$owned_path" ] || return 0
	case $owned_path in
		"$owned_prefix"??????) ;;
		*)
			error "refusing to remove unexpected directory: $owned_path"
			return 1
			;;
	esac
	[ -e "$owned_path" ] || [ -L "$owned_path" ] || return 0
	current_identity=$(path_identity "$owned_path") || {
		error "owned directory became unavailable: $owned_path"
		return 1
	}
	[ "$current_identity" = "$owned_identity" ] || {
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

release_mount() {
	mounted_path=$1
	expected_record=$2
	[ -n "$expected_record" ] || return 0
	if current_record=$(mount_record "$mounted_path" 2>/dev/null); then
		:
	elif mount_path_present "$mounted_path" 2>/dev/null; then
		error "owned mount cannot be identified uniquely: $mounted_path"
		return 1
	else
		mount_presence_status=$?
		if [ "$mount_presence_status" -eq 1 ]; then
			return 0
		fi
		error "owned mount state cannot be inspected: $mounted_path"
		return 1
	fi
	[ "$current_record" = "$expected_record" ] || {
		error "owned mount identity changed: $mounted_path"
		return 1
	}
	umount "$mounted_path" || {
		error "cannot unmount owned path: $mounted_path"
		return 1
	}
}

release_mount_state() {
	mounted_path=$1
	mount_state=$2
	[ -n "$mount_state" ] || return 0
	case $mount_state in
		pending|unidentified)
			if recovered_record=$(mount_record "$mounted_path" 2>/dev/null); then
				release_mount "$mounted_path" "$recovered_record"
				return
			fi
			if mount_path_present "$mounted_path" 2>/dev/null; then
				error "unidentified owned mount remains: $mounted_path"
				return 1
			else
				mount_presence_status=$?
			fi
			[ "$mount_presence_status" -eq 1 ] || {
				error "unidentified mount state cannot be inspected: $mounted_path"
				return 1
			}
			return 0
			;;
		*) release_mount "$mounted_path" "$mount_state" ;;
	esac
}

nbd_sysfs_dir() {
	printf '/sys/class/block/%s\n' "${disk_dev##*/}"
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
	nbd_sysfs=$(nbd_sysfs_dir)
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
	mount_cleanup_blocked=false

	if [ -n "$proc_mount_record" ]; then
		if release_mount_state "$mount_dir/proc" "$proc_mount_record"; then
			proc_mount_record=
		else
			mount_cleanup_blocked=true
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
	fi
	if [ -z "$proc_mount_record" ] && [ -n "$root_mount_record" ]; then
		if release_mount_state "$mount_dir" "$root_mount_record"; then
			root_mount_record=
		else
			mount_cleanup_blocked=true
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
	elif [ -n "$proc_mount_record" ] && [ -n "$root_mount_record" ]; then
		error 'retaining the owned root mount because its child mount remains'
		mount_cleanup_blocked=true
		[ "$cleanup_status" -ne 0 ] || cleanup_status=1
	fi
	if [ -n "$cache_mount_record" ]; then
		if release_mount_state "$cache_mount_dir" "$cache_mount_record"; then
			cache_mount_record=
		else
			mount_cleanup_blocked=true
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
	fi
	if [ -z "$proc_mount_record" ] &&
		[ -z "$root_mount_record" ] &&
		[ -z "$cache_mount_record" ]
	then
		if ! disconnect_nbd; then
			error 'cannot release the owned NBD device'
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
	elif [ -n "$disk_dev" ]; then
		error "retaining owned NBD because a mount remains: $disk_dev"
		mount_cleanup_blocked=true
		[ "$cleanup_status" -ne 0 ] || cleanup_status=1
	fi
	if [ -n "$stage_dir" ]; then
		stage_prefix=$output_parent/.ajo-digitalocean.
		if ! remove_owned_directory \
			"$stage_dir" "$stage_identity" "$stage_prefix"
		then
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
		stage_dir=
	fi
	if [ -n "$work_dir" ]; then
		if [ "$mount_cleanup_blocked" = true ] || [ -n "$disk_dev" ]; then
			error "retaining owned image workspace: $work_dir"
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		elif ! remove_owned_directory \
			"$work_dir" "$work_identity" /tmp/ajo-image.
		then
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		else
			work_dir=
		fi
	fi
	exit "$cleanup_status"
}

validate_hex() {
	expected_length=$1
	value=$2
	[ "${#value}" -eq "$expected_length" ] || return 1
	case $value in
		*[!0-9a-f]*) return 1 ;;
	esac
}

validate_object_id() {
	case ${#1} in
		40|64) ;;
		*) return 1 ;;
	esac
	case $1 in
		*[!0-9a-f]*) return 1 ;;
	esac
}

source_input_sha256() {
	case $1 in
		src/providers/digitalocean.sh) printf '%s\n' "$build_module_sha256" ;;
		src/providers/digitalocean.conf) printf '%s\n' "$profile_config_sha256" ;;
		src/inputs.conf) printf '%s\n' "$inputs_config_sha256" ;;
		src/inputs.lock) printf '%s\n' "$lock_sha256" ;;
		src/inputs.sh) printf '%s\n' "$inputs_module_sha256" ;;
		*) return 1 ;;
	esac
}

source_git() {
	env -i \
		HOME=/nonexistent \
		LC_ALL=C \
		PATH="$PATH" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		GIT_NO_REPLACE_OBJECTS=1 \
		git \
		-c "safe.directory=$repo_root" \
		-c core.hooksPath=/dev/null \
		-c core.fsmonitor=false \
		-C "$repo_root" "$@"
}

load_builder_mke2fs_config() {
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
	) || die 'cannot load the sealed mke2fs configuration'
	builder_mke2fs_config_sha256=$(
		printf '%s\n' "$builder_mke2fs_config" | sha256sum
	) || die 'cannot hash the sealed mke2fs configuration'
	builder_mke2fs_config_sha256=${builder_mke2fs_config_sha256%% *}
	validate_hex 64 "$builder_mke2fs_config_sha256" ||
		die 'sealed mke2fs configuration digest is invalid'
}

identify_builder_environment() {
	[ -f /lib/apk/db/installed ] && [ ! -L /lib/apk/db/installed ] ||
		die 'builder APK database is unavailable'
	builder_packages_unsorted=$(
		awk '
		BEGIN {
			RS = ""
			FS = "\n"
			OFS = "\t"
		}
		{
			name = version = arch = ""
			for (line = 1; line <= NF; line++) {
				if ($line ~ /^P:/)
					name = substr($line, 3)
				else if ($line ~ /^V:/)
					version = substr($line, 3)
				else if ($line ~ /^A:/)
					arch = substr($line, 3)
			}
			if (!name || !version || !arch)
				invalid = 1
			else
				print name, version, arch
		}
		END { exit invalid }
		' /lib/apk/db/installed
	) || die 'cannot parse builder APK inventory'
	builder_packages=$(
		printf '%s\n' "$builder_packages_unsorted" | sort
	) || die 'cannot sort builder APK inventory'
	[ -n "$builder_packages" ] ||
		die 'builder APK inventory is empty'
	builder_packages_sha256=$(
		printf '%s\n' "$builder_packages" | sha256sum
	) || die 'cannot hash builder APK inventory'
	builder_packages_sha256=${builder_packages_sha256%% *}
	validate_hex 64 "$builder_packages_sha256" ||
		die 'builder APK inventory digest is invalid'

	builder_toolchain=$(
		for tool_name in \
			awk blockdev bzip2 cat chattr chmod chown chroot cmp cp cut dd du \
			dumpe2fs e2fsck env find git gpg grep id ln lsattr mkdir mkfs.ext4 \
			mktemp mknod mount mv partx qemu-img qemu-nbd readlink rm \
			sed sfdisk sha256sum sha512sum sleep sort stat sync tar \
			timeout umount uname unshare wc
		do
			tool_path=$(command -v "$tool_name") || exit 1
			case $tool_path in
				/bin/*|/sbin/*|/usr/bin/*|/usr/sbin/*) ;;
				*) exit 1 ;;
			esac
			tool_resolved=$(readlink -f "$tool_path") || exit 1
			case $tool_resolved in
				/bin/*|/sbin/*|/usr/bin/*|/usr/sbin/*) ;;
				*) exit 1 ;;
			esac
			[ -f "$tool_resolved" ] && [ -x "$tool_resolved" ] ||
				exit 1
			tool_owner=$(stat -c '%u' "$tool_resolved") || exit 1
			[ "$tool_owner" -eq 0 ] || exit 1
			tool_mode=$(stat -c '%a' "$tool_resolved") || exit 1
			tool_other=${tool_mode#"${tool_mode%?}"}
			tool_without_other=${tool_mode%?}
			tool_group=${tool_without_other#"${tool_without_other%?}"}
			case "$tool_group$tool_other" in
				*[2367]*) exit 1 ;;
			esac
			tool_sha256=$(sha256_file "$tool_resolved") || exit 1
			printf '%s\t%s\t%s\t%s\n' \
				"$tool_name" "$tool_path" "$tool_resolved" \
				"$tool_sha256"
		done
	) || die 'cannot identify trusted builder toolchain'
	[ -n "$builder_toolchain" ] ||
		die 'builder toolchain inventory is empty'
	builder_toolchain_sha256=$(
		printf '%s\n' "$builder_toolchain" | sha256sum
	) || die 'cannot hash builder toolchain inventory'
	builder_toolchain_sha256=${builder_toolchain_sha256%% *}
	validate_hex 64 "$builder_toolchain_sha256" ||
		die 'builder toolchain digest is invalid'

	builder_kernel_release=$(uname -r) ||
		die 'cannot identify builder kernel'
	case $builder_kernel_release in
		''|*[!A-Za-z0-9._+-]*)
			die 'builder kernel release is invalid'
			;;
	esac
	[ "${#builder_kernel_release}" -le 128 ] ||
		die 'builder kernel release is too long'
}

validate_preflight() {
	[ "$(id -u)" -eq 0 ] ||
		die 'DigitalOcean image build requires root'
	case ${AJO_IMAGE_NAMESPACE:-} in
		outer|worker|snapshot) ;;
		*) die 'DigitalOcean image build must enter its isolation boundary' ;;
	esac

	for command_name in \
		awk blockdev bzip2 cat chattr chmod chown chroot cmp cp cut dd du \
		dumpe2fs e2fsck env find git gpg grep id ln mkdir mkfs.ext4 mktemp mknod \
		lsattr mount mv partx qemu-img qemu-nbd readlink rm sed \
		sfdisk sha256sum sha512sum sleep sort stat sync tar timeout \
		umount uname unshare wc
	do
		require_command "$command_name"
	done
	tar --version 2>/dev/null | grep -Fq 'GNU tar' ||
		die 'GNU tar is required for reproducible image inspection'
	[ -x "$BUSYBOX" ] ||
		die "BusyBox is required at $BUSYBOX"
	busybox_touch_help=$("$BUSYBOX" touch --help 2>&1) ||
		die "cannot inspect BusyBox touch at $BUSYBOX"
	printf '%s\n' "$busybox_touch_help" |
		grep -Fq "Don't follow links" ||
		die "BusyBox touch with -h is required at $BUSYBOX"
	[ -d /sys/module/nbd ] && [ ! -L /sys/module/nbd ] ||
		die 'NBD support must be provisioned before the build'
	[ -r /sys/module/nbd/parameters/max_part ] ||
		die 'NBD partition support is unavailable'
	IFS= read -r nbd_max_part < /sys/module/nbd/parameters/max_part ||
		die 'cannot inspect NBD partition support'
	case $nbd_max_part in
		''|*[!0-9]*|0)
			die 'NBD max_part must be configured before the build'
			;;
	esac

	case $output_parent in
		/*) ;;
		*) die 'image output parent must be absolute' ;;
	esac
	[ "$output_parent" != / ] ||
		die 'image output parent must not be the filesystem root'
	case $output_parent in
		*[!A-Za-z0-9_./-]*)
			die 'image output parent contains unsupported characters'
			;;
	esac
	[ -d "$output_parent" ] && [ ! -L "$output_parent" ] ||
		die 'image output parent is unavailable'
	resolved_output=$(CDPATH='' cd -- "$output_parent" && pwd -P) ||
		die 'cannot resolve image output parent'
	[ "$resolved_output" = "$output_parent" ] ||
		die 'image output parent must be canonical'
	output_parent_identity=$(path_identity "$output_parent") ||
		die 'cannot identify image output parent'

	case $input_cache in
		/*) ;;
		*) die 'input cache must be absolute' ;;
	esac
	[ "$input_cache" != / ] ||
		die 'input cache must not be the filesystem root'
	case $input_cache in
		*[!A-Za-z0-9_./-]*)
			die 'input cache contains unsupported characters'
			;;
	esac
	[ -d "$input_cache" ] && [ ! -L "$input_cache" ] ||
		die 'input cache is unavailable'
	resolved_cache=$(CDPATH='' cd -- "$input_cache" && pwd -P) ||
		die 'cannot resolve input cache'
	[ "$resolved_cache" = "$input_cache" ] ||
		die 'input cache must be canonical'

	validate_object_id "$source_commit" ||
		die 'source commit is invalid'
	validate_object_id "$source_tree" ||
		die 'source tree is invalid'
	case $source_provenance in
		git-verified|archive-declared) ;;
		*) die 'source provenance mode is invalid' ;;
	esac
	case $source_date_epoch in
		0|[1-9][0-9]*) ;;
		*) die 'SOURCE_DATE_EPOCH is invalid' ;;
	esac

	for source_name in \
		src/providers/digitalocean.sh src/providers/digitalocean.conf \
		src/inputs.conf src/inputs.lock src/inputs.sh
	do
		source_path=$repo_root/$source_name
		[ -f "$source_path" ] && [ ! -L "$source_path" ] ||
			die "required source file is unavailable: $source_name"
	done
	[ -x "$repo_root/src/inputs.sh" ] ||
		die 'src/inputs.sh is not executable'

	build_module_sha256=$(sha256_file "$repo_root/src/providers/digitalocean.sh")
	profile_config_sha256=$(sha256_file "$repo_root/src/providers/digitalocean.conf")
	inputs_config_sha256=$(sha256_file "$repo_root/src/inputs.conf")
	lock_sha256=$(sha256_file "$repo_root/src/inputs.lock")
	inputs_module_sha256=$(sha256_file "$repo_root/src/inputs.sh")
	load_builder_mke2fs_config
	identify_builder_environment
	build_identity=$(
		printf 'ajo.hostimage.build/v2\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$source_commit" \
			"$source_tree" \
			"$source_date_epoch" \
			"$build_module_sha256" \
			"$profile_config_sha256" \
			"$inputs_config_sha256" \
			"$lock_sha256" \
			"$inputs_module_sha256" \
			"$builder_packages_sha256" \
			"$builder_toolchain_sha256" \
			"$builder_mke2fs_config_sha256" \
			"$builder_kernel_release" |
			sha256sum
	) || die 'cannot derive build identity'
	build_identity=${build_identity%% *}
	validate_hex 64 "$build_identity" ||
		die 'build identity is invalid'
	release_leaf=ajo-digitalocean-$(printf '%s\n' "$build_identity" |
		cut -c 1-16)
	release_dir=$output_parent/$release_leaf
	[ ! -e "$release_dir" ] && [ ! -L "$release_dir" ] ||
		die "image release already exists: $release_dir"
}

uuid_from_label() {
	uuid_digest=$(
		printf '%s:%s\n' "$1" "$build_identity" | sha256sum
	) || die 'cannot derive deterministic UUID'
	uuid_digest=${uuid_digest%% *}
	validate_hex 64 "$uuid_digest" ||
		die 'deterministic UUID digest is invalid'
	printf '%s-%s-%s-%s-%s\n' \
		"$(printf '%s' "$uuid_digest" | cut -c 1-8)" \
		"$(printf '%s' "$uuid_digest" | cut -c 9-12)" \
		"$(printf '%s' "$uuid_digest" | cut -c 13-16)" \
		"$(printf '%s' "$uuid_digest" | cut -c 17-20)" \
		"$(printf '%s' "$uuid_digest" | cut -c 21-32)"
}

write_builder_mke2fs_config() {
	mke2fs_config_path=$work_dir/mke2fs.conf
	[ ! -e "$mke2fs_config_path" ] &&
		[ ! -L "$mke2fs_config_path" ] ||
		die 'private mke2fs configuration path already exists'
	(
		umask 077
		printf '%s\n' "$builder_mke2fs_config" > "$mke2fs_config_path"
	) || die 'cannot write the private mke2fs configuration'
	chmod 0400 "$mke2fs_config_path" ||
		die 'cannot protect the private mke2fs configuration'
	[ "$(sha256_file "$mke2fs_config_path")" = \
		"$builder_mke2fs_config_sha256" ] ||
		die 'private mke2fs configuration changed'
}

copy_source_snapshot() {
	source_snapshot=$work_dir/source
	mkdir -m 0700 "$source_snapshot"
	mkdir -m 0700 "$source_snapshot/src" "$source_snapshot/src/providers"
	for source_name in \
		src/providers/digitalocean.sh src/providers/digitalocean.conf \
		src/inputs.conf src/inputs.lock src/inputs.sh
	do
		source_hash=$(source_input_sha256 "$source_name") ||
			die "cannot resolve source input identity: $source_name"
		[ "$(sha256_file "$repo_root/$source_name")" = "$source_hash" ] ||
			die "source input changed before snapshotting: $source_name"
		cp "$repo_root/$source_name" "$source_snapshot/$source_name" ||
			die "cannot snapshot source file: $source_name"
		[ "$(sha256_file "$source_snapshot/$source_name")" = \
			"$source_hash" ] &&
			[ "$(sha256_file "$repo_root/$source_name")" = \
			"$source_hash" ] ||
			die "source file changed while snapshotting: $source_name"
	done
	chmod 0755 \
		"$source_snapshot/src/providers/digitalocean.sh" \
		"$source_snapshot/src/inputs.sh"
	[ "$(sha256_file "$source_snapshot/src/inputs.lock")" = "$lock_sha256" ] ||
		die 'snapshotted inputs.lock changed'

	source_repo=
	if command -v git >/dev/null 2>&1; then
		source_repo=$(source_git rev-parse --show-toplevel \
			2>/dev/null || :)
	fi
	case $source_provenance in
		git-verified)
			[ "$source_repo" = "$repo_root" ] ||
				die 'git-verified source is not the repository root'
			declared_tree=$(source_git rev-parse \
				--verify "$source_commit^{tree}") ||
				die 'cannot verify declared source tree'
			[ "$declared_tree" = "$source_tree" ] ||
				die 'declared source tree does not match the source commit'
			for source_name in \
				src/providers/digitalocean.sh src/providers/digitalocean.conf \
				src/inputs.conf src/inputs.lock src/inputs.sh
			do
				expected_blob=$(source_git rev-parse \
					--verify "$source_commit:$source_name") ||
					die "source file is absent from the declared commit: $source_name"
				snapshot_blob=$(source_git hash-object --no-filters \
					"$source_snapshot/$source_name") ||
					die "cannot identify source snapshot: $source_name"
				[ "$snapshot_blob" = "$expected_blob" ] ||
					die "source snapshot differs from the declared commit: $source_name"
			done
			;;
		archive-declared)
			[ "$source_repo" != "$repo_root" ] ||
				die 'archive-declared source unexpectedly has Git authority'
			;;
	esac
}

prepare_private_cache() {
	cache_mount_dir=$work_dir/cache
	mkdir -m 0700 "$cache_mount_dir"
	cache_mount_record=pending
	if mount --bind "$input_cache" "$cache_mount_dir"; then
		cache_mount_record=unidentified
	else
		die 'cannot bind the sealed input cache'
	fi
	if identified_mount_record=$(mount_record "$cache_mount_dir"); then
		cache_mount_record=$identified_mount_record
	elif release_mount_state "$cache_mount_dir" "$cache_mount_record"; then
		cache_mount_record=
		die 'cannot identify the sealed input cache mount'
	else
		error 'cannot release the unidentified input cache mount'
		die 'cannot identify the sealed input cache mount'
	fi
	cache_mount_record=unidentified
	if mount -o remount,bind,ro "$cache_mount_dir"; then
		:
	else
		die 'cannot make the sealed input cache read-only'
	fi
	if identified_mount_record=$(mount_record "$cache_mount_dir"); then
		cache_mount_record=$identified_mount_record
	elif release_mount_state "$cache_mount_dir" "$cache_mount_record"; then
		cache_mount_record=
		die 'cannot identify the read-only input cache mount'
	else
		error 'cannot release the unidentified read-only input cache mount'
		die 'cannot identify the read-only input cache mount'
	fi
}

connect_image() {
	image_path=$work_dir/image.qcow2
	qemu-img create -q -f qcow2 \
		-o compat=1.1,lazy_refcounts=off,cluster_size=65536 \
		"$image_path" "$IMAGE_SIZE_BYTES" ||
		die 'cannot create the private qcow2 image'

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
			--format=qcow2 \
			--cache=writeback \
			"$image_path" > "$claim_log" 2>&1
		then
			claim_status=0
		else
			claim_status=$?
		fi

		candidate_pid=
		if [ -f "$pid_file" ] && [ ! -L "$pid_file" ]; then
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
				:*|*:|*::*|*[!0-9a-f:]*)
					partition_identity=
					;;
				0:*)
					partition_identity=
					;;
				*)
					partition_major=$(printf '%d' \
						"0x$partition_major_hex" 2>/dev/null || :)
					partition_minor=$(printf '%d' \
						"0x$partition_minor_hex" 2>/dev/null || :)
					partition_kernel_dev=$(cat "$partition_sysfs/dev" \
						2>/dev/null || :)
					partition_identity=$partition_size:$partition_major:$partition_minor
					[ "$partition_major:$partition_minor" = \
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
	if ! wait_for_partition "$root_dev"; then
		replay_log error "$partx_log"
		error "partx status: $partx_status"
		die 'root partition did not become ready'
	fi
	rm -f -- "$partx_log"
}

set_guest_file_mode() {
	guest_mode_path=$1
	guest_expected_mode=$2
	guest_display_path=${guest_mode_path#"$mount_dir"}
	if [ ! -f "$guest_mode_path" ] || [ -L "$guest_mode_path" ]; then
		die "guest file is unavailable after writing: $guest_display_path"
	fi
	chmod "$guest_expected_mode" "$guest_mode_path" ||
		die "cannot set guest file mode: $guest_display_path"
	guest_observed_mode=$(stat -c '%a' -- "$guest_mode_path") ||
		die "cannot inspect guest file mode: $guest_display_path"
	[ "$guest_observed_mode" = "${guest_expected_mode#0}" ] ||
		die "guest file mode is invalid: $guest_display_path"
}

set_guest_directory_mode() {
	guest_directory_path=$1
	guest_directory_expected_mode=$2
	guest_directory_display_path=${guest_directory_path#"$mount_dir"}
	[ -n "$guest_directory_display_path" ] ||
		guest_directory_display_path=/
	if [ ! -d "$guest_directory_path" ] ||
		[ -L "$guest_directory_path" ]; then
		die "guest directory is unavailable: $guest_directory_display_path"
	fi
	chmod "$guest_directory_expected_mode" "$guest_directory_path" ||
		die "cannot set guest directory mode: $guest_directory_display_path"
	guest_directory_observed_mode=$(
		stat -c '%a' -- "$guest_directory_path"
	) || die "cannot inspect guest directory mode: $guest_directory_display_path"
	[ "$guest_directory_observed_mode" = \
		"${guest_directory_expected_mode#0}" ] ||
		die "guest directory mode is invalid after setting: $guest_directory_display_path (expected $guest_directory_expected_mode, observed 0$guest_directory_observed_mode)"
}

inspect_rootless_id_maps() {
	for rootless_id_map_name in subuid subgid; do
		rootless_id_map_path=$mount_dir/etc/$rootless_id_map_name
		if [ ! -f "$rootless_id_map_path" ] ||
			[ -L "$rootless_id_map_path" ]; then
			die "guest rootless ID map is unavailable: /etc/$rootless_id_map_name"
		fi
		rootless_id_map_state=$(
			stat -c '%u:%g:%a' -- "$rootless_id_map_path"
		) || die "cannot inspect guest rootless ID map: /etc/$rootless_id_map_name"
		rootless_id_map_owner=${rootless_id_map_state%:*}
		rootless_id_map_mode=${rootless_id_map_state##*:}
		[ "$rootless_id_map_owner" = '0:0' ] ||
			die "guest rootless ID map ownership is invalid: /etc/$rootless_id_map_name"
		[ "$rootless_id_map_mode" = '644' ] ||
			die "guest rootless ID map mode is invalid: /etc/$rootless_id_map_name"
		rootless_id_map_record=$(
			awk -F: '
				NR == 1 &&
					NF == 3 &&
					$1 == "ajo-ops" &&
					$2 ~ /^[0-9]+$/ &&
					$3 ~ /^[0-9]+$/ {
					record = $0
					valid = 1
				}
				END {
					if (NR != 1 || !valid)
						exit 1
					print record
				}
			' "$rootless_id_map_path"
		) || die "guest rootless ID map is not exactly one ajo-ops range: /etc/$rootless_id_map_name"
		case $rootless_id_map_name in
			subuid) inspected_subuid_record=$rootless_id_map_record ;;
			subgid) inspected_subgid_record=$rootless_id_map_record ;;
		esac
	done
	[ "$inspected_subuid_record" = "$inspected_subgid_record" ] ||
		die 'guest ajo-ops subuid and subgid ranges differ'
	[ "$inspected_subuid_record" = 'ajo-ops:100000:65536' ] ||
		die 'guest ajo-ops rootless ID range is invalid'
}

inspect_openrc_cgroup_mode() {
	rc_conf_path=$mount_dir/etc/rc.conf
	if [ ! -f "$rc_conf_path" ] || [ -L "$rc_conf_path" ]; then
		die 'guest OpenRC configuration is unavailable'
	fi
	rc_cgroup_state=$(
		awk '
			/^[[:space:]]*#/ { next }
			/^[[:space:]]*rc_cgroup_mode[[:space:]]*=/ {
				count++
				candidate = $0
				sub(/^[[:space:]]*/, "", candidate)
				sub(/[[:space:]]*=[[:space:]]*/, "=", candidate)
				sub(/[[:space:]]*$/, "", candidate)
				if (candidate == "rc_cgroup_mode=\"unified\"")
					unified++
			}
			END { print count + 0 ":" unified + 0 }
		' "$rc_conf_path"
	) || die 'cannot inspect guest OpenRC cgroup mode'
	rc_cgroup_count=${rc_cgroup_state%:*}
	rc_cgroup_unified_count=${rc_cgroup_state#*:}
	[ "$rc_cgroup_count" -eq 1 ] ||
		die 'guest OpenRC cgroup mode directive is not unique'
	[ "$rc_cgroup_unified_count" -eq 1 ] ||
		die 'guest OpenRC cgroup mode is not unified'
}

configure_openrc_cgroup_mode() {
	rc_conf_path=$mount_dir/etc/rc.conf
	rc_conf_tmp=$mount_dir/etc/.rc.conf.ajo
	if [ ! -f "$rc_conf_path" ] || [ -L "$rc_conf_path" ]; then
		die 'guest OpenRC configuration is unavailable'
	fi
	if [ -e "$rc_conf_tmp" ] || [ -L "$rc_conf_tmp" ]; then
		die 'guest OpenRC configuration staging path is unavailable'
	fi
	if ! awk '
		{
			candidate = $0
			sub(/^[[:space:]]*/, "", candidate)
			if (candidate !~ /^rc_cgroup_mode[[:space:]]*=/)
				print
		}
		END { print "rc_cgroup_mode=\"unified\"" }
	' "$rc_conf_path" > "$rc_conf_tmp"
	then
		die 'cannot set guest OpenRC cgroup mode'
	fi
	set_guest_file_mode "$rc_conf_tmp" 0644
	mv "$rc_conf_tmp" "$rc_conf_path" ||
		die 'cannot publish guest OpenRC cgroup mode'
	inspect_openrc_cgroup_mode
}

inspect_shared_root_mount() {
	shared_root_hook=$mount_dir/etc/local.d/mount-rshared.start
	if [ ! -f "$shared_root_hook" ] || [ -L "$shared_root_hook" ]; then
		die 'guest shared-root boot hook is unavailable'
	fi
	shared_root_hook_state=$(
		stat -c '%u:%g:%a' -- "$shared_root_hook"
	) || die 'cannot inspect guest shared-root boot hook'
	[ "$shared_root_hook_state" = '0:0:755' ] ||
		die 'guest shared-root boot hook ownership or mode is invalid'
	awk '
		NR == 1 { valid = $0 == "#!/bin/sh" }
		NR == 2 { valid = valid && $0 == "set -eu" }
		NR == 3 { valid = valid && $0 == "mount --make-rshared /" }
		END { exit NR == 3 && valid ? 0 : 1 }
	' "$shared_root_hook" ||
		die 'guest shared-root boot hook is invalid'
	shared_root_service=$mount_dir/etc/runlevels/default/local
	[ -L "$shared_root_service" ] ||
		die 'guest shared-root OpenRC hook is not enabled'
	shared_root_service_target=$(readlink "$shared_root_service") ||
		die 'cannot inspect guest shared-root OpenRC hook'
	[ "$shared_root_service_target" = '/etc/init.d/local' ] ||
		die 'guest shared-root OpenRC hook is not enabled'
}

configure_rootless_runtime() {
	for rootless_id_map_name in subuid subgid; do
		rootless_id_map_path=$mount_dir/etc/$rootless_id_map_name
		if [ ! -f "$rootless_id_map_path" ] ||
			[ -L "$rootless_id_map_path" ]; then
			die "guest rootless ID map is unavailable: /etc/$rootless_id_map_name"
		fi
		printf 'ajo-ops:100000:65536\n' > "$rootless_id_map_path" ||
			die "cannot write guest rootless ID map: /etc/$rootless_id_map_name"
		chown 0:0 "$rootless_id_map_path" ||
			die "cannot own guest rootless ID map: /etc/$rootless_id_map_name"
		set_guest_file_mode "$rootless_id_map_path" 0644
	done
	inspect_rootless_id_maps

	shared_root_dir=$mount_dir/etc/local.d
	if [ ! -d "$shared_root_dir" ] || [ -L "$shared_root_dir" ]; then
		die 'guest OpenRC local hook directory is unavailable'
	fi
	shared_root_hook=$shared_root_dir/mount-rshared.start
	[ ! -L "$shared_root_hook" ] ||
		die 'guest shared-root boot hook path is a symlink'
	cat > "$shared_root_hook" <<'AJO_SHARED_ROOT'
#!/bin/sh
set -eu
mount --make-rshared /
AJO_SHARED_ROOT
	chown 0:0 "$shared_root_hook" ||
		die 'cannot own guest shared-root boot hook'
	set_guest_file_mode "$shared_root_hook" 0755
	"$BUSYBOX" ash -n "$shared_root_hook" ||
		die 'guest shared-root boot hook has invalid ash syntax'

	# pasta gives a rootless container its own network without root, and it opens
	# /dev/net/tun to do it. The image ships passt, but nothing ever loaded the
	# module, so on a booted host `podman run -p 8080:8080` died with "Failed to
	# open() /dev/net/tun: No such file or directory" -- measured 2026-07-25. The
	# `modules` service is already in the boot runlevel; it simply had no list to
	# read.
	modules_path=$mount_dir/etc/modules
	[ ! -L "$modules_path" ] ||
		die 'guest kernel module list path is a symlink'
	# xt_owner backs the `-m owner --uid-owner` match that keeps a tenant off
	# IMDS. iptables would modprobe it on demand, but the seal fails closed and
	# a failed seal degrades the host, so it is loaded explicitly.
	printf '%s\n' tun xt_owner > "$modules_path" ||
		die 'cannot write guest kernel module list'
	chown 0:0 "$modules_path" ||
		die 'cannot own guest kernel module list'
	set_guest_file_mode "$modules_path" 0644
	inspect_guest_modules
}

configure_app_data_root() {
	# The write half of the tenant channel, and deliberately not a corner of
	# /var/lib/ajo-state. That tree points one way: the host publishes, every
	# App mounts it read-only, and its modes are public so a projection can be
	# read by anyone. An App writing there would be writing inside the host's
	# own namespace, under modes chosen to make host output legible.
	#
	# So a third tree with the opposite direction: tenants write here, the
	# host does not read it -- except to carry a backup off the machine. Three
	# names under /var/lib, three directions, nothing ambiguous in an ls:
	# ajo/ is root's private receipt, ajo-state/ is what the host publishes,
	# ajo-data/ is what the Apps own.
	#
	# Only the root is built in. The leaf per App is a deploy-time fact, and
	# `kit deploy` creates it inside the operator's user namespace.
	app_data_dir=$mount_dir/var/lib/ajo-data
	mkdir -p "$app_data_dir" ||
		die 'cannot create the guest App data root'
	chown 1000:1000 "$app_data_dir" ||
		die 'cannot own the guest App data root'
	set_guest_directory_mode "$app_data_dir" 0755

	# A fourth tree, a fourth direction: conmon writes each App's log here
	# (k8s-file, one file per App, truncated in place at its size cap) and the
	# admin reads it through the --ops mount. Neither state (the host did not
	# publish it) nor data (the App did not choose to write it): it is what
	# fell out of stdout. Only the root is built in -- the per-App leaf is a
	# deploy-time fact, created setgid inside the user namespace so the 0640
	# file conmon insists on inherits a group the admin's mapped uid holds.
	app_logs_dir=$mount_dir/var/lib/ajo-logs
	mkdir -p "$app_logs_dir" ||
		die 'cannot create the guest App logs root'
	chown 1000:1000 "$app_logs_dir" ||
		die 'cannot own the guest App logs root'
	set_guest_directory_mode "$app_logs_dir" 0755
}

configure_apps_projection() {
	# The apps projection is the read half of the admin channel: what podman
	# runs, published where every tenant can read it -- the same pattern as
	# the host.tsv projection, one directory deeper. It runs as ajo-ops from
	# the operator crontab, because rootless podman state belongs to the
	# operator and root cannot see it; BusyBox crond runs /etc/crontabs/<user>
	# as that user, which makes it the only root-to-operator crossing this
	# image needs -- no su, no doas rule in that direction.
	apps_state_dir=$mount_dir/var/lib/ajo-state/apps
	mkdir -p "$apps_state_dir" ||
		die 'cannot create the guest apps projection directory'
	chown 1000:1000 "$apps_state_dir" ||
		die 'cannot own the guest apps projection directory'
	set_guest_directory_mode "$apps_state_dir" 0755

	apps_projection_path=$mount_dir/usr/local/libexec/ajo/apps-projection
	[ ! -L "$apps_projection_path" ] ||
		die 'guest apps projection path is a symlink'
	cat > "$apps_projection_path" <<'AJO_APPS_PROJECTION'
#!/bin/sh
# Runs as ajo-ops from /etc/crontabs/ajo-ops, once a minute. Publishes the
# public projection of what podman runs so the admin App can show it without
# holding any privilege. Fail-closed: a podman failure publishes a degraded
# projection with its reason; it never leaves a stale ready one in place.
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

publish() {
	projection_temp=$(mktemp "$state_dir/.ajo.apps.XXXXXX") || exit 1
	if ! printf '%s\n' "$1" > "$projection_temp" ||
		! chmod 0644 "$projection_temp"
	then
		rm -f -- "$projection_temp"
		exit 1
	fi
	mv -f -- "$projection_temp" "$state_path"
}

degrade() {
	publish "schema	ajo.apps.state/v2
generated	$generated
result	degraded
reason	$1"
	exit 0
}

apps=$(timeout 45 podman ps --all --sort names --no-trunc \
	--format '{{.Names}}	{{.Image}}	{{.State}}	{{.CreatedAt}}	{{.Status}}' \
	2>/dev/null) || degrade podman_unavailable

printf '%s\n' "$apps" | awk -F '\t' '
	NF == 0 { next }
	{
		if (NF != 5 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ ||
		    $2 == "" || $3 == "" || $4 == "" || $5 == "")
			exit 1
	}
' >/dev/null || degrade apps_format_invalid

# v2 carries what the host can actually measure per App without per-container
# cgroups (this host runs OpenRC and cgroupfs -- measured live 2026-07-28):
# RSS and cumulative CPU ticks, summed over the container init's process
# subtree via /proc, walked from the pid podman knows. What cannot be
# measured -- a stopped container (pid 0), a process gone mid-walk -- is `-`,
# never a zero.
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
	publish "$header
$rows"
else
	publish "$header"
fi
AJO_APPS_PROJECTION
	chown 0:0 "$apps_projection_path" ||
		die 'cannot own the guest apps projection executable'
	set_guest_file_mode "$apps_projection_path" 0755
	"$BUSYBOX" ash -n "$apps_projection_path" ||
		die 'guest apps projection executable has invalid ash syntax'

	crontabs_dir=$mount_dir/etc/crontabs
	[ -d "$crontabs_dir" ] && [ ! -L "$crontabs_dir" ] ||
		die 'guest crontabs directory is unavailable'
	operator_crontab=$crontabs_dir/ajo-ops
	[ ! -L "$operator_crontab" ] ||
		die 'guest operator crontab path is a symlink'
	printf '%s\n' \
		'# BusyBox crond runs this file as ajo-ops: the apps projection must' \
		'# see the operator rootless podman state, which root cannot. The data' \
		'# projection rides the same identity for the group-read walk grant.' \
		'* * * * * /usr/local/libexec/ajo/apps-projection' \
		'* * * * * /usr/local/libexec/ajo/images-projection' \
		'*/5 * * * * /usr/local/libexec/ajo/data-projection' \
		> "$operator_crontab" ||
		die 'cannot write the guest operator crontab'
	chown 0:0 "$operator_crontab" ||
		die 'cannot own the guest operator crontab'
	set_guest_file_mode "$operator_crontab" 0600
	grep -Fqx '* * * * * /usr/local/libexec/ajo/apps-projection' \
		"$operator_crontab" ||
		die 'guest operator crontab does not schedule the apps projection'
	grep -Fqx '*/5 * * * * /usr/local/libexec/ajo/data-projection' \
		"$operator_crontab" ||
		die 'guest operator crontab does not schedule the data projection'
	grep -Fqx '* * * * * /usr/local/libexec/ajo/images-projection' \
		"$operator_crontab" ||
		die 'guest operator crontab does not schedule the images projection'
}

configure_data_projection() {
	# What is eating the disk, as a projection: du over each App's data leaf,
	# published where every tenant can read it. It answers the one question
	# the App detail's Data tab exists for, and nothing else -- no browser,
	# no upload, no delete; data leaves this host by backup. ajo-ops can walk
	# the leaves because deploy.sh makes them 0750 with the operator group,
	# exactly the walk-in-to-carry-a-backup grant this reuses.
	data_state_dir=$mount_dir/var/lib/ajo-state/data
	if [ -e "$data_state_dir" ] || [ -L "$data_state_dir" ]; then
		die 'guest data projection directory path is already in use'
	fi
	mkdir -m 0755 "$data_state_dir" ||
		die 'cannot create the guest data projection directory'
	chown 1000:1000 "$data_state_dir" ||
		die 'cannot own the guest data projection directory'
	set_guest_directory_mode "$data_state_dir" 0755

	data_projection_path=$mount_dir/usr/local/libexec/ajo/data-projection
	[ ! -L "$data_projection_path" ] ||
		die 'guest data projection path is a symlink'
	cat > "$data_projection_path" <<'AJO_DATA_PROJECTION'
#!/bin/sh
# Runs as ajo-ops from /etc/crontabs/ajo-ops, every five minutes -- du is a
# real walk, not a podman question, and five-minute-old disk usage is still
# the truth about disk usage. Fail-closed like every projection: what cannot
# be measured publishes as absence or as a degraded record, never as a zero.
#
# Row shape, one kind:  data <app> <path> <bytes> <items> <modified> <coverage>
# path `.` is the App's whole leaf; other rows are its top-level entries.
# coverage `partial` means something was not counted -- an unreadable subtree,
# or an entry whose name TSV cannot carry (skipped by name, counted in the
# totals: du walked it even though no row names it).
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

publish() {
	projection_temp=$(mktemp "$state_dir/.ajo.data.XXXXXX") || exit 1
	if ! printf '%s\n' "$1" > "$projection_temp" ||
		! chmod 0644 "$projection_temp"
	then
		rm -f -- "$projection_temp"
		exit 1
	fi
	mv -f -- "$projection_temp" "$state_path"
}

degrade() {
	publish "schema	ajo.data.state/v1
generated	$generated
result	degraded
reason	$1"
	exit 0
}

[ -d "$data_root" ] || degrade data_root_missing

# du prints what it could total even when a subtree refused it; the nonzero
# exit is what downgrades coverage. A du that printed nothing measurable is
# absence, spelled `-`, never 0.
measure() {
	measured_coverage=complete
	measured_kib=$(du -sk -- "$1" 2>/dev/null | awk 'NR == 1 { print $1 }') ||
		measured_coverage=partial
	case $measured_kib in
		'' | *[!0-9]*) measured_kib=- ; measured_coverage=partial ;;
	esac
	measured_items=$(find "$1" -mindepth 1 2>/dev/null | wc -l) ||
		measured_coverage=partial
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
	publish "$header
$rows"
else
	publish "$header"
fi
AJO_DATA_PROJECTION
	chown 0:0 "$data_projection_path" ||
		die 'cannot own the guest data projection executable'
	set_guest_file_mode "$data_projection_path" 0755
	"$BUSYBOX" ash -n "$data_projection_path" ||
		die 'guest data projection executable has invalid ash syntax'
}

configure_images_projection() {
	# Which versions ever arrived, as a projection: what podman images knows,
	# published where every tenant can read it. This is the read half of the
	# App detail's Deploy tab -- there is no version registry yet (kit deploy
	# refuses to replace, so one name holds one tag), and this projection is
	# deliberately built first: the activate/rollback write half has to have
	# something true to stand on before it exists.
	images_state_dir=$mount_dir/var/lib/ajo-state/images
	if [ -e "$images_state_dir" ] || [ -L "$images_state_dir" ]; then
		die 'guest images projection directory path is already in use'
	fi
	mkdir -m 0755 "$images_state_dir" ||
		die 'cannot create the guest images projection directory'
	chown 1000:1000 "$images_state_dir" ||
		die 'cannot own the guest images projection directory'
	set_guest_directory_mode "$images_state_dir" 0755

	images_projection_path=$mount_dir/usr/local/libexec/ajo/images-projection
	[ ! -L "$images_projection_path" ] ||
		die 'guest images projection path is a symlink'
	cat > "$images_projection_path" <<'AJO_IMAGES_PROJECTION'
#!/bin/sh
# Runs as ajo-ops from /etc/crontabs/ajo-ops, once a minute, and gets poked
# by a deploy the moment a load lands. Publishes what podman images knows.
# Two row kinds, both verbatim podman output:
#
#     image    <repository> <tag> <id> <created> <size>
#     dangling <id> <created> <size>
#
# A replaced load leaves its predecessor unnamed -- podman moves the tag and
# the old image becomes <none>:<none>. Nothing can say which App it belonged
# to, so the projection does not pretend to: dangling rows carry no name.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/images
state_path=$state_dir/images.tsv
lock_path=$state_dir/.lock

[ -d "$state_dir" ] || exit 1

# One writer at a time; an overlapping run is skipped, never queued.
exec 9> "$lock_path"
flock -n 9 || exit 0

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

publish() {
	projection_temp=$(mktemp "$state_dir/.ajo.images.XXXXXX") || exit 1
	if ! printf '%s\n' "$1" > "$projection_temp" ||
		! chmod 0644 "$projection_temp"
	then
		rm -f -- "$projection_temp"
		exit 1
	fi
	mv -f -- "$projection_temp" "$state_path"
}

degrade() {
	publish "schema	ajo.images.state/v1
generated	$generated
result	degraded
reason	$1"
	exit 0
}

images=$(timeout 45 podman images --all --no-trunc \
	--format '{{.Repository}}	{{.Tag}}	{{.ID}}	{{.CreatedAt}}	{{.Size}}' \
	2>/dev/null) || degrade podman_unavailable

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
') || degrade images_format_invalid

header="schema	ajo.images.state/v1
generated	$generated
result	ready
reason	"
if [ -n "$rows" ]; then
	publish "$header
$rows"
else
	publish "$header"
fi
AJO_IMAGES_PROJECTION
	chown 0:0 "$images_projection_path" ||
		die 'cannot own the guest images projection executable'
	set_guest_file_mode "$images_projection_path" 0755
	"$BUSYBOX" ash -n "$images_projection_path" ||
		die 'guest images projection executable has invalid ash syntax'
}

configure_port_registry() {
	# One loopback port per App, claimed on first deploy and stable for the
	# App's life (D24 family: the name is the identity; the port follows it).
	# The registry is a projection like everything else the host publishes —
	# readable by every tenant, written only through the claim helper, which
	# runs as ajo-ops because deploy is the operator's hand.
	ports_state_dir=$mount_dir/var/lib/ajo-state/ports
	if [ -e "$ports_state_dir" ] || [ -L "$ports_state_dir" ]; then
		die 'guest port registry directory path is already in use'
	fi
	mkdir -m 0755 "$ports_state_dir" ||
		die 'cannot create the guest port registry directory'
	chown 1000:1000 "$ports_state_dir" ||
		die 'cannot own the guest port registry directory'
	set_guest_directory_mode "$ports_state_dir" 0755

	port_claim_path=$mount_dir/usr/local/libexec/ajo/port-claim
	[ ! -L "$port_claim_path" ] ||
		die 'guest port claim helper path is a symlink'
	cat > "$port_claim_path" <<'AJO_PORT_CLAIM'
#!/bin/sh
# port-claim <app>: prints the App's loopback port, claiming the lowest free
# one in the closed range on first ask. A name keeps its port for life —
# stability over density; releasing a port would be a separate, explicit
# decision. 8080 is the base: the first claim (the admin, in practice) lands
# on the port the host's own baked vhost proxies to.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/ports
state_path=$state_dir/ports.tsv
lock_path=$state_dir/.lock
port_base=8080
port_top=8099

app=${1:?usage: port-claim <app>}
# Since environments (D24 family): a name is `<app>` or `<env>.<app>` — one
# dot at most, every dot-separated segment a valid label. This is the gate
# where names are BORN (everything downstream requires an existing claim),
# so the depth cap lives here once.
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'port-claim: invalid app name\n' >&2
		exit 1
		;;
esac
case ${app#*.} in
	*.*)
		printf 'port-claim: at most one dot -- an environment of an environment is not a name\n' >&2
		exit 1
		;;
esac
[ -d "$state_dir" ] || exit 1

# One writer at a time; readers see only whole files (publish is a rename).
exec 9> "$lock_path"
flock 9

claimed=
[ ! -f "$state_path" ] ||
	claimed=$(awk -F '\t' -v app="$app" \
		'$1 == "port" && $2 == app { print $3 }' "$state_path")
if [ -n "$claimed" ]; then
	printf '%s\n' "$claimed"
	exit 0
fi

port=$port_base
while [ "$port" -le "$port_top" ]; do
	taken=
	[ ! -f "$state_path" ] ||
		taken=$(awk -F '\t' -v p="$port" \
			'$1 == "port" && $3 == p { print 1 }' "$state_path")
	[ -n "$taken" ] || break
	port=$((port + 1))
done
[ "$port" -le "$port_top" ] || {
	printf 'port-claim: the port range is exhausted\n' >&2
	exit 1
}

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

rows=
[ ! -f "$state_path" ] ||
	rows=$(awk -F '\t' '$1 == "port"' "$state_path")

registry_temp=$(mktemp "$state_dir/.ajo.ports.XXXXXX")
{
	printf 'schema\tajo.ports.state/v1\n'
	printf 'generated\t%s\n' "$generated"
	printf 'result\tready\n'
	printf 'reason\t\n'
	[ -z "$rows" ] || printf '%s\n' "$rows"
	printf 'port\t%s\t%s\n' "$app" "$port"
} > "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
chmod 0644 "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
mv -f -- "$registry_temp" "$state_path"

printf '%s\n' "$port"
AJO_PORT_CLAIM
	chown 0:0 "$port_claim_path" ||
		die 'cannot own the guest port claim helper'
	set_guest_file_mode "$port_claim_path" 0755
	"$BUSYBOX" ash -n "$port_claim_path" ||
		die 'guest port claim helper has invalid ash syntax'
}

configure_app_vhost() {
	# The server block an App's name earns (D24: <app>.<host>, derived, never
	# chosen). Root renders it from a FIXED template — no App ever supplies
	# nginx text, the invariant the consolidated design names out loud — and
	# nginx -t judges the candidate before anything is activated; a candidate
	# that fails validation is removed, never reloaded.
	app_vhost_path=$mount_dir/usr/local/libexec/ajo/app-vhost
	[ ! -L "$app_vhost_path" ] ||
		die 'guest app vhost helper path is a symlink'
	cat > "$app_vhost_path" <<'AJO_APP_VHOST'
#!/bin/sh
# app-vhost <app> <port>: render and activate the App's HTTP server block
# for <app>.<hostname>, proxying to its claimed loopback port. Runs as root
# (doas): /etc/nginx belongs to the host, never to a tenant.
set -eu
LC_ALL=C
export LC_ALL

app=${1:?usage: app-vhost <app> <port>}
port=${2:?usage: app-vhost <app> <port>}

case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'app-vhost: invalid app name\n' >&2
		exit 1
		;;
esac
case $port in
	80[8-9][0-9]) ;;
	*)
		printf 'app-vhost: port outside the claimed range\n' >&2
		exit 1
		;;
esac

host_name=$(/bin/busybox cat /etc/hostname 2>/dev/null) || host_name=
case $host_name in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.])
		printf 'app-vhost: the host has no valid name\n' >&2
		exit 1
		;;
esac
app_name=$app.$host_name

# A preview (a dotted name that is not staging) is PRIVATE BY DEFAULT: its
# server blocks carry a guard nginx enforces before the App ever sees a
# request. The guard file holds the secret, 0600 under root's own tree --
# a tenant reading a sibling's secret would be a private preview that is
# not -- and every deploy mints a fresh link: rotation is the revocation.
guard_path=/etc/nginx/ajo-guards/$app_name.conf
preview=
case $app in
	staging.*) ;;
	*.*) preview=yes ;;
esac
if [ -n "$preview" ]; then
	secret=$(/bin/busybox head -c 16 /dev/urandom | /bin/busybox od -An -tx1 |
		/bin/busybox tr -d ' \n')
	case $secret in
		[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
		*)
			printf 'app-vhost: cannot mint a preview secret\n' >&2
			exit 1
			;;
	esac
	guard_temp=$guard_path.ajo
	{
		printf 'set $ajo_preview_grant 0;\n'
		# add_header suppresses an empty value. Only the client that already
		# presented the bearer argument earns the cookie; the default 403 and
		# the public ACME path carry no copy of the secret.
		printf 'set $ajo_preview_cookie "";\n'
		printf 'if ($arg_preview = "%s") { set $ajo_preview_grant 1; set $ajo_preview_cookie "ajo_preview=%s; Path=/; Secure; HttpOnly"; }\n' \
			"$secret" "$secret"
		printf 'if ($cookie_ajo_preview = "%s") { set $ajo_preview_grant 1; }\n' "$secret"
		# The ACME challenge is exempt, judged BEFORE the 403: the guard runs
		# in the server rewrite phase, ahead of location matching, so without
		# this line the CA gets 403 and a preview can never obtain its
		# certificate (live 2026-08-10). The dot is escaped on purpose -- a
		# lax pattern would open the preview to any /Xwell-known/... path.
		# Challenge tokens are public by design; nothing private is exposed.
		printf '%s\n' 'if ($uri ~ "^/\.well-known/acme-challenge/") { set $ajo_preview_grant 1; set $ajo_preview_cookie ""; }'
		printf 'if ($ajo_preview_grant = 0) { return 403; }\n'
		printf 'add_header Set-Cookie $ajo_preview_cookie always;\n'
	} > "$guard_temp" || {
		/bin/busybox rm -f -- "$guard_temp"
		printf 'app-vhost: cannot write the preview guard\n' >&2
		exit 1
	}
	/bin/busybox chmod 0600 "$guard_temp"
	/bin/busybox mv -f -- "$guard_temp" "$guard_path"
fi

vhost_path=/etc/nginx/http.d/30-app-$app.conf
vhost_temp=$vhost_path.ajo

printf '%s\n' \
	"server {" \
	"	listen 80;" \
	"	listen [::]:80;" \
	"	server_name $app_name;" \
	"	limit_conn ajo_per_ip 256;" \
	"	include /etc/nginx/ajo-guards/$app_name.conf*;" \
	"	location /.well-known/acme-challenge/ {" \
	"		alias /var/www/acme/;" \
	"	}" \
	"	location / {" \
	"		proxy_pass http://127.0.0.1:$port;" \
	"		proxy_http_version 1.1;" \
	"		proxy_buffering off;" \
	"		proxy_set_header Host \$host;" \
	"		proxy_set_header X-Forwarded-For \$remote_addr;" \
	"		proxy_set_header X-Forwarded-Proto \$scheme;" \
	"		proxy_connect_timeout 5s;" \
	"		proxy_read_timeout 30s;" \
	"		proxy_intercept_errors on;" \
	"		error_page 502 504 = @absent;" \
	"	}" \
	"	location @absent {" \
	"		return 503;" \
	"	}" \
	"}" > "$vhost_temp" || {
	rm -f -- "$vhost_temp"
	printf 'app-vhost: cannot write the candidate\n' >&2
	exit 1
}
chmod 0644 "$vhost_temp"

# nginx only includes *.conf, so the candidate is invisible until the move —
# and the move is what -t judges: on failure the block is withdrawn whole.
mv -f -- "$vhost_temp" "$vhost_path"
if ! nginx -t >/dev/null 2>&1; then
	rm -f -- "$vhost_path"
	printf 'app-vhost: the rendered block does not validate, removed\n' >&2
	exit 1
fi
nginx -s reload
printf 'app-vhost: %s -> 127.0.0.1:%s\n' "$app_name" "$port"
# The link crosses stdout exactly once, on its way to the person deploying:
# nothing on the host keeps it outside the 0600 guard file.
[ -z "$preview" ] ||
	printf 'preview-link: https://%s/?preview=%s\n' "$app_name" "$secret"
AJO_APP_VHOST
	chown 0:0 "$app_vhost_path" ||
		die 'cannot own the guest app vhost helper'
	set_guest_file_mode "$app_vhost_path" 0755
	"$BUSYBOX" ash -n "$app_vhost_path" ||
		die 'guest app vhost helper has invalid ash syntax'
}

configure_app_launcher() {
	# The ONE way an App container is created on this host. The run flags used to
	# live in deploy.sh; the moment a second caller existed (the ops agent's
	# activate verb) they moved here, into the image, next to the vhost that
	# already names the port -- the image is the authority, and a launcher
	# that two tools each half-copied would drift into two different security
	# postures for the same App. deploy.sh and the agent both exec this.
	# The env-file home the launcher reads secrets from: the operator's, 0700,
	# one <app>.env per App that needs one. Rootless podman reads it as the
	# operator; tenants only ever see their own values, already inside their
	# container.
	app_env_dir=$mount_dir/var/lib/ajo-env
	if [ -e "$app_env_dir" ] || [ -L "$app_env_dir" ]; then
		die 'guest app env directory path is already in use'
	fi
	mkdir -m 0700 "$app_env_dir" ||
		die 'cannot create the guest app env directory'
	chown 1000:1000 "$app_env_dir" ||
		die 'cannot own the guest app env directory'
	set_guest_directory_mode "$app_env_dir" 0700

	backup_coordinator_dir=$mount_dir/var/lib/ajo-bkp
	if [ -e "$backup_coordinator_dir" ] || [ -L "$backup_coordinator_dir" ]; then
		die 'guest backup coordinator directory path is already in use'
	fi
	mkdir -m 0700 "$backup_coordinator_dir" ||
		die 'cannot create the guest backup coordinator directory'
	chown 1000:1000 "$backup_coordinator_dir" ||
		die 'cannot own the guest backup coordinator directory'
	set_guest_directory_mode "$backup_coordinator_dir" 0700

	backup_coordinator_state_dir=$mount_dir/var/lib/ajo-state/bkp
	if [ -e "$backup_coordinator_state_dir" ] ||
		[ -L "$backup_coordinator_state_dir" ]; then
		die 'guest backup coordinator state directory path is already in use'
	fi
	mkdir -m 0755 "$backup_coordinator_state_dir" ||
		die 'cannot create the guest backup coordinator state directory'
	chown 1000:1000 "$backup_coordinator_state_dir" ||
		die 'cannot own the guest backup coordinator state directory'
	set_guest_directory_mode "$backup_coordinator_state_dir" 0755

	launcher_path=$mount_dir/usr/local/libexec/ajo/app-launch
	[ ! -L "$launcher_path" ] ||
		die 'guest app launcher path is a symlink'
	cat > "$launcher_path" <<'AJO_APP_LAUNCH'
#!/bin/sh
# app-launch <app> <image-ref> [--ops | --bkp]
#
# Runs as the operator (rootless podman state is theirs). Every flag here is
# a decision with a test somewhere: loopback publish (a bare -p is the open
# internet), the read-only state mount, the App's own data leaf, the pinned
# k8s-file log with its size cap, the hardening set, and 8080 -- the exact
# port the baked vhost proxies to. --ops adds the typed-channel capability;
# --bkp replaces the tenant mounts with the backup coordinator's three
# windows. Both are caller assertions, never defaults.
set -eu
LC_ALL=C
export LC_ALL

app=${1:?usage: app-launch <app> <image-ref> [--ops | --bkp]}
image=${2:?usage: app-launch <app> <image-ref> [--ops | --bkp]}

case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'app-launch: refusing an invalid app name\n' >&2
		exit 1
		;;
esac
case $image in
	'' | *[!A-Za-z0-9:/._@-]*)
		printf 'app-launch: refusing an invalid image reference\n' >&2
		exit 1
		;;
esac

if [ "$#" -gt 3 ]; then
	case ${3-}:${4-}:$# in
		--ops:--bkp:4 | --bkp:--ops:4)
			printf 'app-launch: --ops and --bkp are mutually exclusive\n' >&2
			exit 1
			;;
	esac
	printf 'app-launch: takes one optional capability flag\n' >&2
	exit 1
fi

ops_mount=
bkp_mount=
state_mount='--mount type=bind,src=/var/lib/ajo-state,dst=/ajo/state,ro=true '
data_mount="--mount type=bind,src=/var/lib/ajo-data/$app,dst=/ajo/data "
case ${3-} in
	'') ;;
	--ops)
		ops_mount="--mount type=bind,src=/var/lib/ajo-ops/requests,dst=/ajo/ops/requests --mount type=bind,src=/var/lib/ajo-logs,dst=/ajo/logs,ro=true "
		;;
	--bkp)
		# The whole data tree, writable: a SQLite reader materializes the WAL
		# index sidecars, and a cleanly closed database has none to read.
		bkp_mount='--mount type=bind,src=/var/lib/ajo-data,dst=/ajo/data --mount type=bind,src=/var/lib/ajo-bkp,dst=/ajo/bkp --mount type=bind,src=/var/lib/ajo-state/bkp,dst=/ajo/state/bkp '
		state_mount=
		data_mount=
		;;
	*)
		printf 'app-launch: the only capability flags are --ops and --bkp\n' >&2
		exit 1
		;;
esac

# An App's secrets arrive as an env file the HOST owns: /var/lib/ajo-env/
# <app>.env, mode 0600, written by the operator's hand over SSH — never
# baked into an image, never crossing the typed channel or a projection.
# Absent is the normal case (most Apps need none); present but wrong-shaped
# is refusal, never a launch running without the secrets it was given.
env_file=/var/lib/ajo-env/$app.env
env_flag=
if [ -e "$env_file" ] || [ -L "$env_file" ]; then
	if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
		printf 'app-launch: the env file for %s is not a regular file\n' "$app" >&2
		exit 1
	fi
	case $(/bin/busybox stat -c %a "$env_file") in
		600) ;;
		*)
			printf 'app-launch: the env file for %s must be mode 0600\n' "$app" >&2
			exit 1
			;;
	esac
	env_flag="--env-file $env_file "
fi

# TRUST_PROXY belongs to the sealed admin deployment, not to an editable App
# env file. Its published port is loopback-only and every nginx proxy block
# overwrites X-Forwarded-For with its socket peer, so no network client can
# supply the address ajo-kit trusts. A direct SSH tunnel is the trusted
# operator boundary.
platform_env=
case $app in
	admin) platform_env='--env TRUST_PROXY=true ' ;;
esac

# The App's loopback port comes from the registry, and only from there: one
# authority, so no caller — deploy, the ops agent's activate — can hand a
# container someone else's port. Inside the container every App listens on
# 8080; the claimed port is the host-side face of it. No claim, no launch:
# deploy claims before it ever calls here.
port=$(awk -F '\t' -v app="$app" \
	'$1 == "port" && $2 == app { print $3 }' \
	/var/lib/ajo-state/ports/ports.tsv 2>/dev/null) || port=
case $port in
	80[8-9][0-9]) ;;
	*)
		printf 'app-launch: no claimed port for %s\n' "$app" >&2
		exit 1
		;;
esac

# Root places this one-shot launcher inside the bounded App parent before
# podman can execute tenant code. The explicit OCI parent independently makes
# a missing seed fail closed when crun tries to place the blocked init process.
if ! doas /usr/local/libexec/ajo/app-boundary prepare "$app" "$$"; then
	printf 'app-launch: cannot prepare the launch boundary for %s\n' "$app" >&2
	exit 1
fi
if ! /bin/busybox awk -F: -v expected="/ajo/$app/.launcher" '
	$1 == "0" && $2 == "" && $3 == expected { found++ }
	END { exit found == 1 ? 0 : 1 }
' /proc/self/cgroup; then
	printf 'app-launch: launcher membership did not land for %s\n' "$app" >&2
	exit 1
fi

# shellcheck disable=SC2086
if container_id=$(podman run -d --name "$app" \
	$env_flag$platform_env$ops_mount$bkp_mount$state_mount$data_mount--log-driver k8s-file \
	--log-opt "path=/var/lib/ajo-logs/$app/ctr.log" \
	--log-opt max-size=4mb \
	--cap-drop=ALL --security-opt=no-new-privileges \
	--read-only --tmpfs /tmp:size=8m \
	--cgroups=no-conmon --cgroup-parent="/ajo/$app" \
	--restart=always \
	-p "127.0.0.1:$port:8080" \
	"$image")
then
	:
else
	printf 'app-launch: podman could not create %s\n' "$app" >&2
	exit 1
fi
if ! doas /usr/local/libexec/ajo/app-boundary verify "$app"; then
	if podman container exists "$app" 2>/dev/null &&
		! podman rm -f "$app" >/dev/null 2>&1
	then
		printf 'app-launch: verification failed and %s could not be removed\n' \
			"$app" >&2
		exit 1
	fi
	if podman container exists "$app" 2>/dev/null; then
		printf 'app-launch: verification failed and %s still exists\n' "$app" >&2
		exit 1
	fi
	printf 'app-launch: launch boundary did not verify for %s; removed\n' "$app" >&2
	exit 1
fi
printf '%s\n' "$container_id"
AJO_APP_LAUNCH
	chown 0:0 "$launcher_path" ||
		die 'cannot own the guest app launcher executable'
	set_guest_file_mode "$launcher_path" 0755
	"$BUSYBOX" ash -n "$launcher_path" ||
		die 'guest app launcher executable has invalid ash syntax'

	resume_path=$mount_dir/usr/local/libexec/ajo/app-resume
	[ ! -L "$resume_path" ] ||
		die 'guest App resume path is a symlink'
	cat > "$resume_path" <<'AJO_APP_RESUME'
#!/bin/sh
# app-resume <app>: start an existing container from a root-seeded one-shot
# launcher. Creation-time cgroup settings stay in the stored OCI config; the
# fresh runtime init still needs its caller inside the delegated App subtree.
set -eu
LC_ALL=C
export LC_ALL
cd /

app=${1:?usage: app-resume <app>}
[ "$#" -eq 1 ] || {
	printf '[ajo] [error] app-resume: takes exactly one App name\n' >&2
	exit 1
}
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf '[ajo] [error] app-resume: refusing an invalid App name\n' >&2
		exit 1
		;;
esac

if ! doas /usr/local/libexec/ajo/app-boundary prepare "$app" "$$"; then
	printf '[ajo] [error] app-resume: cannot prepare %s\n' "$app" >&2
	exit 1
fi
if ! /bin/busybox awk -F: -v expected="/ajo/$app/.launcher" '
	$1 == "0" && $2 == "" && $3 == expected { found++ }
	END { exit found == 1 ? 0 : 1 }
' /proc/self/cgroup; then
	printf '[ajo] [error] app-resume: launcher membership did not land for %s\n' \
		"$app" >&2
	exit 1
fi
if ! podman start "$app" >/dev/null; then
	printf '[ajo] [error] app-resume: podman could not start %s\n' "$app" >&2
	exit 1
fi
if ! doas /usr/local/libexec/ajo/app-boundary verify "$app"; then
	printf '[ajo] [error] app-resume: launch boundary did not verify for %s\n' \
		"$app" >&2
	exit 1
fi
AJO_APP_RESUME
	chown 0:0 "$resume_path" ||
		die 'cannot own the guest App resume executable'
	set_guest_file_mode "$resume_path" 0755
	"$BUSYBOX" ash -n "$resume_path" ||
		die 'guest App resume executable has invalid ash syntax'
}

configure_backup_connect() {
	connect_path=$mount_dir/usr/local/libexec/ajo/backup-connect
	[ ! -L "$connect_path" ] ||
		die 'guest backup connect path is a symlink'
	cat > "$connect_path" <<'AJO_BACKUP_CONNECT'
#!/bin/sh
# backup-connect <image-ref>: the owner's one-shot ceremony that authorizes
# the off-host backup target. It runs the deployed coordinator image's sealed
# /connect entry with only the private backup root mounted: the engine walks
# the device flow, prints the verification URL and user code on this
# terminal, pins the Google account fingerprint, creates or validates the
# sealed root folder, proves the target with one uploaded-and-read-back
# probe, and seals /var/lib/ajo-bkp/drive.tsv. The OAuth client identity
# arrives from the operator-owned env file, never from arguments, so it
# stays out of process listings and shell history.
set -eu
LC_ALL=C
export LC_ALL
cd /

image=${1:?usage: backup-connect <image-ref>}
[ "$#" -eq 1 ] || {
	printf 'backup-connect: takes exactly one image reference\n' >&2
	exit 1
}
case $image in
	'' | *[!A-Za-z0-9:/._@-]*)
		printf 'backup-connect: refusing an invalid image reference\n' >&2
		exit 1
		;;
esac

env_file=/var/lib/ajo-env/bkp.env
if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
	printf 'backup-connect: %s must be a regular file carrying AJO_BKP_CLIENT_ID and AJO_BKP_CLIENT_SECRET\n' "$env_file" >&2
	exit 1
fi
case $(/bin/busybox stat -c %a "$env_file") in
	600) ;;
	*)
		printf 'backup-connect: %s must be mode 0600\n' "$env_file" >&2
		exit 1
		;;
esac
for required in AJO_BKP_CLIENT_ID AJO_BKP_CLIENT_SECRET; do
	if ! grep -q "^$required=." "$env_file"; then
		printf 'backup-connect: %s does not define %s\n' "$env_file" "$required" >&2
		exit 1
	fi
done

# One private mount and nothing else: the ceremony never sees tenant data or
# shared state. The rootfs stays read-only; the sealed record lands through
# the bind. Foreground and interactive-free: the owner only reads the URL
# and code from this terminal and consents elsewhere.
exec /usr/bin/podman run \
	--rm \
	--name bkp-connect \
	--env-file "$env_file" \
	--mount type=bind,src=/var/lib/ajo-bkp,dst=/ajo/bkp \
	--read-only \
	--cap-drop=ALL \
	--security-opt no-new-privileges \
	--entrypoint /bin/ajo-engine \
	"$image" /connect
AJO_BACKUP_CONNECT
	chown 0:0 "$connect_path" ||
		die 'cannot own the guest backup connect executable'
	set_guest_file_mode "$connect_path" 0755
	"$BUSYBOX" ash -n "$connect_path" ||
		die 'guest backup connect executable has invalid ash syntax'

	kit_path=$mount_dir/usr/local/libexec/ajo/backup-kit
	[ ! -L "$kit_path" ] ||
		die 'guest backup kit path is a symlink'
	cat > "$kit_path" <<'AJO_BACKUP_KIT'
#!/bin/sh
# backup-kit: emit the offline recovery kit record on stdout. The kit is
# everything a fresh host needs to reclaim the backup target after total
# loss -- the OAuth client identity, the pinned account fingerprint, the
# root folder ID, the writer public key that verifies pre-loss chains, and
# the age recipient. It deliberately carries no host credential: the
# refresh token dies with the host and a recovered host re-authorizes with
# the same client. The owner staples their age identity to it offline and
# keeps two copies; nothing of the kit stays on this machine.
set -eu
LC_ALL=C
export LC_ALL
cd /

[ "$#" -eq 0 ] || {
	printf 'backup-kit: takes no arguments\n' >&2
	exit 1
}

value() {
	/bin/busybox awk -F '\t' -v wanted="$2" \
		'$1 == wanted && NF == 2 { print $2; found++ } END { exit found != 1 }' "$1"
}

record=/var/lib/ajo-bkp/drive.tsv
if [ -L "$record" ] || [ ! -f "$record" ]; then
	printf 'backup-kit: no sealed drive connection; run backup-connect first\n' >&2
	exit 1
fi
projection=/var/lib/ajo-state/bkp/last.tsv
if [ -L "$projection" ] || [ ! -f "$projection" ]; then
	printf 'backup-kit: the coordinator has not published its projection yet\n' >&2
	exit 1
fi
env_file=/var/lib/ajo-env/bkp.env
if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
	printf 'backup-kit: %s is missing\n' "$env_file" >&2
	exit 1
fi

kit_client_id=$(value "$record" client_id) || {
	printf 'backup-kit: the sealed record names no client identity\n' >&2
	exit 1
}
kit_client_secret=$(value "$record" client_secret) || {
	printf 'backup-kit: the sealed record names no client credential\n' >&2
	exit 1
}
kit_account=$(value "$record" permission_id) || {
	printf 'backup-kit: the sealed record names no account fingerprint\n' >&2
	exit 1
}
kit_root=$(value "$record" root_id) || {
	printf 'backup-kit: the sealed record names no root folder\n' >&2
	exit 1
}
kit_writer=$(value "$projection" writer_public_key_ed25519) || {
	printf 'backup-kit: the projection names no writer public key\n' >&2
	exit 1
}
kit_recipient=$(/bin/busybox sed -n 's/^AJO_BKP_RECIPIENT=//p' "$env_file")
case $kit_recipient in
	age1*) ;;
	*)
		printf 'backup-kit: %s does not define AJO_BKP_RECIPIENT\n' "$env_file" >&2
		exit 1
		;;
esac

printf 'ajo.bkp.kit/v1\n'
printf 'client_id\t%s\n' "$kit_client_id"
printf 'client_secret\t%s\n' "$kit_client_secret"
printf 'permission_id\t%s\n' "$kit_account"
printf 'root_id\t%s\n' "$kit_root"
printf 'writer_public_key_ed25519\t%s\n' "$kit_writer"
printf 'age_recipient\t%s\n' "$kit_recipient"
printf '[ajo] staple your age IDENTITY (never stored on this host) to this record\n' >&2
printf '[ajo] keep two offline copies; a fresh host recovers with backup-connect and the pins above\n' >&2
AJO_BACKUP_KIT
	chown 0:0 "$kit_path" ||
		die 'cannot own the guest backup kit executable'
	set_guest_file_mode "$kit_path" 0755
	"$BUSYBOX" ash -n "$kit_path" ||
		die 'guest backup kit executable has invalid ash syntax'
}

configure_ops_agent() {
	# The write half of the admin channel (D20): a typed agent, never the
	# podman socket and never a shell. Requests arrive on a FIFO that only a
	# deploy can hand to a container -- the bind mount is the capability --
	# and results leave as a projection under ajo-state, riding the exact
	# channel the admin already watches. The agent runs as ajo-ops under
	# supervise-daemon: rootless podman state belongs to the operator. Starts
	# cross to the closed root helper only to prove synchronous containment.
	ops_dir=$mount_dir/var/lib/ajo-ops
	if [ -e "$ops_dir" ] || [ -L "$ops_dir" ]; then
		die 'guest ops directory path is already in use'
	fi
	mkdir -m 0700 "$ops_dir" ||
		die 'cannot create the guest ops directory'
	chown 1000:1000 "$ops_dir" ||
		die 'cannot own the guest ops directory'
	set_guest_directory_mode "$ops_dir" 0700

	ops_state_dir=$mount_dir/var/lib/ajo-state/ops
	if [ -e "$ops_state_dir" ] || [ -L "$ops_state_dir" ]; then
		die 'guest ops results directory path is already in use'
	fi
	mkdir -m 0755 "$ops_state_dir" ||
		die 'cannot create the guest ops results directory'
	chown 1000:1000 "$ops_state_dir" ||
		die 'cannot own the guest ops results directory'
	set_guest_directory_mode "$ops_state_dir" 0755

	ops_agent_path=$mount_dir/usr/local/libexec/ajo/ops-agent
	[ ! -L "$ops_agent_path" ] ||
		die 'guest ops agent path is a symlink'
	cat > "$ops_agent_path" <<'AJO_OPS_AGENT'
#!/bin/sh
# The typed operations agent. One FIFO in, one projection out, a closed verb
# set in between. One request is one TSV line:
#
#     ajo.ops.request/v1 <tab> id <tab> verb <tab> app [<tab> argument]
#
# Everything that is not exactly that -- wrong schema, malformed id, a verb
# outside the set, or an app that is neither a container here nor the `host`
# target reserved for update -- publishes `refused` with its reason and
# executes nothing. No argument this shell received is passed to podman
# without matching a strict pattern first, and the result is published by
# rename so no reader ever sees half of one. Start and restart cross through
# the same closed root boundary app-launch uses; podman state itself remains
# the operator's.
set -u
LC_ALL=C
export LC_ALL

ops_dir=/var/lib/ajo-ops
fifo=$ops_dir/requests
state_dir=/var/lib/ajo-state/ops
result_path=$state_dir/last.tsv
tab=$(printf '\t')

[ -d "$ops_dir" ] || exit 1
[ -d "$state_dir" ] || exit 1

# Created at first start, reused across restarts. 0666 is deliberate and
# bounded: the directory is 0700 ajo-ops, so no other host uid reaches the
# FIFO -- and a container reaches it only when its deploy bind-mounted it,
# which is the capability.
if [ ! -p "$fifo" ]; then
	rm -f -- "$fifo" ||
		exit 1
	mkfifo -m 0666 "$fifo" ||
		exit 1
fi

publish() {
	result_temp=$(mktemp "$state_dir/.ajo.ops.XXXXXX") || return 1
	if ! printf 'schema\tajo.ops.result/v1\ngenerated\t%s\nid\t%s\nverb\t%s\napp\t%s\nstatus\t%s\ndetail\t%s\n' \
		"$(date -u +%s)" "$1" "$2" "$3" "$4" "$5" > "$result_temp" ||
		! chmod 0644 "$result_temp"
	then
		rm -f -- "$result_temp"
		return 1
	fi
	mv -f -- "$result_temp" "$result_path"
}

handle() {
	request=$1

	handle_ifs=$IFS
	IFS=$tab
	set -f
	# shellcheck disable=SC2086
	set -- $request
	set +f
	IFS=$handle_ifs

	schema=${1-}
	id=${2-}
	verb=${3-}
	app=${4-}
	arg=${5-}

	[ "$schema" = 'ajo.ops.request/v1' ] || {
		publish - - - refused schema_unknown
		return 0
	}
	case $id in
		'' | *[!A-Za-z0-9-]*)
			publish - - - refused id_invalid
			return 0
			;;
	esac
	[ "${#id}" -le 64 ] || {
		publish - - - refused id_invalid
		return 0
	}
	case $verb in
		start | stop | restart | remove | activate | update) ;;
		*)
			publish "$id" - - refused verb_unknown
			return 0
			;;
	esac
	case $app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
			publish "$id" "$verb" - refused app_invalid
			return 0
			;;
	esac
	# Arity is part of the verb: activate is the one verb that carries an
	# argument -- a minted version tag, held to exactly that shape (v + a
	# no-leading-zero number) before it goes anywhere near a podman line.
	if [ "$verb" = activate ]; then
		[ "$#" -eq 5 ] || {
			publish "$id" "$verb" "$app" refused arg_missing
			return 0
		}
		arg_body=${arg#v}
		case $arg_body in
			'' | *[!0-9]* | 0*)
				publish "$id" "$verb" "$app" refused arg_invalid
				return 0
				;;
		esac
		[ "$arg" != "$arg_body" ] || {
			publish "$id" "$verb" "$app" refused arg_invalid
			return 0
		}
	else
		[ "$#" -eq 4 ] || {
			publish "$id" "$verb" "$app" refused extra_fields
			return 0
		}
	fi
	if [ "$verb" = update ]; then
		[ "$app" = host ] || {
			publish "$id" "$verb" "$app" refused host_only
			return 0
		}
		# Package fetches ride the network. Bound the whole root operation to
		# five minutes so a stalled repository cannot hold the agent forever.
		update_status=0
		command_output=$(timeout 300 doas \
			/usr/local/libexec/ajo/security-update) || update_status=$?
		command_detail=$(printf '%s\n' "$command_output" | tail -n 1)
		case $command_detail in
			'' | *[!a-z0-9_.-]*)
				publish "$id" "$verb" "$app" failed outcome_missing
				;;
			*)
				if [ "$update_status" -eq 0 ]; then
					publish "$id" "$verb" "$app" ok "$command_detail"
				else
					publish "$id" "$verb" "$app" failed "$command_detail"
				fi
				;;
		esac
		return 0
	fi
	podman container exists "$app" 2>/dev/null || {
		publish "$id" "$verb" "$app" refused container_unknown
		return 0
	}

	if [ "$verb" = activate ]; then
		# Switching versions of something that exists: the image must be a
		# minted version of THIS app, and the container's own mounts say
		# whether it held the ops capability -- the agent copies that fact,
		# it never grants it.
		podman image exists "localhost/$app:$arg" 2>/dev/null || {
			publish "$id" "$verb" "$app" refused image_unknown
			return 0
		}
		previous=$(podman inspect --format '{{.ImageName}}' "$app" 2>/dev/null) ||
			previous=unknown
		mounts=$(podman inspect --format '{{range .Mounts}}{{.Source}} {{end}}' "$app" 2>/dev/null) ||
			mounts=
		ops_flag=
		case $mounts in
			*'/var/lib/ajo-ops/requests'*) ops_flag=--ops ;;
		esac
		# Bare rm, never forced: a running container refuses it, so the only
		# path to activate is stop first -- the same discipline as remove.
		if command_output=$(timeout 60 podman rm "$app" 2>&1) &&
			command_output=$(timeout 120 /usr/local/libexec/ajo/app-launch \
				"$app" "localhost/$app:$arg" $ops_flag 2>&1)
		then
			publish "$id" "$verb" "$app" ok "$arg"
		else
			command_status=$?
			command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-120)
			publish "$id" "$verb" "$app" failed "exit_${command_status} was_${previous##*:} ${command_detail}"
		fi
	else
		# The restart policy is the durable record of the operator's intent
		# (podman's own stopped-by-user bit dies with the boot state): a
		# typed start raises it before starting, a typed stop lowers it
		# after stopping, and the boot hook relaunches exactly the `always`
		# set. Start and restart use a one-shot prepared launcher; restart is
		# deliberately stop followed by resume, never podman's bare restart.
		start_intent_status=0
		if [ "$verb" = start ]; then
			if command_output=$(timeout 60 podman update --restart=always \
				"$app" 2>&1)
			then
				:
			else
				start_intent_status=$?
			fi
		fi
		if [ "$start_intent_status" -ne 0 ]; then
			command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-160)
			publish "$id" "$verb" "$app" failed "intent_exit_${start_intent_status} ${command_detail}"
		else
			lifecycle_status=0
			case $verb in
				start)
					command_output=$(timeout 120 \
						/usr/local/libexec/ajo/app-resume "$app" 2>&1) ||
						lifecycle_status=$?
					;;
				restart)
					if command_output=$(timeout 60 podman stop "$app" 2>&1) &&
						command_output=$(timeout 120 \
							/usr/local/libexec/ajo/app-resume "$app" 2>&1)
					then
						:
					else
						lifecycle_status=$?
					fi
					;;
				stop)
					command_output=$(timeout 60 podman stop "$app" 2>&1) ||
						lifecycle_status=$?
					;;
				remove)
					# Bare rm, never forced: a running container refuses it,
					# preserving the explicit stop-first contract.
					command_output=$(timeout 60 podman rm "$app" 2>&1) ||
						lifecycle_status=$?
					;;
			esac
			if [ "$lifecycle_status" -ne 0 ]; then
				command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-160)
				publish "$id" "$verb" "$app" failed "exit_${lifecycle_status} ${command_detail}"
			else
				intent_status=0
				if [ "$verb" = stop ]; then
					if command_output=$(timeout 60 podman update \
						--restart=no "$app" 2>&1)
					then
						:
					else
						intent_status=$?
					fi
				fi
				if [ "$intent_status" -ne 0 ]; then
					command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-160)
					publish "$id" "$verb" "$app" failed "intent_exit_${intent_status} ${command_detail}"
				else
					publish "$id" "$verb" "$app" ok ''
				fi
			fi
		fi
	fi
	# The state just changed; the projection says so now rather than at the
	# next cron minute. Best-effort: the cron rewrite is the reliability net.
	/usr/local/libexec/ajo/apps-projection || true
	/usr/local/libexec/ajo/images-projection || true
	return 0
}

# The inner loop holds the FIFO open across a burst of lines; EOF -- every
# writer gone -- falls through to the outer loop, which reopens and blocks.
# Idle is a blocked open: zero polling.
while :; do
	while IFS= read -r request_line; do
		[ -n "$request_line" ] || continue
		handle "$request_line"
	done < "$fifo"
done
AJO_OPS_AGENT
	chown 0:0 "$ops_agent_path" ||
		die 'cannot own the guest ops agent executable'
	set_guest_file_mode "$ops_agent_path" 0755
	"$BUSYBOX" ash -n "$ops_agent_path" ||
		die 'guest ops agent executable has invalid ash syntax'

	ops_service_path=$mount_dir/etc/init.d/ajo-ops-agent
	[ ! -L "$ops_service_path" ] ||
		die 'guest ops agent OpenRC service path is a symlink'
	cat > "$ops_service_path" <<'AJO_OPS_AGENT_SERVICE'
#!/sbin/openrc-run

description="Typed operations agent for the admin channel"
supervisor=supervise-daemon
command="/usr/local/libexec/ajo/ops-agent"
command_user="ajo-ops:ajo-ops"

depend() {
	# Everything it touches lives under /var/lib; the network is not among
	# its needs. After first boot so cgroup controllers and the state tree are
	# proven before a typed start can reach the root helper.
	need localmount
	after ajo-first-boot
}
AJO_OPS_AGENT_SERVICE
	set_guest_file_mode "$ops_service_path" 0755
	"$BUSYBOX" ash -n "$ops_service_path" ||
		die 'guest ops agent OpenRC service has invalid ash syntax'
	grep -Fqx 'command_user="ajo-ops:ajo-ops"' "$ops_service_path" ||
		die 'guest ops agent service does not drop to the operator'
}

configure_ingress() {
	# Floor row B6: an unknown Host and a direct-IP request must not select an
	# App. This is the half that can be baked, because it names no hostname: it
	# is the refusal, and first boot renders the vhost that accepts.
	#
	# `return 444` closes the connection without a response line. A 404 would
	# still confirm the host is serving something; 444 says nothing at all.
	#
	# The 443 server carries NO certificate, deliberately. `ssl_reject_handshake`
	# (nginx >= 1.19.4, and this closure has 1.30.4) refuses at the TLS layer, so
	# there is nothing to sign. The alternative -- a self-signed placeholder --
	# would need the openssl CLI generated on the host, and that package is one
	# over a budget that is already at its ceiling.
	ingress_dir=$mount_dir/etc/nginx/http.d
	if [ ! -d "$ingress_dir" ] || [ -L "$ingress_dir" ]; then
		die 'guest nginx site directory is unavailable'
	fi

	# The canonical host has one worker (one vCPU). worker_connections counts
	# client AND upstream sockets, so 1024 bounds the shared ingress while the
	# 2048 descriptor ceiling leaves room for logs, listening sockets and
	# reload overlap. Keep Alpine's main configuration and normalize only the
	# two resource-budget directives it owns.
	nginx_main_path=$mount_dir/etc/nginx/nginx.conf
	nginx_main_temp=$nginx_main_path.ajo
	if [ ! -f "$nginx_main_path" ] || [ -L "$nginx_main_path" ]; then
		die 'guest nginx main configuration is unavailable'
	fi
	if [ -e "$nginx_main_temp" ] || [ -L "$nginx_main_temp" ]; then
		die 'guest nginx resource budget staging path is already in use'
	fi
	nginx_worker_connections_count=$(grep -Ec \
		'^[[:space:]]*worker_connections[[:space:]]+[0-9]+;[[:space:]]*$' \
		"$nginx_main_path") ||
		die 'cannot inspect guest nginx worker connection budget'
	[ "$nginx_worker_connections_count" -eq 1 ] ||
		die 'guest nginx worker connection directive is not unique'
	! grep -Eq '^[[:space:]]*worker_rlimit_nofile[[:space:]]' \
		"$nginx_main_path" ||
		die 'guest nginx main configuration already carries an FD budget'
	awk '
		/^[[:space:]]*worker_connections[[:space:]]+[0-9]+;[[:space:]]*$/ {
			print "\tworker_connections 1024;"
			next
		}
		{ print }
		END { print "worker_rlimit_nofile 2048;" }
	' "$nginx_main_path" > "$nginx_main_temp" ||
		die 'cannot render guest nginx resource budgets'
	chown 0:0 "$nginx_main_temp" ||
		die 'cannot own guest nginx main configuration'
	set_guest_file_mode "$nginx_main_temp" 0644
	mv -f -- "$nginx_main_temp" "$nginx_main_path" ||
		die 'cannot install guest nginx resource budgets'

	# A per-address ceiling is the second boundary around the framework's own
	# SSE ceilings. It is shared by the admin and tenant vhosts: every accepted
	# name uses the same zone, so another hostname cannot bypass the cap. 32
	# leaves ample room for normal browser tabs and concurrent live streams.
	connection_limits_path=$ingress_dir/01-connection-limits.conf
	if [ -e "$connection_limits_path" ] || [ -L "$connection_limits_path" ]; then
		die 'guest nginx connection limit path is already in use'
	fi
	# nginx variable written literally into its configuration.
	# shellcheck disable=SC2016
	printf '%s\n' \
		'limit_conn_zone $binary_remote_addr zone=ajo_per_ip:1m;' \
		'limit_conn_status 429;' > "$connection_limits_path" ||
		die 'cannot write guest nginx connection limits'
	chown 0:0 "$connection_limits_path" ||
		die 'cannot own guest nginx connection limits'
	set_guest_file_mode "$connection_limits_path" 0644
	# nginx's post-install copies its own catch-all here. It has to go, and not
	# for taste: it also declares `listen 80 default_server`, and two of those on
	# one port make nginx refuse to start -- which would take the refusal down
	# with it. It also answers 404, which still confirms the host is serving
	# something. B6 wants nothing at all.
	ingress_shipped=$ingress_dir/default.conf
	if [ -f "$ingress_shipped" ] && [ ! -L "$ingress_shipped" ]; then
		rm -f -- "$ingress_shipped" ||
			die 'cannot remove the shipped guest nginx catch-all'
	fi
	# Anything else in here is unaccounted for, and a stray server block can
	# outrank the default-deny without anyone noticing.
	ingress_stray=$(find "$ingress_dir" -mindepth 1 -maxdepth 1 \
		! -name 01-connection-limits.conf -print) ||
		die 'cannot inspect guest nginx site directory'
	[ -z "$ingress_stray" ] ||
		die 'guest nginx site directory holds an unaccounted file'
	set_guest_directory_mode "$ingress_dir" 0755

	ingress_path=$ingress_dir/00-default.conf
	[ ! -L "$ingress_path" ] ||
		die 'guest nginx default site path is a symlink'
	printf '%s\n' \
		'# Baked by the image builder. First boot adds the vhost that accepts;' \
		'# this one is what everything else gets.' \
		'server {' \
		'	listen 80 default_server;' \
		'	listen [::]:80 default_server;' \
		'	server_name _;' \
		'	return 444;' \
		'}' \
		'' \
		'server {' \
		'	listen 443 ssl default_server;' \
		'	listen [::]:443 ssl default_server;' \
		'	server_name _;' \
		'	ssl_reject_handshake on;' \
		'}' > "$ingress_path" ||
		die 'cannot write guest nginx default site'
	chown 0:0 "$ingress_path" ||
		die 'cannot own guest nginx default site'
	set_guest_file_mode "$ingress_path" 0644

	# The ACME challenge webroot. Created here so first boot never has to make a
	# directory nginx is about to read, and world-readable because nginx serves
	# from it as an unprivileged worker.
	acme_webroot=$mount_dir/var/www/acme
	mkdir -p "$acme_webroot" ||
		die 'cannot create the guest ACME webroot'
	set_guest_directory_mode "$mount_dir/var/www" 0755
	set_guest_directory_mode "$acme_webroot" 0755

	# nginx starts only after ajo-first-boot succeeds, the same way sshd does.
	# That is the floor's "nginx is not enabled until a valid ingress config
	# exists", enforced by OpenRC rather than by hope: first boot renders the
	# vhost and degrades if `nginx -t` fails, and a degraded host never gets
	# here.
	ingress_conf_path=$mount_dir/etc/conf.d/nginx
	[ ! -L "$ingress_conf_path" ] ||
		die 'guest OpenRC nginx configuration path is a symlink'
	printf '%s\n' 'rc_need="ajo-first-boot"' > "$ingress_conf_path" ||
		die 'cannot configure guest OpenRC nginx'
	chown 0:0 "$ingress_conf_path" ||
		die 'cannot own guest OpenRC nginx configuration'
	set_guest_file_mode "$ingress_conf_path" 0644
	grep -Fqx 'rc_need="ajo-first-boot"' "$ingress_conf_path" ||
		die 'guest nginx first-boot dependency is invalid'

	configure_tls_renewal
	inspect_ingress
}

configure_tls_renewal() {
	for tls_command in /usr/bin/acme-client /usr/sbin/nginx; do
		[ -f "$mount_dir$tls_command" ] && [ -x "$mount_dir$tls_command" ] ||
			die "guest TLS command is unavailable: $tls_command"
	done

	# The account key lives here and is the only thing that cannot be
	# regenerated without re-registering, so it is the one 0700 directory.
	acme_state_dir=$mount_dir/etc/acme
	mkdir -p "$acme_state_dir" || die 'cannot create the guest ACME state directory'
	set_guest_directory_mode "$acme_state_dir" 0700
	# The certificate is public; its key is not. acme-client writes both here and
	# sets the key itself, so the directory only has to let nginx traverse it.
	tls_material_dir=$mount_dir/etc/ssl/ajo
	mkdir -p "$tls_material_dir" || die 'cannot create the guest TLS material directory'
	set_guest_directory_mode "$tls_material_dir" 0755

	# The certs projection's home: renew-cert publishes its per-name outcomes
	# here after every run, and the admin alerts on failed rows — or on this
	# file aging past the daily cadence, which means the cron itself died.
	# Root writes it (renewal is root's), every tenant may read it.
	certs_state_dir=$mount_dir/var/lib/ajo-state/certs
	if [ -e "$certs_state_dir" ] || [ -L "$certs_state_dir" ]; then
		die 'guest certs projection directory path is already in use'
	fi
	mkdir -m 0755 "$certs_state_dir" ||
		die 'cannot create the guest certs projection directory'
	set_guest_directory_mode "$certs_state_dir" 0755

	renew_path=$mount_dir/usr/local/libexec/ajo/renew-cert
	[ ! -L "$renew_path" ] || die 'guest renewal path is a symlink'
	cat > "$renew_path" <<'AJO_RENEW_CERT'
#!/bin/sh
# Renew every certificate this host serves under its own name (D26): the
# host's certificate for the admin, and ONE PER App -- independence is the
# point, so one client's handshake never enumerates another client's names
# and one dead challenge never holds the rest hostage. Touch nginx only when
# there is something new.
#
#   renew-cert
#
# It takes no arguments, deliberately. There is one configuration naming one
# authority, and the scheduled hook and a human at the keyboard therefore do the
# same thing. An earlier version took -s for staging and defaulted to production,
# which meant the nightly timer used a path nobody had ever run.
#
# acme-client exits 0 when the certificate changed, 2 when it is still current,
# and 1 when it failed. Those three are the whole design: reload on 0, do nothing
# on 2, and fail loudly on 1 without reloading -- a reload after a failed renewal
# is how a working certificate gets replaced by nothing.
#
# When the set of names changed since the configuration was written, the
# domain block is re-rendered and the issue is FORCED: a new App's name must
# reach the certificate now, not at the next expiry. The authority block is
# never rewritten here -- one authority, one home, preserved verbatim.
set -u

renew_config=/etc/acme-client.conf
[ "$#" -eq 0 ] || {
	printf '[ajo] [error] renew-cert: takes no arguments\n' >&2
	exit 2
}

renew_name=$(/bin/busybox cat /etc/hostname 2>/dev/null) || renew_name=
case $renew_name in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.])
		printf '[ajo] [error] renew-cert: refusing an invalid host name\n' >&2
		exit 1
		;;
esac
[ -f "$renew_config" ] || {
	printf '[ajo] [error] renew-cert: no configuration at %s\n' "$renew_config" >&2
	exit 1
}

renew_cert=/etc/ssl/ajo/$renew_name.pem
renew_key=/etc/ssl/ajo/$renew_name.key
renew_site=/etc/nginx/http.d/20-tls.conf

# Every App this host serves, read from the vhosts root itself rendered
# (fixed templates, never App-supplied text). A name that is not strictly
# one App label under the host is refused loudly instead of skipped: the
# vhost tree carrying a foreign name is corruption worth stopping on, not
# working around.
app_entries=
app_names=
for app_site in /etc/nginx/http.d/30-app-*.conf; do
	[ -f "$app_site" ] || continue
	site_name=$(/bin/busybox awk \
		'$1 == "server_name" { gsub(";", "", $2); print $2; exit }' \
		"$app_site") || site_name=
	site_label=${site_name%".$renew_name"}
	if [ "$site_label" = "$site_name" ]; then
		printf '[ajo] [error] renew-cert: %s names a host it does not belong to\n' \
			"$app_site" >&2
		exit 1
	fi
	case $site_label in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
			printf '[ajo] [error] renew-cert: %s carries an invalid app label\n' \
				"$app_site" >&2
			exit 1
			;;
	esac
	site_port=$(/bin/busybox awk \
		'$1 == "proxy_pass" { gsub(";", "", $2); sub(/.*:/, "", $2); print $2; exit }' \
		"$app_site") || site_port=
	case $site_port in
		80[8-9][0-9]) ;;
		*)
			printf '[ajo] [error] renew-cert: %s proxies a port outside the claimed range\n' \
				"$app_site" >&2
			exit 1
			;;
	esac
	app_names="$app_names $site_name"
	app_entries="$app_entries$site_name $site_port
"
done

# One certificate per name this host serves: the host's own (the admin) and
# one per App -- truly independent, because Apps can belong to different
# clients: no App's handshake enumerates another's names, and no App's
# failed challenge can stall anyone else's renewal. Environments will ride
# their App's certificate when they exist. The desired configuration is one
# domain block per name around the authority block this wrapper must never
# rewrite -- one authority, one home, preserved verbatim.
authority_block=$(/bin/busybox awk \
	'/^authority /, /^}/' "$renew_config") || authority_block=
authority_name=$(printf '%s\n' "$authority_block" |
	/bin/busybox awk 'NR == 1 { print $2 }') || authority_name=
case $authority_name in
	'' | *[!a-z0-9-]*)
		printf '[ajo] [error] renew-cert: the configuration carries no authority to preserve\n' >&2
		exit 1
		;;
esac

renew_config_temp=$renew_config.ajo
{
	printf '%s\n' "$authority_block"
	for domain_name in $renew_name$app_names; do
		printf '\n'
		printf 'domain %s {\n' "$domain_name"
		printf '	domain key "/etc/ssl/ajo/%s.key"\n' "$domain_name"
		printf '	domain full chain certificate "/etc/ssl/ajo/%s.pem"\n' "$domain_name"
		printf '	challengedir "/var/www/acme"\n'
		printf '	sign with %s\n' "$authority_name"
		printf '}\n'
	done
} > "$renew_config_temp" || {
	/bin/busybox rm -f -- "$renew_config_temp"
	printf '[ajo] [error] renew-cert: cannot render the configuration\n' >&2
	exit 1
}
old_config=$(/bin/busybox cat "$renew_config")
new_config=$(/bin/busybox cat "$renew_config_temp")
if [ "$old_config" != "$new_config" ]; then
	if ! /bin/busybox chmod 0600 "$renew_config_temp" ||
		! /bin/busybox chown 0:0 "$renew_config_temp" ||
		! /bin/busybox mv -f "$renew_config_temp" "$renew_config"
	then
		/bin/busybox rm -f -- "$renew_config_temp"
		printf '[ajo] [error] renew-cert: cannot install the configuration\n' >&2
		exit 1
	fi
else
	/bin/busybox rm -f -- "$renew_config_temp"
fi

# One name's block out of one configuration text, for the force decision.
domain_block() {
	printf '%s\n' "$2" | /bin/busybox awk -v d="$1" \
		'$1 == "domain" && $2 == d { f = 1 } f { print } f && /^}/ { exit }'
}

# Per-name renewal, failures isolated: one App's dead challenge must not
# stall the host or its neighbours. A name whose block changed shape while
# a certificate already exists is forced -- the change must land now, not
# at the next expiry; a fresh name needs no forcing, absence does that.
#
# Every attempt also becomes a row of the certs projection: the admin has no
# openssl and no business reading pem files -- what it alerts on is renewal
# FAILING, which precedes any expiry by the whole renewal window.
certs_rows=
record_cert() {
	certs_rows="${certs_rows}cert	$1	$2	$3
"
}
renew_failed=
renew_reload=
for domain_name in $renew_name$app_names; do
	name_force=
	if [ "$old_config" != "$new_config" ] &&
		[ -s "/etc/ssl/ajo/$domain_name.pem" ] &&
		[ "$(domain_block "$domain_name" "$old_config")" != \
			"$(domain_block "$domain_name" "$new_config")" ]
	then
		name_force=-F
	fi
	# shellcheck disable=SC2086
	/usr/bin/acme-client $name_force -f "$renew_config" "$domain_name"
	name_status=$?
	case $name_status in
		2)
			# Current. The overwhelmingly common outcome, and it must be
			# silent enough that a daily log stays readable.
			record_cert "$domain_name" ok current
			;;
		0)
			if [ -s "/etc/ssl/ajo/$domain_name.pem" ] &&
				[ -s "/etc/ssl/ajo/$domain_name.key" ]
			then
				renew_reload=yes
				if [ "$domain_name" = "$renew_name" ]; then
					printf '[ajo] cert-renewed host=%s\n' "$domain_name"
				else
					printf '[ajo] cert-renewed app=%s\n' "$domain_name"
				fi
				record_cert "$domain_name" ok renewed
			else
				printf '[ajo] [error] renew-cert: acme-client reported success with no material\n' >&2
				renew_failed=yes
				record_cert "$domain_name" failed no_material
			fi
			;;
		*)
			printf '[ajo] [error] renew-cert: acme-client failed (%s) for %s\n' \
				"$name_status" "$domain_name" >&2
			renew_failed=yes
			record_cert "$domain_name" failed "acme_status_$name_status"
			;;
	esac
done

# Publish what this run knew, name by name, the moment the attempts are
# done: a site-install failure below must not cost the projection its
# truth. mktemp + mv is the same create-then-rename every projection uses.
# A publish failure is a warning, not a failure of the renewal itself --
# the file then ages, and aging is exactly what the admin alerts on.
certs_state_dir=/var/lib/ajo-state/certs
if [ -d "$certs_state_dir" ]; then
	certs_temp=$(/bin/busybox mktemp "$certs_state_dir/.certs.XXXXXX") || certs_temp=
	if [ -n "$certs_temp" ] && {
		/bin/busybox printf 'schema\tajo.certs.state/v1\ngenerated\t%s\nresult\tready\nreason\t\n%s' \
			"$(/bin/busybox date +%s)" "$certs_rows" > "$certs_temp" &&
		/bin/busybox chmod 0644 "$certs_temp" &&
		/bin/busybox mv -f "$certs_temp" "$certs_state_dir/certs.tsv"
	}; then
		:
	else
		[ -z "$certs_temp" ] || /bin/busybox rm -f -- "$certs_temp"
		printf '[ajo] [warning] renew-cert: could not publish the certs projection\n' >&2
	fi
fi

# The TLS site serves every name whose material actually exists -- a block
# referencing files that are not there stops nginx from starting, which
# would take the plain-HTTP refusal down with it. A name whose issuance
# failed simply stays off :443 until a later run succeeds; nothing existing
# is removed, because a failed renewal never takes anything down.
renew_temp=$renew_site.ajo
: > "$renew_temp" || {
	printf '[ajo] [error] renew-cert: cannot write the TLS site\n' >&2
	exit 1
}
render_tls_block() {
	block_name=$1
	block_port=$2
	# The panel answers one operator, so a tight per-address ceiling costs
	# nothing there. A tenant App answers the public, where an office or a
	# carrier NAT puts many real users behind one address: the same tight
	# ceiling would read as an outage. Both stop a single address from
	# holding the shared ingress.
	block_connections=256
	[ "$block_port" = 8080 ] && block_connections=32
	/bin/busybox printf '%s\n' \
		"server {" \
		"	listen 443 ssl;" \
		"	listen [::]:443 ssl;" \
		"	server_name $block_name;" \
		"	limit_conn ajo_per_ip $block_connections;" \
		"	include /etc/nginx/ajo-guards/$block_name.conf*;" \
		"	ssl_certificate /etc/ssl/ajo/$block_name.pem;" \
		"	ssl_certificate_key /etc/ssl/ajo/$block_name.key;" \
		"	ssl_protocols TLSv1.2 TLSv1.3;" \
		"	ssl_prefer_server_ciphers off;" \
		"	ssl_session_timeout 1d;" \
		"	location / {" \
		"		proxy_pass http://127.0.0.1:$block_port;" \
		"		proxy_http_version 1.1;" \
		"		proxy_buffering off;" \
		"		proxy_set_header Host \$host;" \
		"		proxy_set_header X-Forwarded-For \$remote_addr;" \
		"		proxy_set_header X-Forwarded-Proto \$scheme;" \
		"		proxy_connect_timeout 5s;" \
		"		proxy_read_timeout 30s;" \
		"		proxy_intercept_errors on;" \
		"		error_page 502 504 = @absent;" \
		"	}" \
		"	location @absent {" \
		"		return 503;" \
		"	}" \
		"}" >> "$renew_temp"
}
if [ -s "$renew_cert" ] && [ -s "$renew_key" ]; then
	render_tls_block "$renew_name" 8080
fi
while IFS=' ' read -r site_name site_port; do
	[ -n "$site_name" ] || continue
	if [ -s "/etc/ssl/ajo/$site_name.pem" ] &&
		[ -s "/etc/ssl/ajo/$site_name.key" ]
	then
		render_tls_block "$site_name" "$site_port"
	fi
done <<AJO_TLS_APPS
$app_entries
AJO_TLS_APPS
if [ ! -s "$renew_temp" ]; then
	# No name has material yet: nothing to install, and nothing existing is
	# touched.
	/bin/busybox rm -f -- "$renew_temp"
elif [ -f "$renew_site" ] && /bin/busybox cmp -s "$renew_temp" "$renew_site" &&
	[ -z "$renew_reload" ]
then
	/bin/busybox rm -f -- "$renew_temp"
else
	renew_previous=$renew_site.previous
	if [ -f "$renew_site" ]; then
		/bin/busybox cp "$renew_site" "$renew_previous" || renew_previous=
	else
		renew_previous=
	fi
	/bin/busybox chmod 0644 "$renew_temp"
	/bin/busybox chown 0:0 "$renew_temp"
	/bin/busybox mv -f "$renew_temp" "$renew_site" || {
		printf '[ajo] [error] renew-cert: cannot install the TLS site\n' >&2
		exit 1
	}
	# Validate before reloading, and undo before failing. A bad block that
	# reaches a reload does not degrade TLS -- it stops nginx, and plain HTTP
	# goes with it. Undo means the PREVIOUS site when there was one:
	# last-known-good keeps serving.
	if ! /usr/sbin/nginx -t >/dev/null 2>&1; then
		printf '[ajo] [error] renew-cert: the TLS site does not validate, removing it\n' >&2
		if [ -n "$renew_previous" ]; then
			/bin/busybox mv -f "$renew_previous" "$renew_site"
		else
			/bin/busybox rm -f -- "$renew_site"
		fi
		/usr/sbin/nginx -t >/dev/null 2>&1 ||
			printf '[ajo] [error] renew-cert: nginx is invalid even without it\n' >&2
		exit 1
	fi
	[ -z "$renew_previous" ] || /bin/busybox rm -f -- "$renew_previous"
	if ! /usr/sbin/nginx -s reload >/dev/null 2>&1; then
		printf '[ajo] [error] renew-cert: reload failed\n' >&2
		exit 1
	fi
	renew_reload=done
fi

if [ -n "$renew_failed" ]; then
	[ "$renew_reload" = done ] ||
		printf '[ajo] [error] renew-cert: nginx was NOT reloaded\n' >&2
	exit 1
fi
exit 0
AJO_RENEW_CERT
	chown 0:0 "$renew_path" || die 'cannot own the guest renewal executable'
	set_guest_file_mode "$renew_path" 0755
	"$BUSYBOX" ash -n "$renew_path" ||
		die 'guest renewal executable has invalid ash syntax'

	# alpine-baselayout already ships a root crontab that run-parts
	# /etc/periodic/daily at 02:00, so scheduling costs an executable and no
	# crontab edit at all.
	periodic_dir=$mount_dir/etc/periodic/daily
	[ -d "$periodic_dir" ] && [ ! -L "$periodic_dir" ] ||
		die 'guest periodic daily directory is unavailable'
	periodic_path=$periodic_dir/ajo-renew-cert
	[ ! -L "$periodic_path" ] || die 'guest periodic renewal path is a symlink'
	printf '%s\n' \
		'#!/bin/sh' \
		'# Daily. acme-client only acts inside its renewal window; every other' \
		'# day it exits 2 and this is a no-op.' \
		'exec /usr/local/libexec/ajo/renew-cert' > "$periodic_path" ||
		die 'cannot write the guest periodic renewal hook'
	chown 0:0 "$periodic_path" || die 'cannot own the guest periodic renewal hook'
	set_guest_file_mode "$periodic_path" 0755
}

configure_security_check() {
	# The daily comparison of everything installed against the Alpine
	# Security Database, published as a projection like everything else the
	# host knows. Fail-closed twice over: a source that cannot be fetched or
	# parsed publishes `degraded` with its reason -- never an empty "all
	# clear" -- and the projection aging past a day is itself an alert on
	# the admin side, which covers the run that never happened.
	security_state_dir=$mount_dir/var/lib/ajo-state/security
	if [ -e "$security_state_dir" ] || [ -L "$security_state_dir" ]; then
		die 'guest security projection directory path is already in use'
	fi
	mkdir -m 0755 "$security_state_dir" ||
		die 'cannot create the guest security projection directory'
	set_guest_directory_mode "$security_state_dir" 0755

	security_path=$mount_dir/usr/local/libexec/ajo/security-check
	[ ! -L "$security_path" ] || die 'guest security check path is a symlink'
	cat > "$security_path" <<'AJO_SECURITY_CHECK'
#!/bin/sh
# Compare every installed package against the Alpine Security Database and
# publish what is known: one row per (origin, fixed version, advisory) whose
# fix this host does not carry yet. The verdict engine is apk's own version
# comparison -- reimplementing it in awk is how a checker quietly stops
# checking.
#
#   security-check
#
# Runs daily from /etc/periodic/daily as root. The secdb fetch rides GNU
# wget against the baked CA bundle: an unverified security feed would be
# an oxymoron.
set -u

state_dir=/var/lib/ajo-state/security
installed_db=/lib/apk/db/installed

work=
cleanup() {
	[ -z "$work" ] || /bin/busybox rm -rf -- "$work"
}
trap cleanup EXIT

publish() {
	publish_result=$1
	publish_reason=$2
	publish_rows=${3:-}
	[ -d "$state_dir" ] || {
		printf '[ajo] [warning] security-check: no projection directory\n' >&2
		return 1
	}
	publish_temp=$(/bin/busybox mktemp "$state_dir/.security.XXXXXX") || {
		printf '[ajo] [warning] security-check: cannot stage the projection\n' >&2
		return 1
	}
	{
		/bin/busybox printf 'schema\tajo.security.state/v1\n'
		/bin/busybox printf 'generated\t%s\n' "$(/bin/busybox date +%s)"
		/bin/busybox printf 'result\t%s\n' "$publish_result"
		/bin/busybox printf 'reason\t%s\n' "$publish_reason"
		[ -z "$publish_rows" ] || /bin/busybox cat "$publish_rows"
	} > "$publish_temp" &&
		/bin/busybox chmod 0644 "$publish_temp" &&
		/bin/busybox mv -f "$publish_temp" "$state_dir/security.tsv" || {
		/bin/busybox rm -f -- "$publish_temp"
		printf '[ajo] [warning] security-check: cannot publish the projection\n' >&2
		return 1
	}
}

fail_closed() {
	printf '[ajo] [error] security-check: %s\n' "$2" >&2
	publish degraded "$1" || true
	exit 1
}

release=$(/bin/busybox cat /etc/alpine-release 2>/dev/null) || release=
case $release in
	[0-9]*.[0-9]*.[0-9]*) secdb_branch=v${release%.*} ;;
	*) fail_closed release_unknown "cannot derive a secdb branch from '$release'" ;;
esac

work=$(/bin/busybox mktemp -d /tmp/ajo-security.XXXXXX) ||
	fail_closed workspace_unavailable 'cannot create a workspace'

# Verified TLS, hard timeout, both feeds -- a missing half would silently
# blind the check to every package the other half covers.
for secdb_feed in main community; do
	/usr/bin/wget -q -T 30 -t 2 -O "$work/$secdb_feed.json" \
		"https://secdb.alpinelinux.org/$secdb_branch/$secdb_feed.json" ||
		fail_closed source_unreachable "cannot fetch $secdb_feed.json for $secdb_branch"
	[ -s "$work/$secdb_feed.json" ] ||
		fail_closed source_unreachable "$secdb_feed.json arrived empty"
done

# What this host runs, keyed by ORIGIN: secfixes are recorded against the
# source package, and a subpackage inherits its origin's fate.
/bin/busybox awk '
	/^P:/ { pkg = substr($0, 3) }
	/^V:/ { ver = substr($0, 3) }
	/^o:/ { org = substr($0, 3) }
	/^$/ {
		if (pkg != "" && ver != "") print (org != "" ? org : pkg) "\t" ver
		pkg = ""; ver = ""; org = ""
	}
	END { if (pkg != "" && ver != "") print (org != "" ? org : pkg) "\t" ver }
' "$installed_db" | LC_ALL=C /bin/busybox sort -u > "$work/installed.tsv" ||
	fail_closed manifest_unreadable 'cannot read the installed database'
[ -s "$work/installed.tsv" ] ||
	fail_closed manifest_unreadable 'the installed database yielded nothing'

# The secdb, reduced to rows of name, fixed version, advisory. The version
# key "0" is the database's word for "does not apply here" and is skipped.
# Zero rows out of a real secdb is a parse failure, never a clean bill.
/bin/busybox awk '
	BEGIN { RS = "\"pkg\":\\{\"name\":\"" }
	NR > 1 {
		name = $0
		sub(/".*/, "", name)
		if (name == "") next
		if (!match($0, /"secfixes":\{/)) next
		rest = substr($0, RSTART + RLENGTH)
		end = index(rest, "}")
		if (end) rest = substr(rest, 1, end - 1)
		n = split(rest, groups, /\]/)
		for (i = 1; i <= n; i++) {
			group = groups[i]
			if (!match(group, /"[^"]+":\[/)) continue
			ver = substr(group, RSTART + 1)
			sub(/":\[.*/, "", ver)
			if (ver == "0") continue
			cves = substr(group, RSTART + RLENGTH)
			m = split(cves, list, /,/)
			for (j = 1; j <= m; j++) {
				cve = list[j]
				gsub(/["[:space:]]/, "", cve)
				if (cve != "") print name "\t" ver "\t" cve
			}
		}
	}
' "$work/main.json" "$work/community.json" > "$work/fixes.tsv" ||
	fail_closed source_unparseable 'cannot reduce the security database'
[ -s "$work/fixes.tsv" ] ||
	fail_closed source_unparseable 'the security database yielded no fixes'

# Only the fixes for origins this host actually runs reach the verdict
# loop; the loop then asks apk itself how the versions compare.
/bin/busybox awk -F '\t' '
	NR == FNR { installed[$1] = $2; next }
	($1 in installed) { print $1 "\t" installed[$1] "\t" $2 "\t" $3 }
' "$work/installed.tsv" "$work/fixes.tsv" > "$work/relevant.tsv"

: > "$work/findings.tsv"
while IFS='	' read -r hit_name hit_installed hit_fixed hit_cve; do
	relation=$(/sbin/apk version -t "$hit_installed" "$hit_fixed" 2>/dev/null) ||
		relation=
	[ "$relation" = '<' ] || continue
	/bin/busybox printf 'finding\t%s\t%s\t%s\t%s\n' \
		"$hit_name" "$hit_installed" "$hit_fixed" "$hit_cve" >> "$work/findings.tsv"
done < "$work/relevant.tsv"
LC_ALL=C /bin/busybox sort -u "$work/findings.tsv" > "$work/findings.sorted.tsv"

finding_count=$(/bin/busybox grep -c '' "$work/findings.sorted.tsv") || finding_count=0
if [ "$finding_count" -gt 0 ]; then
	printf '[ajo] security-check: %s known vulnerabilities with fixes available\n' \
		"$finding_count"
else
	printf '[ajo] security-check: no known vulnerabilities against %s\n' "$secdb_branch"
fi
publish ready '' "$work/findings.sorted.tsv" || exit 1
exit 0
AJO_SECURITY_CHECK
	chown 0:0 "$security_path" ||
		die 'cannot own the guest security check executable'
	set_guest_file_mode "$security_path" 0755
	"$BUSYBOX" ash -n "$security_path" ||
		die 'guest security check executable has invalid ash syntax'

	security_update_path=$mount_dir/usr/local/libexec/ajo/security-update
	[ ! -L "$security_update_path" ] ||
		die 'guest security update path is a symlink'
	cat > "$security_update_path" <<'AJO_SECURITY_UPDATE'
#!/bin/sh
# Apply only the fixed package versions named by the ready security
# projection. This is the live interim between sealed image releases: the
# next image still reconciles the durable package set from its reviewed lock.
set -u

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

state_path=/var/lib/ajo-state/security/security.tsv
tab=$(printf '\t')
packages_path=

log() {
	printf '[ajo] %s\n' "$*"
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

warning() {
	printf '[ajo] [warning] %s\n' "$*" >&2
}

fail() {
	error "security-update: $1"
	exit 1
}

# Invoked by the EXIT trap.
# shellcheck disable=SC2329
cleanup() {
	[ -z "$packages_path" ] || /bin/busybox rm -f -- "$packages_path"
}
trap cleanup EXIT

valid_package() {
	case $1 in
		'' | -* | *[!a-z0-9._+-]*) return 1 ;;
		*) return 0 ;;
	esac
}

valid_version() {
	version_value=$1
	case $version_value in
		'' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) return 1 ;;
	esac
	version_base=${version_value%-r*}
	version_revision=${version_value##*-r}
	[ "$version_base" != "$version_value" ] || return 1
	case $version_base in
		'' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]* | *[._-]) return 1 ;;
	esac
	case $version_revision in
		'' | *[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

[ -e "$state_path" ] ||
	fail "security projection is missing: $state_path"
[ -f "$state_path" ] ||
	fail "security projection is not a regular file: $state_path"
[ -r "$state_path" ] ||
	fail "security projection is unreadable: $state_path"
exec 3< "$state_path" ||
	fail "security projection is unreadable: $state_path"
IFS= read -r projection_schema <&3 ||
	fail 'security projection has no schema row'
expected_schema=$(printf 'schema\tajo.security.state/v1')
[ "$projection_schema" = "$expected_schema" ] ||
	fail "security projection schema is invalid: '$projection_schema'"

packages_path=$(/bin/busybox mktemp /tmp/ajo-security-update.XXXXXX) ||
	fail 'cannot stage the package set'
seen_packages=
package_count=0
line_number=1
while IFS= read -r projection_row <&3 || [ -n "$projection_row" ]; do
	line_number=$((line_number + 1))
	case $line_number in
		2)
			generated_prefix=generated$tab
			case $projection_row in
				"$generated_prefix"*) generated=${projection_row#"$generated_prefix"} ;;
				*) fail 'security projection row 2 is not generated' ;;
			esac
			case $generated in
				'' | *[!0-9]*) fail 'security projection generated value is invalid' ;;
			esac
			;;
		3)
			result_prefix=result$tab
			case $projection_row in
				"$result_prefix"*) projection_result=${projection_row#"$result_prefix"} ;;
				*) fail 'security projection row 3 is not result' ;;
			esac
			case $projection_result in
				*"$tab"*) fail 'security projection result row has extra fields' ;;
			esac
			[ "$projection_result" = ready ] ||
				fail "security projection result is '$projection_result', expected ready"
			;;
		4)
			reason_prefix=reason$tab
			case $projection_row in
				"$reason_prefix"*) projection_reason=${projection_row#"$reason_prefix"} ;;
				*) fail 'security projection row 4 is not reason' ;;
			esac
			case $projection_reason in
				*"$tab"*) fail 'security projection reason row has extra fields' ;;
			esac
			;;
		*)
			row_ifs=$IFS
			IFS=$tab
			set -f
			# shellcheck disable=SC2086
			set -- $projection_row
			set +f
			IFS=$row_ifs
			[ "$#" -eq 5 ] && [ "$1" = finding ] ||
				fail "security projection finding row $line_number is malformed"
			package=$2
			installed=$3
			fixed=$4
			cve=$5
			: "$installed" "$cve"
			valid_package "$package" ||
				fail "security projection finding row $line_number has invalid package '$package'"
			valid_version "$fixed" ||
				fail "security projection finding row $line_number has invalid fixed version '$fixed'"
			case " $seen_packages " in
				*" $package "*) continue ;;
			esac
			seen_packages="$seen_packages $package"
			/bin/busybox printf '%s\t%s\n' "$package" "$fixed" >> "$packages_path" ||
				fail 'cannot stage the package set'
			package_count=$((package_count + 1))
			;;
	esac
done
exec 3<&-
[ "$line_number" -ge 4 ] ||
	fail "security projection is truncated after row $line_number"

if [ "$package_count" -eq 0 ]; then
	printf 'no_findings\n'
	exit 0
fi

nginx_updated=false
reboot_recommended=false
applied_count=0
while IFS="$tab" read -r package fixed; do
	log "security-update: applying $package >= $fixed"
	if apk add --no-progress "$package>=$fixed"; then
		applied_count=$((applied_count + 1))
	else
		apk_status=$?
		error "security-update: apk failed for $package >= $fixed with exit $apk_status"
		# Package names may contain '+', but result detail tokens may not.
		outcome_package=$(printf '%s' "$package" | /bin/busybox tr '+' '-')
		printf 'failed_%s\n' "$outcome_package"
		exit "$apk_status"
	fi
	case $package in
		nginx) nginx_updated=true ;;
	esac
	case $package in
		musl | busybox | openrc | linux-virt | apk-tools)
			reboot_recommended=true
			;;
	esac
done < "$packages_path"

restart_failed=false
if [ "$nginx_updated" = true ]; then
	if rc-service nginx restart; then
		log 'security-update: restarted nginx'
	else
		restart_status=$?
		error "security-update: nginx restart failed with exit $restart_status"
		restart_failed=true
	fi
fi

if /usr/local/libexec/ajo/security-check; then
	:
else
	warning 'security-update: security re-check failed; the daily run will retry'
fi

if [ "$restart_failed" = true ]; then
	printf 'failed_nginx_restart\n'
	exit 1
fi
if [ "$reboot_recommended" = true ]; then
	printf 'applied_%s_reboot_recommended\n' "$applied_count"
else
	printf 'applied_%s\n' "$applied_count"
fi
exit 0
AJO_SECURITY_UPDATE
	chown 0:0 "$security_update_path" ||
		die 'cannot own the guest security update executable'
	set_guest_file_mode "$security_update_path" 0755
	"$BUSYBOX" ash -n "$security_update_path" ||
		die 'guest security update executable has invalid ash syntax'

	security_periodic_path=$mount_dir/etc/periodic/daily/ajo-security-check
	[ ! -L "$security_periodic_path" ] ||
		die 'guest periodic security path is a symlink'
	printf '%s\n' \
		'#!/bin/sh' \
		'# Daily. Publishes the security projection; the admin alerts on its' \
		'# findings, and on this file aging -- a run that never happened.' \
		'exec /usr/local/libexec/ajo/security-check' > "$security_periodic_path" ||
		die 'cannot write the guest periodic security hook'
	chown 0:0 "$security_periodic_path" ||
		die 'cannot own the guest periodic security hook'
	set_guest_file_mode "$security_periodic_path" 0755
}

inspect_ingress() {
	guest_nginx_main=$mount_dir/etc/nginx/nginx.conf
	if [ ! -f "$guest_nginx_main" ] || [ -L "$guest_nginx_main" ]; then
		die 'guest nginx main configuration is unavailable'
	fi
	guest_nginx_main_state=$(stat -c '%u:%g:%a' -- "$guest_nginx_main") ||
		die 'cannot inspect guest nginx main configuration'
	[ "$guest_nginx_main_state" = '0:0:644' ] ||
		die 'guest nginx main configuration has invalid ownership or mode'
	[ "$(grep -Ec '^[[:space:]]*worker_connections 1024;$' \
		"$guest_nginx_main")" -eq 1 ] ||
		die 'guest nginx worker connection budget is invalid'
	[ "$(grep -Fxc 'worker_rlimit_nofile 2048;' "$guest_nginx_main")" -eq 1 ] ||
		die 'guest nginx worker FD budget is invalid'

	guest_limits_path=$mount_dir/etc/nginx/http.d/01-connection-limits.conf
	if [ ! -f "$guest_limits_path" ] || [ -L "$guest_limits_path" ]; then
		die 'guest nginx connection limits are unavailable'
	fi
	guest_limits_state=$(stat -c '%u:%g:%a' -- "$guest_limits_path") ||
		die 'cannot inspect guest nginx connection limits'
	[ "$guest_limits_state" = '0:0:644' ] ||
		die 'guest nginx connection limits have invalid ownership or mode'
	awk '
		NR == 1 {
			valid = $0 == "limit_conn_zone $binary_remote_addr zone=ajo_per_ip:1m;"
		}
		NR == 2 { valid = valid && $0 == "limit_conn_status 429;" }
		END { exit NR == 2 && valid ? 0 : 1 }
	' "$guest_limits_path" ||
		die 'guest nginx connection limits are invalid'

	guest_ingress_path=$mount_dir/etc/nginx/http.d/00-default.conf
	if [ ! -f "$guest_ingress_path" ] || [ -L "$guest_ingress_path" ]; then
		die 'guest nginx default site is unavailable'
	fi
	guest_ingress_state=$(stat -c '%u:%g:%a' -- "$guest_ingress_path") ||
		die 'cannot inspect guest nginx default site'
	[ "${guest_ingress_state%:*}" = '0:0' ] ||
		die 'guest nginx default site ownership is invalid'
	[ "${guest_ingress_state##*:}" = '644' ] ||
		die 'guest nginx default site mode is invalid'
	for guest_ingress_directive in \
		'listen 80 default_server;' \
		'return 444;' \
		'listen 443 ssl default_server;' \
		'ssl_reject_handshake on;'
	do
		grep -Fq "$guest_ingress_directive" "$guest_ingress_path" ||
			die "guest nginx default site omits: $guest_ingress_directive"
	done
	# A shipped image must not name a hostname: the vhost that accepts belongs to
	# first boot, which learns the name from the metadata service.
	! grep -Eq 'server_name[[:space:]]+[^_;]' "$guest_ingress_path" ||
		die 'guest nginx default site names a hostname before first boot'
	# And it must not reference a certificate. Referencing one that does not
	# exist makes nginx refuse to start at all.
	! grep -Eq 'ssl_certificate' "$guest_ingress_path" ||
		die 'guest nginx default site references a certificate'
	# Two `default_server` declarations on one port stop nginx from starting.
	# nginx ships a catch-all of its own, so this is a live failure mode, not a
	# hypothetical one.
	guest_ingress_dir=$mount_dir/etc/nginx/http.d
	guest_ingress_extra=$(
		find "$guest_ingress_dir" -mindepth 1 -maxdepth 1 \
			! -name 00-default.conf \
			! -name 01-connection-limits.conf -print
	) || die 'cannot inspect guest nginx site directory'
	[ -z "$guest_ingress_extra" ] ||
		die 'guest nginx site directory holds a second site definition'
}

configure_podman_runroot() {
	# Found by the cgroups experiment (2026-08-08): rootless podman parks its
	# boot-scoped state -- runroot, the libpod tmp with its boot-ID cache,
	# and the rootless pause pid -- under /tmp/storage-run-1000, and this
	# image's /tmp survives reboots, so after ANY reboot podman refused to
	# run ("boot ID differs") until someone deleted the stale cache by hand.
	# Config overrides were tried and rejected: the pause-pid path is
	# HARDCODED past containers.conf (measured -- /tmp/storage-run-1000 came
	# back with both overrides in place), and half-moved state is two
	# environments disagreeing about where podman lives. So the whole corner
	# dies with the boot instead, by this hook's hand: everything under it
	# is boot-scoped by podman's own design, and a fresh boot starting from
	# nothing is exactly the tmpfs semantics /tmp failed to provide.
	podman_run_hook=$mount_dir/etc/local.d/podman-run.start
	[ ! -L "$podman_run_hook" ] ||
		die 'guest podman runroot hook path is a symlink'
	cat > "$podman_run_hook" <<'AJO_PODMAN_RUN'
#!/bin/sh
set -eu
rm -rf /tmp/storage-run-1000
AJO_PODMAN_RUN
	chown 0:0 "$podman_run_hook" ||
		die 'cannot own the guest podman runroot hook'
	set_guest_file_mode "$podman_run_hook" 0755
	"$BUSYBOX" ash -n "$podman_run_hook" ||
		die 'guest podman runroot hook has invalid ash syntax'

	# The other half of surviving a reboot: nothing relaunched the Apps (the
	# other cgroups-experiment finding). The restart POLICY is the durable
	# record of the operator's intent -- the launcher marks every App
	# `always`, the agent's typed stop lowers it to `no` and its typed start
	# raises it back -- because podman's own stopped-by-user bit rides the
	# boot-scoped state this image deliberately clears. This hook, which
	# must run AFTER podman-run.start (an ordering local.d grants lexically
	# and these names preserve), starts what the policy says: a typed stop
	# stays stopped across the reboot; a crash or an unrecorded kill comes
	# back.
	app_restart_hook=$mount_dir/etc/local.d/restart-apps.start
	[ ! -L "$app_restart_hook" ] ||
		die 'guest App restart hook path is a symlink'
	cat > "$app_restart_hook" <<'AJO_RESTART_APPS'
#!/bin/sh
set -eu
cd /
restart_apps=$(su -s /bin/ash ajo-ops -c \
	"podman ps -a --filter restart-policy=always --format '{{.Names}}'")
for restart_app in $restart_apps; do
	case $restart_app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) exit 1 ;;
	esac
	if ! su -s /bin/ash ajo-ops -c \
		"exec /usr/local/libexec/ajo/app-resume '$restart_app'" >/dev/null
	then
		printf '[ajo] [error] restart-apps: cannot resume %s inside its boundary\n' \
			"$restart_app" >&2
		exit 1
	fi
done
AJO_RESTART_APPS
	chown 0:0 "$app_restart_hook" ||
		die 'cannot own the guest App restart hook'
	set_guest_file_mode "$app_restart_hook" 0755
	"$BUSYBOX" ash -n "$app_restart_hook" ||
		die 'guest App restart hook has invalid ash syntax'
}

configure_resource_boundaries() {
	# One root-owned contract for cgroup placement, project quotas and
	# filesystem headroom.
	# The operator may invoke the helper through doas, but its verbs and App
	# names are closed before any value reaches a root-owned path or command.
	resource_config=$mount_dir/etc/ajo-resource-limits.conf
	[ ! -L "$resource_config" ] ||
		die 'guest resource limit configuration path is a symlink'
	cat > "$resource_config" <<'AJO_RESOURCE_LIMITS'
# 256 MiB lets one App use half of the canonical 512 MiB host, preserving the host half.
AJO_APP_MEMORY_MAX=268435456
# 50% of one vCPU leaves an equal scheduler share for nginx, admin and host work.
AJO_APP_CPU_MAX='50000 100000'
# 128 processes is ample for one normal App and terminates a fork bomb early.
AJO_APP_PIDS_MAX=128
# Project IDs 108080..108099 follow the App's durable claimed port.
AJO_APP_PROJECT_ID_BASE=100000
# Each App data leaf may consume at most 512 MiB and 50,000 inodes.
AJO_APP_QUOTA_KIB=524288
AJO_APP_QUOTA_INODES=50000
# The backup tree has one reserved project outside the App range.
AJO_BACKUP_PROJECT_ID=200000
# Backups may consume at most 2 GiB and 8,192 inodes in total.
AJO_BACKUP_QUOTA_KIB=2097152
AJO_BACKUP_QUOTA_INODES=8192
# 512 MiB stays unavailable to tenants and backups for host control-plane writes.
AJO_HOST_FREE_KIB_FLOOR=524288
# 8,192 free inodes preserve projections, certificates, logs and the admin database.
AJO_HOST_FREE_INODE_FLOOR=8192
# A deploy reserves another 512 MiB for the arriving archive and loaded image layers.
AJO_DEPLOY_WRITE_KIB_HEADROOM=524288
# A deploy may unpack a dependency-rich image, so it reserves 16,384 extra inodes.
AJO_DEPLOY_WRITE_INODE_HEADROOM=16384
# A backup reserves 576 MiB: one 512 MiB leaf plus tar and gzip expansion overhead.
AJO_BACKUP_WRITE_KIB_HEADROOM=589824
# One archive and checksum need few entries; 128 covers staging and cleanup safely.
AJO_BACKUP_WRITE_INODE_HEADROOM=128
AJO_RESOURCE_LIMITS
	chown 0:0 "$resource_config" ||
		die 'cannot own the guest resource limit configuration'
	set_guest_file_mode "$resource_config" 0644

	storage_state_dir=$mount_dir/var/lib/ajo-state/storage
	if [ -e "$storage_state_dir" ] || [ -L "$storage_state_dir" ]; then
		die 'guest storage projection directory path is already in use'
	fi
	mkdir -m 0755 "$storage_state_dir" ||
		die 'cannot create the guest storage projection directory'
	set_guest_directory_mode "$storage_state_dir" 0755

	boundary_path=$mount_dir/usr/local/libexec/ajo/app-boundary
	[ ! -L "$boundary_path" ] ||
		die 'guest App resource boundary path is a symlink'
	cat > "$boundary_path" <<'AJO_APP_BOUNDARY'
#!/bin/sh
# app-boundary initialize
# app-boundary floor deploy|backup
# app-boundary prepare <app> <launcher-pid>
# app-boundary verify <app>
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
printf '%s\n' "$AJO_APP_CPU_MAX" | /bin/busybox awk '
	NF == 2 && $1 ~ /^[1-9][0-9]*$/ && $2 ~ /^[1-9][0-9]*$/ { valid = 1 }
	END { exit valid ? 0 : 1 }
' || {
	printf '[ajo] [error] app-boundary: invalid CPU limit configuration\n' >&2
	exit 1
}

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

verb=${1:?usage: app-boundary initialize | floor deploy|backup | prepare <app> <launcher-pid> | verify <app>}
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
		check_floor initialize || {
			printf '[ajo] [error] app-boundary: host storage floor is unavailable\n' >&2
			exit 1
		}
		printf '[ajo] resource-boundaries-ready cgroup=memory,cpu,pids quota=project storage_floor=measured\n'
		;;
	floor)
		[ "$#" -eq 2 ] || exit 1
		case $2 in deploy | backup) ;; *) exit 1 ;; esac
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
AJO_APP_BOUNDARY
	chown 0:0 "$boundary_path" ||
		die 'cannot own the guest App resource boundary executable'
	set_guest_file_mode "$boundary_path" 0755
	"$BUSYBOX" ash -n "$boundary_path" ||
		die 'guest App resource boundary executable has invalid ash syntax'
}

configure_containment() {
	# app-launch owns the synchronous precondition; this root sweep only proves
	# that it still holds. Drift stops the App and is published as failure. A
	# post-exec migration cannot recreate a launch-time guarantee.
	contain_state_dir=$mount_dir/var/lib/ajo-state/contain
	if [ -e "$contain_state_dir" ] || [ -L "$contain_state_dir" ]; then
		die 'guest containment state directory path is already in use'
	fi
	# Root writes this projection (the sweep runs from root's crontab); the
	# admin only ever reads it through the read-only /ajo/state mount.
	mkdir -m 0755 "$contain_state_dir" ||
		die 'cannot create the guest containment state directory'
	set_guest_directory_mode "$contain_state_dir" 0755

	contain_path=$mount_dir/usr/local/libexec/ajo/contain-apps
	[ ! -L "$contain_path" ] || die 'guest containment sweep path is a symlink'
	cat > "$contain_path" <<'AJO_CONTAIN_APPS'
#!/bin/sh
# contain-apps: re-prove every running App's cgroup under
# /sys/fs/cgroup/ajo/<name>. Runs as root from /etc/crontabs/root, once a
# minute, idempotent. app-boundary reads back memory.max, cpu.max, pids.max,
# topology and process membership without repairing drift. EVERY run publishes
# its outcome to /var/lib/ajo-state/contain/last.tsv -- cron discards stderr, so a sweep
# that only complained there was a silent pass wearing a loud costume: the
# 2026-08-10 live reboot ran blind for nine minutes and nothing said so.
# The projection is what the watchdog alerts on, by staleness or by result.
set -u
LC_ALL=C
export LC_ALL
# crond runs root jobs from /root, which the operator cannot even stand in:
# busybox su dies on "cannot chdir to /root" before podman ever runs. The
# sweep asks nothing of its working directory — pin it somewhere everyone
# can be (live capture, 2026-08-10 evening).
cd /

contain_state_dir=/var/lib/ajo-state/contain
boundary=/usr/local/libexec/ajo/app-boundary

# Rename-published like every projection; last-wins, readers never see a
# torn file. Root writes it, the admin reads it through /ajo/state.
publish() {
	/bin/busybox mkdir -p "$contain_state_dir" || return 1
	contain_temp=$contain_state_dir/.last.tsv.$$
	# A failed chmod or rename also enters the cleanup arm.
	# shellcheck disable=SC2015
	{
		printf 'schema\tajo.contain.state/v1\n'
		printf 'generated\t%s\n' "$(/bin/busybox date +%s)"
		printf 'result\t%s\n' "$1"
		printf 'reason\t%s\n' "$2"
		printf 'contained\t%s\n' "$3"
	} > "$contain_temp" &&
		/bin/busybox chmod 0644 "$contain_temp" &&
		/bin/busybox mv -f -- "$contain_temp" "$contain_state_dir/last.tsv" || {
		/bin/busybox rm -f -- "$contain_temp"
		return 1
	}
}

[ -x "$boundary" ] || { publish failed helper_unavailable 0; exit 1; }

# Rootless containers are the operator's; root asks podman itself, through
# the operator, and validates every answer before trusting it near a write.
# A failed listing is a failed SWEEP: nothing was contained and the
# projection says so -- never an empty list mistaken for an empty host.
app_names=$(/bin/busybox su -s /bin/ash ajo-ops -c \
	"podman ps --format '{{.Names}}'" 2>/dev/null) || {
	printf '[ajo] [error] contain-apps: cannot list containers through the operator\n' >&2
	publish failed operator_listing_failed 0
	exit 1
}

sweep_failed=
failure_reason=
contained=0
for app_name in $app_names; do
	case $app_name in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
			sweep_failed=yes
			failure_reason=container_name_invalid
			continue
			;;
	esac
	if ! "$boundary" verify "$app_name"; then
		printf '[ajo] [error] contain-apps: the boundary drifted for %s\n' \
			"$app_name" >&2
		sweep_failed=yes
		failure_reason=boundary_did_not_land
		continue
	fi
	contained=$((contained + 1))
done
if [ -n "$sweep_failed" ]; then
	publish failed "$failure_reason" "$contained"
	exit 1
fi
publish ok '' "$contained" || exit 1
exit 0
AJO_CONTAIN_APPS
	chown 0:0 "$contain_path" ||
		die 'cannot own the guest containment sweep executable'
	set_guest_file_mode "$contain_path" 0755
	"$BUSYBOX" ash -n "$contain_path" ||
		die 'guest containment sweep has invalid ash syntax'

	# BusyBox crond runs /etc/crontabs/root as root; Alpine ships that file
	# with its run-parts entries, and the sweep line is appended, never a
	# rewrite -- the periodic hooks (renewal, security) ride what is already
	# there.
	root_crontab=$mount_dir/etc/crontabs/root
	[ ! -L "$root_crontab" ] || die 'guest root crontab path is a symlink'
	printf '%s\n' \
		'# ajo: the containment sweep -- see /usr/local/libexec/ajo/contain-apps' \
		'* * * * * /usr/local/libexec/ajo/contain-apps' \
		>> "$root_crontab" ||
		die 'cannot schedule the guest containment sweep'
	chown 0:0 "$root_crontab" || die 'cannot own the guest root crontab'
	set_guest_file_mode "$root_crontab" 0600
	grep -Fqx '* * * * * /usr/local/libexec/ajo/contain-apps' "$root_crontab" ||
		die 'guest root crontab does not schedule the containment sweep'
}

configure_app_backups() {
	# L3's App half: every data leaf becomes a verified archive the operator
	# can carry off the machine, and a restore is a first-class verb with a
	# checksum gate. The parent freezer is deliberately outside the delegated
	# management interface, so root freezes the complete App subtree. The tar
	# itself crosses BACK to the operator with su: the leaves belong to the
	# operator user namespace,
	# and the archives stay the operator's to carry off the machine.
	backups_dir=$mount_dir/var/lib/ajo-backups
	mkdir -p "$backups_dir" ||
		die 'cannot create the guest App backups root'
	chown 1000:1000 "$backups_dir" ||
		die 'cannot own the guest App backups root'
	# 0700, not 0755: these are copies of App data. Only the operator (and
	# whatever the operator carries them to) may read them.
	set_guest_directory_mode "$backups_dir" 0700

	# Root writes this projection (the sweep runs from root's crontab); the
	# admin only ever reads it through the read-only /ajo/state mount.
	backup_state_dir=$mount_dir/var/lib/ajo-state/backup
	if [ -e "$backup_state_dir" ] || [ -L "$backup_state_dir" ]; then
		die 'guest backup state directory path is already in use'
	fi
	mkdir -m 0755 "$backup_state_dir" ||
		die 'cannot create the guest backup state directory'
	set_guest_directory_mode "$backup_state_dir" 0755

	backup_sweep_path=$mount_dir/usr/local/libexec/ajo/backup-apps
	[ ! -L "$backup_sweep_path" ] || die 'guest backup sweep path is a symlink'
	cat > "$backup_sweep_path" <<'AJO_BACKUP_APPS'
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
# Embedded awk/ash bodies expand in their own processes; cleanup is trap-owned,
# and the root-owned runtime config deliberately is not in the source tree.
# shellcheck disable=SC1091,SC2015,SC2016,SC2329
set -eu
LC_ALL=C
export LC_ALL
cd /

data_root=/var/lib/ajo-data
backup_root=/var/lib/ajo-backups
backup_state_dir=/var/lib/ajo-state/backup
cgroup_base=/sys/fs/cgroup/ajo
archive_cgroup=$cgroup_base/.backup-$$
boundary=/usr/local/libexec/ajo/app-boundary
keep=2

# These refusal budgets bound backup measurement and duplication work. They do
# not claim to limit what a running tenant can write. Apparent bytes
# deliberately include sparse holes.
max_apparent_bytes=536870912
max_entries=50000

# The archive worker gets at most half of the canonical host's one CPU, 64 MiB
# of memory, and five minutes. tar/gzip streams normal leaves well below the
# memory ceiling; the CPU share keeps nginx and the Apps schedulable.
archive_memory_max=67108864
archive_cpu_max="50000 100000"
operation_timeout=300

rows_file=
apparent_file=
entries_file=
frozen_app=

# Rename-published like every projection; last-wins, readers never see a
# torn file. Root writes it, the admin reads it through /ajo/state.
publish() {
	/bin/busybox mkdir -p "$backup_state_dir" || return 1
	backup_temp=$backup_state_dir/.last.tsv.$$
	{
		printf 'schema\tajo.backup.state/v1\n'
		printf 'generated\t%s\n' "$(/bin/busybox date +%s)"
		printf 'result\t%s\n' "$1"
		printf 'reason\t%s\n' "$2"
		/bin/busybox cat "$rows_file"
	} > "$backup_temp" &&
		/bin/busybox chmod 0644 "$backup_temp" &&
		/bin/busybox mv -f -- "$backup_temp" "$backup_state_dir/last.tsv" || {
		/bin/busybox rm -f -- "$backup_temp"
		return 1
	}
}

row() {
	printf 'backup\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" \
		>> "$rows_file"
}

# The freezer is judged by reading it back, both ways: a freeze that did
# not land would tar a live database, and a thaw that did not land is an
# outage wearing a success message.
freeze() {
	freeze_file=$cgroup_base/$1/cgroup.freeze
	[ -f "$freeze_file" ] || return 1
	echo 1 > "$freeze_file" 2>/dev/null || return 1
	[ "$(/bin/busybox cat "$freeze_file" 2>/dev/null)" = 1 ]
}

thaw() {
	freeze_file=$cgroup_base/$1/cgroup.freeze
	[ -f "$freeze_file" ] || return 0
	echo 0 > "$freeze_file" 2>/dev/null &&
		[ "$(/bin/busybox cat "$freeze_file" 2>/dev/null)" = 0 ]
}

prepare_archive_cgroup() {
	/bin/busybox grep -qw memory /sys/fs/cgroup/cgroup.controllers 2>/dev/null ||
		return 1
	/bin/busybox grep -qw cpu /sys/fs/cgroup/cgroup.controllers 2>/dev/null ||
		return 1
	printf '%s\n' '+memory +cpu' > /sys/fs/cgroup/cgroup.subtree_control \
		2>/dev/null || return 1
	/bin/busybox mkdir -p "$cgroup_base" || return 1
	printf '%s\n' '+memory +cpu' > "$cgroup_base/cgroup.subtree_control" \
		2>/dev/null || return 1
	/bin/busybox mkdir "$archive_cgroup" || return 1
	printf '%s\n' "$archive_memory_max" > "$archive_cgroup/memory.max" \
		2>/dev/null || return 1
	printf '%s\n' "$archive_cpu_max" > "$archive_cgroup/cpu.max" \
		2>/dev/null || return 1
	[ "$(/bin/busybox cat "$archive_cgroup/memory.max" 2>/dev/null)" = \
		"$archive_memory_max" ] || return 1
	[ "$(/bin/busybox cat "$archive_cgroup/cpu.max" 2>/dev/null)" = \
		"$archive_cpu_max" ]
}

# Stop anything the timeout left behind before the App thaws. cgroup.kill is
# the atomic path on this kernel; the PID loop is a fail-closed fallback for a
# kernel that exposes the controllers but not that file.
stop_workers() {
	[ -d "$archive_cgroup" ] || return 0
	worker_pids=$(/bin/busybox cat "$archive_cgroup/cgroup.procs" 2>/dev/null) ||
		return 1
	[ -n "$worker_pids" ] || return 0
	if [ -f "$archive_cgroup/cgroup.kill" ]; then
		printf '1\n' > "$archive_cgroup/cgroup.kill" 2>/dev/null || return 1
	else
		for worker_pid in $worker_pids; do
			case $worker_pid in '' | *[!0-9]*) return 1 ;; esac
			/bin/busybox kill -KILL "$worker_pid" 2>/dev/null || {
				[ ! -d "/proc/$worker_pid" ] || return 1
			}
		done
	fi
	worker_wait=0
	while [ "$worker_wait" -lt 5 ]; do
		worker_pids=$(/bin/busybox cat "$archive_cgroup/cgroup.procs" \
			2>/dev/null) || return 1
		[ -n "$worker_pids" ] || return 0
		worker_wait=$((worker_wait + 1))
		/bin/busybox sleep 1
	done
	return 1
}

# The wrapper moves itself before exec, so su, podman-unshare, tar and every
# descendant inherit the constrained cgroup without a launch race.
run_constrained() {
	/bin/busybox timeout -k 5 "$operation_timeout" /bin/busybox ash -c '
		cgroup_path=$1
		shift
		printf "%s" "$$" > "$cgroup_path/cgroup.procs" || exit 125
		exec "$@"
	' ajo-backup "$archive_cgroup" "$@"
}

run_bounded() {
	if run_constrained "$@"; then
		operation_status=0
	else
		operation_status=$?
	fi
	stop_workers || return 125
	return "$operation_status"
}

release_freeze() {
	[ "$frozen_app" = "$1" ] || return 0
	thaw "$1" || return 1
	frozen_app=
}

# EXIT owns thaw. HUP/INT/TERM only choose the status and converge here. A
# timeout kills the child, while a signal can interrupt the sweep itself; both
# stop the cgroup worker before the freezer is released.
cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	if ! stop_workers; then
		printf '[ajo] [error] backup-apps: cannot stop the backup worker\n' >&2
		cleanup_status=1
	fi
	if [ -n "$frozen_app" ] && ! thaw "$frozen_app"; then
		printf '[ajo] [error] backup-apps: %s did not thaw during cleanup\n' \
			"$frozen_app" >&2
		cleanup_status=1
	fi
	[ -z "$rows_file" ] || /bin/busybox rm -f -- "$rows_file"
	[ -z "$apparent_file" ] || /bin/busybox rm -f -- "$apparent_file"
	[ -z "$entries_file" ] || /bin/busybox rm -f -- "$entries_file"
	if [ -d "$archive_cgroup" ] && ! /bin/busybox rmdir "$archive_cgroup"; then
		printf '[ajo] [error] backup-apps: cannot remove the backup cgroup\n' >&2
		cleanup_status=1
	fi
	exit "$cleanup_status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

rows_file=$(/bin/busybox mktemp) || exit 1
apparent_file=$(/bin/busybox mktemp) || exit 1
entries_file=$(/bin/busybox mktemp) || exit 1

if ! "$boundary" floor backup; then
	printf '[ajo] [error] backup-apps: host storage reserve is unavailable\n' >&2
	publish failed host_floor_low
	exit 1
fi

measure_leaf() {
	: > "$apparent_file"
	: > "$entries_file"
	if ! run_bounded /bin/busybox du -sxb "$leaf" > "$apparent_file"; then
		return 1
	fi
	apparent_bytes=$(/bin/busybox awk '
		NR == 1 && $1 ~ /^[0-9]+$/ { value = $1 }
		END { if (NR != 1 || value == "") exit 1; print value }
	' "$apparent_file") || return 1
	# One byte per entry, batched through find's `+` form: hostile path lengths
	# and newlines never become output, and even a huge tree cannot amplify the
	# counting scratch beyond its own entry count.
	if ! run_bounded /bin/busybox find "$leaf" -xdev -exec \
		/bin/busybox ash -c 'for entry do printf x; done' ajo-count '{}' + \
		> "$entries_file"
	then
		return 1
	fi
	entries=$(/bin/busybox stat -c %s "$entries_file") || return 1
	case $apparent_bytes in '' | *[!0-9]*) return 1 ;; esac
	case $entries in '' | *[!0-9]*) return 1 ;; esac
}

[ -d "$data_root" ] || { publish failed no_data_root; exit 1; }
if ! prepare_archive_cgroup; then
	printf '[ajo] [error] backup-apps: cannot constrain the backup worker\n' >&2
	publish failed worker_cgroup_failed
	exit 1
fi

# Rootless containers are the operator's; root asks podman through the
# operator. A failed listing is a failed SWEEP: a running App would be
# tarred live because nothing said to freeze it -- never an empty list
# mistaken for an idle host.
running=$(/bin/busybox su -s /bin/ash ajo-ops -c \
	"podman ps --format '{{.Names}}'" 2>/dev/null) || {
	printf '[ajo] [error] backup-apps: cannot list containers through the operator\n' >&2
	publish failed operator_listing_failed
	exit 1
}

sweep_failed=
for leaf in "$data_root"/*; do
	[ -d "$leaf" ] || continue
	app=${leaf##*/}
	case $app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) continue ;;
	esac
	if ! "$boundary" floor backup; then
		printf '[ajo] [error] backup-apps: host storage reserve reached before %s\n' \
			"$app" >&2
		row "$app" "$(/bin/busybox date +%s)" 0 - failed
		sweep_failed=yes
		break
	fi
	taken=$(/bin/busybox date +%s)
	dest_dir=$backup_root/$app
	archive=$dest_dir/$app-$taken.tar.gz
	archive_temp=$dest_dir/.partial.$$.tar.gz
	if ! /bin/busybox mkdir -p "$dest_dir" ||
		! /bin/busybox chown 1000:1000 "$dest_dir"; then
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		continue
	fi
	frozen=
	if printf '%s\n' "$running" | /bin/busybox grep -Fqx "$app"; then
		if freeze "$app"; then
			frozen=yes
			frozen_app=$app
		else
			# Running but not freezable means the synchronous launch boundary
			# drifted. This leaf waits rather than get a torn copy.
			printf '[ajo] [error] backup-apps: cannot freeze %s\n' "$app" >&2
			row "$app" "$taken" 0 - failed
			sweep_failed=yes
			continue
		fi
	fi
	if ! measure_leaf; then
		printf '[ajo] [error] backup-apps: cannot measure the backup budget for %s\n' \
			"$app" >&2
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		if [ -n "$frozen" ] && ! release_freeze "$app"; then
			printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
			publish failed thaw_failed
			exit 1
		fi
		continue
	fi
	if [ "$apparent_bytes" -gt "$max_apparent_bytes" ] ||
		[ "$entries" -gt "$max_entries" ]
	then
		printf '[ajo] [error] backup-apps: %s exceeds its backup budget (apparent_bytes=%s/%s entries=%s/%s)\n' \
			"$app" "$apparent_bytes" "$max_apparent_bytes" \
			"$entries" "$max_entries" >&2
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		if [ -n "$frozen" ] && ! release_freeze "$app"; then
			printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
			publish failed thaw_failed
			exit 1
		fi
		continue
	fi
	if run_bounded /bin/busybox su -s /bin/ash ajo-ops -c \
		"exec podman unshare tar -czf '$archive_temp' -C '$data_root' '$app'" \
		>/dev/null 2>&1
	then
		tar_status=0
	else
		tar_status=$?
	fi
	if [ -n "$frozen" ] && ! release_freeze "$app"; then
		printf '[ajo] [error] backup-apps: %s did not thaw\n' "$app" >&2
		row "$app" "$taken" 0 - failed
		publish failed thaw_failed
		exit 1
	fi
	# The archive is only a backup once it read back whole.
	if [ "$tar_status" -ne 0 ] ||
		! /bin/busybox tar -tzf "$archive_temp" >/dev/null 2>&1
	then
		/bin/busybox rm -f -- "$archive_temp"
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		continue
	fi
	digest=$(/bin/busybox sha256sum "$archive_temp") || digest=
	digest=${digest%% *}
	case $digest in '' | *[!0-9a-f]*) digest=- ;; esac
	bytes=$(/bin/busybox stat -c %s "$archive_temp" 2>/dev/null) || bytes=
	if [ "$digest" = - ] || [ -z "$bytes" ] ||
		! /bin/busybox mv -f -- "$archive_temp" "$archive" ||
		! printf '%s  %s\n' "$digest" "${archive##*/}" > "$archive.sha256" ||
		! /bin/busybox chown 1000:1000 "$archive.sha256"
	then
		/bin/busybox rm -f -- "$archive_temp"
		row "$app" "$taken" 0 - failed
		sweep_failed=yes
		continue
	fi
	row "$app" "$taken" "$bytes" "$digest" ok
	# Retention: the newest $keep stay, the rest go with their sidecars.
	# Epochs are fixed-width for the next two centuries, so the reverse
	# lexical sort IS the numeric one.
	kept=0
	for candidate in $(/bin/busybox ls -1r "$dest_dir" 2>/dev/null); do
		case $candidate in
			"$app"-*.tar.gz) ;;
			*) continue ;;
		esac
		kept=$((kept + 1))
		[ "$kept" -le "$keep" ] && continue
		/bin/busybox rm -f -- "$dest_dir/$candidate" \
			"$dest_dir/$candidate.sha256"
	done
done
if ! stop_workers || ! /bin/busybox rmdir "$archive_cgroup"; then
	printf '[ajo] [error] backup-apps: cannot retire the backup worker cgroup\n' >&2
	publish failed worker_cleanup_failed
	exit 1
fi
archive_cgroup=
if [ -n "$sweep_failed" ]; then
	publish failed leaf_backup_failed
	exit 1
fi
publish ok '' || exit 1
exit 0
AJO_BACKUP_APPS
	chown 0:0 "$backup_sweep_path" ||
		die 'cannot own the guest backup sweep executable'
	set_guest_file_mode "$backup_sweep_path" 0755
	"$BUSYBOX" ash -n "$backup_sweep_path" ||
		die 'guest backup sweep has invalid ash syntax'

	app_restore_path=$mount_dir/usr/local/libexec/ajo/app-restore
	[ ! -L "$app_restore_path" ] || die 'guest app restore path is a symlink'
	cat > "$app_restore_path" <<'AJO_APP_RESTORE'
#!/bin/sh
# app-restore <app> <archive.tar.gz>: put a verified backup back under the
# App's name. The archive must match its .sha256 sidecar -- an unverified
# restore is a guess, not a recovery -- and may only contain the App's own
# leaf. The current leaf is set aside, never deleted: this tool restores
# data; only the operator deletes data.
set -u
LC_ALL=C
export LC_ALL
cd /

data_root=/var/lib/ajo-data

app=${1:?usage: app-restore <app> <archive.tar.gz>}
archive=${2:?usage: app-restore <app> <archive.tar.gz>}
[ "$#" -eq 2 ] || {
	printf 'app-restore: takes exactly two arguments\n' >&2
	exit 1
}

case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'app-restore: refusing an invalid app name\n' >&2
		exit 1
		;;
esac
# The path crosses into a quoted user-namespace shell below: hold it to
# characters that cannot escape the quoting.
case $archive in
	'' | *[!A-Za-z0-9/._-]* | *..*)
		printf 'app-restore: refusing an unsafe archive path\n' >&2
		exit 1
		;;
esac
[ -f "$archive" ] && [ ! -L "$archive" ] || {
	printf 'app-restore: the archive is not a regular file\n' >&2
	exit 1
}
[ -f "$archive.sha256" ] && [ ! -L "$archive.sha256" ] || {
	printf 'app-restore: no checksum sidecar beside the archive\n' >&2
	exit 1
}
expected=$(awk '{ print $1; exit }' "$archive.sha256")
case $expected in
	'' | *[!0-9a-f]*)
		printf 'app-restore: the checksum sidecar is not a checksum\n' >&2
		exit 1
		;;
esac
actual=$(sha256sum "$archive") || {
	printf 'app-restore: cannot hash the archive\n' >&2
	exit 1
}
actual=${actual%% *}
[ "$expected" = "$actual" ] || {
	printf 'app-restore: the archive does not match its checksum\n' >&2
	exit 1
}
# Only this App's leaf may come out of the archive: a member outside it
# would restore one App by overwriting another.
foreign=$(tar -tzf "$archive" | awk -v app="$app" '
	$0 != app && $0 != app "/" && index($0, app "/") != 1 { print; exit }
') || {
	printf 'app-restore: cannot read the archive\n' >&2
	exit 1
}
[ -z "$foreign" ] || {
	printf 'app-restore: the archive carries a member outside the App leaf\n' >&2
	exit 1
}

was_running=
if podman ps --format '{{.Names}}' 2>/dev/null | grep -Fqx "$app"; then
	was_running=yes
	podman stop "$app" >/dev/null || {
		printf 'app-restore: cannot stop %s\n' "$app" >&2
		exit 1
	}
fi

stamp=$(date +%s)
if [ -e "$data_root/$app" ] || [ -L "$data_root/$app" ]; then
	if ! podman unshare mv -- "$data_root/$app" \
		"$data_root/.$app.pre-restore.$stamp"
	then
		printf 'app-restore: cannot set the current leaf aside\n' >&2
		exit 1
	fi
fi
if ! podman unshare tar -xzf "$archive" -C "$data_root"; then
	printf 'app-restore: the restore failed; the previous leaf is %s\n' \
		"$data_root/.$app.pre-restore.$stamp" >&2
	exit 1
fi
if [ -n "$was_running" ]; then
	if ! /usr/local/libexec/ajo/app-resume "$app" >/dev/null; then
		printf 'app-restore: restored, but %s did not start\n' "$app" >&2
		exit 1
	fi
fi
printf 'app-restore: %s restored from %s\n' "$app" "$archive"
printf 'app-restore: the previous leaf was set aside at %s\n' \
	"$data_root/.$app.pre-restore.$stamp"
exit 0
AJO_APP_RESTORE
	chown 0:0 "$app_restore_path" ||
		die 'cannot own the guest app restore executable'
	set_guest_file_mode "$app_restore_path" 0755
	"$BUSYBOX" ash -n "$app_restore_path" ||
		die 'guest app restore has invalid ash syntax'

	# Daily, as root: the freezer is root's hand, like containment. The line
	# is appended to what is already scheduled, never a rewrite.
	root_crontab=$mount_dir/etc/crontabs/root
	[ -f "$root_crontab" ] && [ ! -L "$root_crontab" ] ||
		die 'guest root crontab is unavailable for the backup sweep'
	printf '%s\n' \
		'# ajo: the App data backup sweep -- see /usr/local/libexec/ajo/backup-apps' \
		'17 3 * * * /usr/local/libexec/ajo/backup-apps' \
		>> "$root_crontab" ||
		die 'cannot schedule the guest backup sweep'
	grep -Fqx '17 3 * * * /usr/local/libexec/ajo/backup-apps' \
		"$root_crontab" ||
		die 'guest root crontab does not schedule the backup sweep'
}

configure_preview_lifecycle() {
	# Previews expire: seven days after their last successful deploy, visits
	# not extending the clock (archive/design/01 rule 30, ratified by the
	# Owner 2026-08-08), and the retirement is TOTAL -- container, images,
	# vhost, guard, certificate material, port claim, data and logs. The
	# claim release exists ONLY here: production and staging keep their
	# ports for life; a preview's claim lives exactly as long as its name.
	previews_state_dir=$mount_dir/var/lib/ajo-state/previews
	if [ -e "$previews_state_dir" ] || [ -L "$previews_state_dir" ]; then
		die 'guest previews projection directory path is already in use'
	fi
	mkdir -m 0755 "$previews_state_dir" ||
		die 'cannot create the guest previews projection directory'
	set_guest_directory_mode "$previews_state_dir" 0755

	# The signed-link guards' home: 0700, root's -- a guard file carries the
	# preview's secret, and a tenant reading a sibling's secret would be a
	# private preview that is not.
	guards_dir=$mount_dir/etc/nginx/ajo-guards
	if [ -e "$guards_dir" ] || [ -L "$guards_dir" ]; then
		die 'guest preview guards directory path is already in use'
	fi
	mkdir -m 0700 "$guards_dir" ||
		die 'cannot create the guest preview guards directory'
	set_guest_directory_mode "$guards_dir" 0700

	port_release_path=$mount_dir/usr/local/libexec/ajo/port-release
	[ ! -L "$port_release_path" ] ||
		die 'guest port release helper path is a symlink'
	cat > "$port_release_path" <<'AJO_PORT_RELEASE'
#!/bin/sh
# port-release <name>: removes a PREVIEW's claim from the registry. The
# separate, explicit decision port-claim's header promised: a name keeps its
# port for life -- except a preview, whose claim lives exactly as long as
# its name. Production and undotted names are refused; staging is refused;
# the registry republishes whole under the same lock port-claim takes.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/ports
state_path=$state_dir/ports.tsv
lock_path=$state_dir/.lock

app=${1:?usage: port-release <preview-name>}
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'port-release: invalid name\n' >&2
		exit 1
		;;
esac
case $app in
	*.*) ;;
	*)
		printf 'port-release: only a preview releases its claim\n' >&2
		exit 1
		;;
esac
case $app in
	staging.*)
		printf 'port-release: staging keeps its port for life\n' >&2
		exit 1
		;;
esac
[ -d "$state_dir" ] || exit 1
[ -f "$state_path" ] || exit 0

exec 9> "$lock_path"
flock 9

rows=$(awk -F '\t' -v app="$app" \
	'$1 == "port" && $2 != app' "$state_path")

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

registry_temp=$(mktemp "$state_dir/.ajo.ports.XXXXXX")
{
	printf 'schema\tajo.ports.state/v1\n'
	printf 'generated\t%s\n' "$generated"
	printf 'result\tready\n'
	printf 'reason\t\n'
	[ -z "$rows" ] || printf '%s\n' "$rows"
} > "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
chmod 0644 "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
mv -f -- "$registry_temp" "$state_path"
AJO_PORT_RELEASE
	chown 0:0 "$port_release_path" ||
		die 'cannot own the guest port release helper'
	set_guest_file_mode "$port_release_path" 0755
	"$BUSYBOX" ash -n "$port_release_path" ||
		die 'guest port release helper has invalid ash syntax'

	preview_sweep_path=$mount_dir/usr/local/libexec/ajo/preview-sweep
	[ ! -L "$preview_sweep_path" ] ||
		die 'guest preview sweep path is a symlink'
	cat > "$preview_sweep_path" <<'AJO_PREVIEW_SWEEP'
#!/bin/sh
# preview-sweep: the previews' clock. A preview's age is its newest minted
# version tag (v<epoch> -- the moment its last deploy landed); seven days
# past it, the retirement is total. What survives is published as
# `ajo.previews.state/v1`, one row per living preview with its expiry, so
# the admin can mail "expires tomorrow" without this script knowing about
# mail at all. Runs as root from /etc/periodic/daily.
set -u
LC_ALL=C
export LC_ALL

ports_path=/var/lib/ajo-state/ports/ports.tsv
state_dir=/var/lib/ajo-state/previews
ttl=604800

host_name=$(/bin/busybox cat /etc/hostname 2>/dev/null) || host_name=

now=$(/bin/busybox date -u +%s)
case $now in
	[1-9][0-9]*) ;;
	*)
		printf '[ajo] [error] preview-sweep: no clock\n' >&2
		exit 1
		;;
esac

operator() {
	/bin/busybox su -s /bin/ash ajo-ops -c "$1"
}

rows=
sweep_failed=
[ -f "$ports_path" ] || exit 0
for preview_name in $(/bin/busybox awk -F '\t' \
	'$1 == "port" && $2 ~ /\./ && $2 !~ /^staging\./ { print $2 }' \
	"$ports_path"); do
	case $preview_name in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) continue ;;
	esac
	last=$(operator "podman images --format '{{.Tag}}' 'localhost/$preview_name'" 2>/dev/null |
		/bin/busybox awk '/^v[1-9][0-9]*$/ { n = substr($0, 2) + 0; if (n > max) max = n } END { print max + 0 }')
	expires=$((last + ttl))
	if [ "$now" -lt "$expires" ] && [ "$last" -gt 0 ]; then
		rows="${rows}preview	$preview_name	$last	$expires
"
		continue
	fi
	# Expired, or nothing minted at all: retire everything the name held.
	printf '[ajo] preview-sweep: retiring %s\n' "$preview_name"
	operator "podman rm -f '$preview_name'" >/dev/null 2>&1 || true
	# Untag, NEVER force: -f cascades into removing every container that
	# shares the underlying image id -- measured in the drill, where one
	# rmi -f took staging and production down with the preview. Without -f
	# a shared id merely loses this preview's tags; a refusal leaves a
	# dangling image the images projection already reports.
	operator "podman images --format '{{.Repository}}:{{.Tag}}' 'localhost/$preview_name' | while IFS= read -r ref; do podman rmi \"\$ref\" >/dev/null 2>&1 || true; done" || true
	/bin/busybox rm -f "/etc/nginx/http.d/30-app-$preview_name.conf"
	[ -z "$host_name" ] || {
		/bin/busybox rm -f "/etc/nginx/ajo-guards/$preview_name.$host_name.conf"
		/bin/busybox rm -f "/etc/ssl/ajo/$preview_name.$host_name.pem" \
			"/etc/ssl/ajo/$preview_name.$host_name.key"
	}
	# renew-cert rebuilds the ACME config and the TLS site from the vhosts
	# that remain, and reloads nginx behind its own validation. Its exit is
	# tolerated: another name's failed renewal is that name's alert, not
	# this retirement's failure.
	/usr/local/libexec/ajo/renew-cert >/dev/null 2>&1 || true
	operator "/usr/local/libexec/ajo/port-release '$preview_name'" || {
		printf '[ajo] [error] preview-sweep: could not release the claim for %s\n' \
			"$preview_name" >&2
		sweep_failed=yes
	}
	/bin/busybox rm -rf "/var/lib/ajo-data/$preview_name" \
		"/var/lib/ajo-logs/$preview_name"
done

[ -d "$state_dir" ] || exit 0
sweep_temp=$(/bin/busybox mktemp "$state_dir/.previews.XXXXXX") || exit 1
{
	/bin/busybox printf 'schema\tajo.previews.state/v1\n'
	/bin/busybox printf 'generated\t%s\n' "$now"
	/bin/busybox printf 'result\tready\n'
	/bin/busybox printf 'reason\t\n'
	/bin/busybox printf '%s' "$rows"
} > "$sweep_temp" &&
	/bin/busybox chmod 0644 "$sweep_temp" &&
	/bin/busybox mv -f "$sweep_temp" "$state_dir/previews.tsv" || {
	/bin/busybox rm -f -- "$sweep_temp"
	printf '[ajo] [warning] preview-sweep: could not publish the projection\n' >&2
}
[ -z "$sweep_failed" ] || exit 1
exit 0
AJO_PREVIEW_SWEEP
	chown 0:0 "$preview_sweep_path" ||
		die 'cannot own the guest preview sweep executable'
	set_guest_file_mode "$preview_sweep_path" 0755
	"$BUSYBOX" ash -n "$preview_sweep_path" ||
		die 'guest preview sweep has invalid ash syntax'

	preview_periodic_path=$mount_dir/etc/periodic/daily/ajo-preview-sweep
	[ ! -L "$preview_periodic_path" ] ||
		die 'guest periodic preview sweep path is a symlink'
	printf '%s\n' \
		'#!/bin/sh' \
		'# Daily. Retires expired previews whole and publishes what survives.' \
		'exec /usr/local/libexec/ajo/preview-sweep' > "$preview_periodic_path" ||
		die 'cannot write the guest periodic preview sweep hook'
	chown 0:0 "$preview_periodic_path" ||
		die 'cannot own the guest periodic preview sweep hook'
	set_guest_file_mode "$preview_periodic_path" 0755
}

configure_metadata_route() {
	# The image ships an EMPTY ruleset on purpose. IMDS is needed exactly once,
	# by first boot, and baking the DROP here would block the one consumer that
	# legitimately has to read it -- the iptables service is in the boot runlevel
	# and ajo-first-boot is in default, so the rule would already be in force.
	#
	# First boot seals the route itself, on the ready path only. A host that
	# degraded keeps IMDS reachable so its next boot can retry; that host has no
	# tenant on it either, because Apps are deployed by hand after ready.
	# Catch a wrong path here rather than at first boot. The seal originally used
	# /sbin/iptables, which does not exist on Alpine 3.24 -- the binaries live
	# under /usr/sbin -- and the only symptom was a booted host degrading with
	# metadata_route_seal_failed.
	for metadata_seal_command in /usr/sbin/iptables /usr/sbin/iptables-save; do
		[ -f "$mount_dir$metadata_seal_command" ] &&
			[ -x "$mount_dir$metadata_seal_command" ] ||
			die "guest metadata seal command is unavailable: $metadata_seal_command"
	done

	metadata_rules_dir=$mount_dir/etc/iptables
	if [ -L "$metadata_rules_dir" ]; then
		die 'guest packet filter directory is a symlink'
	fi
	mkdir -p "$metadata_rules_dir" ||
		die 'cannot create guest packet filter directory'
	set_guest_directory_mode "$metadata_rules_dir" 0755

	metadata_rules_path=$metadata_rules_dir/rules-save
	[ ! -L "$metadata_rules_path" ] ||
		die 'guest packet filter ruleset path is a symlink'
	printf '%s\n' \
		'*filter' \
		':INPUT ACCEPT [0:0]' \
		':FORWARD ACCEPT [0:0]' \
		':OUTPUT ACCEPT [0:0]' \
		'COMMIT' > "$metadata_rules_path" ||
		die 'cannot write guest packet filter ruleset'
	chown 0:0 "$metadata_rules_path" ||
		die 'cannot own guest packet filter ruleset'
	set_guest_file_mode "$metadata_rules_path" 0644
	inspect_metadata_route
}

inspect_metadata_route() {
	guest_rules_path=$mount_dir/etc/iptables/rules-save
	if [ ! -f "$guest_rules_path" ] || [ -L "$guest_rules_path" ]; then
		die 'guest packet filter ruleset is unavailable'
	fi
	guest_rules_state=$(stat -c '%u:%g:%a' -- "$guest_rules_path") ||
		die 'cannot inspect guest packet filter ruleset'
	[ "${guest_rules_state%:*}" = '0:0' ] ||
		die 'guest packet filter ruleset ownership is invalid'
	[ "${guest_rules_state##*:}" = '644' ] ||
		die 'guest packet filter ruleset mode is invalid'
	# A shipped image must not carry the seal: first boot has to reach IMDS.
	! grep -Fq '169.254.169.254' "$guest_rules_path" ||
		die 'guest packet filter ruleset seals metadata before first boot'
}

inspect_guest_modules() {
	guest_modules_path=$mount_dir/etc/modules
	if [ ! -f "$guest_modules_path" ] || [ -L "$guest_modules_path" ]; then
		die 'guest kernel module list is unavailable'
	fi
	guest_modules_state=$(stat -c '%u:%g:%a' -- "$guest_modules_path") ||
		die 'cannot inspect guest kernel module list'
	[ "${guest_modules_state%:*}" = '0:0' ] ||
		die 'guest kernel module list ownership is invalid'
	[ "${guest_modules_state##*:}" = '644' ] ||
		die 'guest kernel module list mode is invalid'
	for guest_module_name in tun xt_owner; do
		grep -Fqx "$guest_module_name" "$guest_modules_path" ||
			die "guest kernel module list omits $guest_module_name"
	done
}

normalize_materialized_directory_modes() {
	set_guest_directory_mode "$mount_dir" 0755
	set_guest_directory_mode "$mount_dir/etc" 0755
	set_guest_directory_mode "$mount_dir/etc/apk" 0755
	set_guest_directory_mode "$mount_dir/etc/apk/keys" 0755
	set_guest_directory_mode "$mount_dir/etc/ssh" 0755
	set_guest_directory_mode "$mount_dir/etc/init.d" 0755
	set_guest_directory_mode "$mount_dir/etc/conf.d" 0755
	set_guest_directory_mode "$mount_dir/etc/local.d" 0755
	set_guest_directory_mode "$mount_dir/etc/runlevels" 0755
	set_guest_directory_mode "$mount_dir/etc/doas.d" 0755
	set_guest_directory_mode "$mount_dir/usr" 0755
	set_guest_directory_mode "$mount_dir/usr/local" 0755
	set_guest_directory_mode "$mount_dir/var" 0755
	set_guest_directory_mode "$mount_dir/var/lib" 0755
	set_guest_directory_mode "$mount_dir/home" 0755
	set_guest_directory_mode "$mount_dir/root" 0700
}

set_sshd_directive() {
	sshd_key=$1
	sshd_value=$2
	sshd_path=$mount_dir/etc/ssh/sshd_config
	sshd_tmp=$mount_dir/etc/ssh/.sshd_config.ajo
	if [ -e "$sshd_tmp" ] || [ -L "$sshd_tmp" ]; then
		die 'guest sshd_config staging path is unavailable'
	fi
	if ! awk -v key="$sshd_key" -v value="$sshd_value" '
		{
			candidate = $0
			sub(/^[[:space:]]*/, "", candidate)
			sub(/^#[[:space:]]*/, "", candidate)
			split(candidate, fields, /[[:space:]]+/)
			if (tolower(fields[1]) != tolower(key))
				print
		}
		END { print key " " value }
	' "$sshd_path" > "$sshd_tmp"
	then
		die "cannot set guest sshd_config directive: $sshd_key"
	fi
	set_guest_file_mode "$sshd_tmp" 0644
	mv "$sshd_tmp" "$sshd_path" ||
		die "cannot publish guest sshd_config directive: $sshd_key"
	set_guest_file_mode "$sshd_path" 0644
	awk -v key="$sshd_key" -v expected="$sshd_key $sshd_value" '
		/^[[:space:]]*#/ { next }
		tolower($1) == tolower(key) {
			count++
			if ($0 != expected)
				invalid = 1
		}
		END { exit count == 1 && !invalid ? 0 : 1 }
	' "$sshd_path" ||
		die "guest sshd_config directive is invalid: $sshd_key"
}

configure_first_boot_identity() {
	first_boot_dir=$mount_dir/usr/local/libexec/ajo
	receipt_dir=$mount_dir/var/lib/ajo
	state_dir=$mount_dir/var/lib/ajo-state
	mkdir -p "$first_boot_dir" "$receipt_dir" "$state_dir" ||
		die 'cannot create guest first-boot directories'
	set_guest_directory_mode "$mount_dir/usr/local/libexec" 0755
	set_guest_directory_mode "$first_boot_dir" 0755
	set_guest_directory_mode "$receipt_dir" 0700
	set_guest_directory_mode "$state_dir" 0755

	first_boot_path=$first_boot_dir/first-boot
	[ ! -L "$first_boot_path" ] ||
		die 'guest first-boot executable path is a symlink'
	cat > "$first_boot_path" <<'AJO_FIRST_BOOT'
#!/bin/ash
set -u

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH
umask 077

machine_id_path=/etc/machine-id
host_key_path=/etc/ssh/ssh_host_ed25519_key
host_public_path=$host_key_path.pub
authorized_keys_path=/home/ajo-ops/.ssh/authorized_keys
hostname_path=/etc/hostname
receipt_path=/var/lib/ajo/first-boot.receipt
state_path=/var/lib/ajo-state/host.tsv
dmi_path=/sys/class/dmi/id/sys_vendor
dmi_serial_path=/sys/class/dmi/id/product_serial
# Which certificate authority this image trusts to serve it. ONE authority,
# rendered into ONE configuration, used by the ONE scheduled renewal. No flag, no
# default to diverge from -- that divergence was a real defect: the daily hook
# ran with no argument, no argument meant production, and the production path had
# never executed anywhere, not live and not in a test.
#
# Production since 2026-08-03 (Owner decision): staging certificates cannot be
# looked at -- .dev sits in the HSTS preload, so a browser refuses the panel by
# name and every live session went through a tunnel instead. A real certificate
# is the same price and exercises the path the product will actually run.
# Flipping is still a rebuild, which is the right weight: which CA vouches for a
# host is part of what the image is, and a running host should not be able to
# change it. Rate limits fit the canary cadence (5 duplicate certs a week).
AJO_ACME_AUTHORITY=letsencrypt
AJO_ACME_DIRECTORY=https://acme-v02.api.letsencrypt.org/directory
IMDS_BASE_URL=http://169.254.169.254/metadata/v1
IMDS_ATTEMPT_LIMIT=3
IMDS_CONNECT_TIMEOUT_SECONDS=1
IMDS_READ_TIMEOUT_SECONDS=2
IMDS_DEADLINE_SECONDS=5
IMDS_RETRY_DELAY_SECONDS=1
IMDS_ID_MAX_BYTES=21
IMDS_HOSTNAME_MAX_BYTES=64
IMDS_PUBLIC_KEYS_MAX_BYTES=16384
IMDS_PUBLIC_KEY_MAX_BYTES=4096
IMDS_PUBLIC_KEY_MAX_COUNT=16
GPT_TRAILING_SECTORS=33
machine_id=
host_key_fingerprint=
dmi_vendor=
instance_id=unavailable
applied_hostname=unavailable
authorized_key_count=0
growth_occurred=unavailable
filesystem_size_bytes=unavailable
new_private_digest=
new_public_digest=
atomic_temp=
atomic_public_temp=
metadata_work_dir=
metadata_fetch_fifo=
metadata_public_keys_path=
metadata_key_line_path=
metadata_key_fingerprint_path=
grow_work_dir=
grow_table_path=
grow_stdout_path=
grow_stderr_path=
grow_failure_reason=storage_growth_failed

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

console_result() {
	printf '[ajo] result=%s machine_id=%s host_key_fingerprint=%s instance_id=%s hostname=%s authorized_key_count=%s\n' \
		"$1" "$machine_id" "$host_key_fingerprint" "$instance_id" \
		"$applied_hostname" "$authorized_key_count"
}

host_ready() {
	printf '[ajo] host-ready growth_occurred=%s filesystem_size_bytes=%s\n' \
		"$growth_occurred" "$filesystem_size_bytes"
}

file_digest() {
	digest_output=$(/bin/busybox sha256sum "$1") || return 1
	digest_value=${digest_output%% *}
	[ "${#digest_value}" -eq 64 ] || return 1
	case $digest_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	printf '%s\n' "$digest_value"
}

validate_machine_id() {
	validated_machine_id_path=$1
	if [ ! -f "$validated_machine_id_path" ] ||
		[ -L "$validated_machine_id_path" ]
	then
		return 1
	fi
	validated_machine_id_size=$(
		/bin/busybox stat -c '%s' -- "$validated_machine_id_path"
	) || return 1
	[ "$validated_machine_id_size" -eq 33 ] || return 1
	/bin/busybox awk '
		NR == 1 {
			valid = length($0) == 32 && $0 !~ /[^0-9a-f]/
		}
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$validated_machine_id_path"
}

host_fingerprint() {
	fingerprint_path=$1
	fingerprint_output=$(
		/usr/bin/ssh-keygen -l -E sha256 -f "$fingerprint_path" 2>/dev/null
	) || return 1
	case $fingerprint_output in
		'256 SHA256:'*' (ED25519)') ;;
		*) return 1 ;;
	esac
	fingerprint_value=${fingerprint_output#* }
	fingerprint_value=${fingerprint_value%% *}
	case $fingerprint_value in
		SHA256:*) ;;
		*) return 1 ;;
	esac
	case ${fingerprint_value#SHA256:} in
		''|*[!A-Za-z0-9+/=]*) return 1 ;;
	esac
	printf '%s\n' "$fingerprint_value"
}

validate_host_key_pair() {
	validated_private_path=$1
	validated_public_path=$2
	if [ ! -f "$validated_private_path" ] ||
		[ -L "$validated_private_path" ] ||
		[ ! -f "$validated_public_path" ] ||
		[ -L "$validated_public_path" ]
	then
		return 1
	fi
	validated_private_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$validated_private_path"
	) || return 1
	[ "$validated_private_state" = '0:0:600:regular file' ] || return 1
	validated_public_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$validated_public_path"
	) || return 1
	[ "$validated_public_state" = '0:0:644:regular file' ] || return 1
	# ssh-keygen -y echoes the comment stored in the private key, so both sides
	# are reduced to type and blob before they are compared.
	derived_public=$(
		/usr/bin/ssh-keygen -y -f "$validated_private_path" 2>/dev/null |
			/bin/busybox awk '
				NR == 1 && $1 == "ssh-ed25519" && NF >= 2 {
					print $1 " " $2
					valid = 1
				}
				END { exit NR == 1 && valid ? 0 : 1 }
			'
	) || return 1
	stored_public=$(
		/bin/busybox awk '
			NR == 1 && $1 == "ssh-ed25519" && NF >= 2 {
				print $1 " " $2
				valid = 1
			}
			END { exit NR == 1 && valid ? 0 : 1 }
		' "$validated_public_path"
	) || return 1
	[ "$derived_public" = "$stored_public" ] || return 1
	host_fingerprint "$validated_public_path" >/dev/null
}

read_instance_identifier() {
	identifier_path=$1
	/bin/busybox awk '
		NR == 1 {
			valid = length($0) >= 1 && length($0) <= 20 &&
				$0 !~ /[^0-9]/
			if (valid)
				printf "%s", $0
			next
		}
		{ valid = 0 }
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$identifier_path"
}

read_valid_hostname() {
	validated_hostname_path=$1
	# An FQDN, not a single label. The name has to be able to be the one DNS
	# knows, because it is also the vhost's server_name and the subject of the
	# certificate: splitting them would mean a second source of truth for the
	# host's name, and the whole point of the three-leaf allowlist is that there
	# is one.
	#
	# Still narrow where it matters. Only [a-z0-9.-] survives, so nothing here
	# can close an nginx directive or open another one, and the length bounds are
	# the DNS ones rather than a guess.
	/bin/busybox awk '
		NR == 1 {
			valid = length($0) >= 1 && length($0) <= 253 &&
				$0 !~ /[^a-z0-9.-]/ &&
				$0 !~ /^[-.]/ && $0 !~ /[-.]$/ &&
				$0 !~ /\.\./ && $0 !~ /\.-/ && $0 !~ /-\./
			if (valid) {
				label_count = split($0, labels, ".")
				for (i = 1; i <= label_count; i++) {
					if (length(labels[i]) < 1 ||
						length(labels[i]) > 63)
					{
						valid = 0
						break
					}
				}
			}
			if (valid)
				printf "%s", $0
			next
		}
		{ valid = 0 }
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$validated_hostname_path"
}

validate_hostname_file() {
	validated_hostname_file=$1
	validated_hostname_size=$(
		/bin/busybox stat -c '%s' -- "$validated_hostname_file"
	) || return 1
	if [ "$validated_hostname_size" -lt 1 ] ||
		[ "$validated_hostname_size" -gt "$IMDS_HOSTNAME_MAX_BYTES" ]
	then
		return 1
	fi
	read_valid_hostname "$validated_hostname_file" >/dev/null
}

validate_authorized_keys() {
	validated_keys_path=$1
	if [ ! -f "$validated_keys_path" ] || [ -L "$validated_keys_path" ]; then
		return 1
	fi
	validated_keys_size=$(
		/bin/busybox stat -c '%s' -- "$validated_keys_path"
	) || return 1
	if [ "$validated_keys_size" -lt 1 ] ||
		[ "$validated_keys_size" -gt "$IMDS_PUBLIC_KEYS_MAX_BYTES" ]
	then
		return 1
	fi
	if ! /bin/busybox awk '
		/[^ -~]/ { invalid = 1 }
		END { exit invalid ? 1 : 0 }
	' "$validated_keys_path"
	then
		return 1
	fi

	validated_key_count=0
	while IFS= read -r validated_key_line ||
		[ -n "$validated_key_line" ]
	do
		validated_key_count=$((validated_key_count + 1))
		if [ "$validated_key_count" -gt "$IMDS_PUBLIC_KEY_MAX_COUNT" ]; then
			return 1
		fi
		validated_key_size=${#validated_key_line}
		if [ "$validated_key_size" -lt 1 ] ||
			[ "$validated_key_size" -gt "$IMDS_PUBLIC_KEY_MAX_BYTES" ]
		then
			return 1
		fi
		if ! printf '%s\n' "$validated_key_line" > "$metadata_key_line_path"; then
			return 1
		fi
		if ! /usr/bin/ssh-keygen -l -f "$metadata_key_line_path" \
			> "$metadata_key_fingerprint_path" 2>/dev/null
		then
			return 1
		fi
		if ! /bin/busybox awk '
			NR == 1 { valid = NF >= 2 }
			END { exit NR == 1 && valid ? 0 : 1 }
		' "$metadata_key_fingerprint_path"
		then
			return 1
		fi
	done < "$validated_keys_path"
	[ "$validated_key_count" -ge 1 ] || return 1
	printf '%s\n' "$validated_key_count"
}

prepare_metadata_work() {
	metadata_work_dir=$(
		/bin/busybox mktemp -d /tmp/ajo-first-boot.XXXXXX
	) || return 1
	case $metadata_work_dir in
		/tmp/ajo-first-boot.??????) ;;
		*) return 1 ;;
	esac
	metadata_work_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$metadata_work_dir"
	) || return 1
	[ "$metadata_work_state" = '0:0:700:directory' ] || return 1
	metadata_key_line_path=$metadata_work_dir/key-line
	metadata_key_fingerprint_path=$metadata_work_dir/key-fingerprint
}

cleanup_metadata_work() {
	[ -n "$metadata_work_dir" ] || return 0
	case $metadata_work_dir in
		/tmp/ajo-first-boot.??????) ;;
		*) return 1 ;;
	esac
	if [ ! -d "$metadata_work_dir" ] || [ -L "$metadata_work_dir" ]; then
		return 1
	fi
	if ! /bin/busybox rm -rf -- "$metadata_work_dir"; then
		return 1
	fi
	[ ! -e "$metadata_work_dir" ] || return 1
	metadata_work_dir=
	metadata_fetch_fifo=
	metadata_public_keys_path=
	metadata_key_line_path=
	metadata_key_fingerprint_path=
}

render_acme_authority() {
	acme_authority=$1
	acme_url=$2
	acme_target=$3
	acme_temp=$acme_target.ajo
	if ! printf '%s\n' \
		"authority $acme_authority {" \
		"	api url \"$acme_url\"" \
		"	account key \"/etc/acme/$acme_authority.pem\"" \
		"}" \
		"" \
		"domain $applied_hostname {" \
		"	domain key \"/etc/ssl/ajo/$applied_hostname.key\"" \
		"	domain full chain certificate \"/etc/ssl/ajo/$applied_hostname.pem\"" \
		"	challengedir \"/var/www/acme\"" \
		"	sign with $acme_authority" \
		"}" > "$acme_temp"
	then
		/bin/busybox rm -f -- "$acme_temp"
		return 1
	fi
	if ! /bin/busybox chmod 0600 "$acme_temp" ||
		! /bin/busybox chown 0:0 "$acme_temp" ||
		! /bin/busybox mv -f "$acme_temp" "$acme_target"
	then
		/bin/busybox rm -f -- "$acme_temp"
		return 1
	fi
	/bin/busybox sync "$acme_target"
}

# No TLS material for a name other than the one this host just applied survives
# first boot.
#
# The hazard is not hypothetical and it is not about renaming: DigitalOcean builds
# a snapshot from a running host, so a Droplet restored from one arrives with the
# whole filesystem of the host it was cloned from. First boot rewrites
# 10-host.conf and re-renders the ACME configuration, but 20-tls.conf is written
# by renew-cert and nothing here ever touched it -- so it survived naming the OLD
# server_name and the OLD /etc/ssl/ajo/<old>.{pem,key}, which survived too.
# `nginx -t` passes, because every file it references is there, and the clone
# serves the previous host's certificate AND its private key on :443.
#
# On an ordinary reboot the name matches and everything is kept — the host's
# own pair AND every tenant's: an App, environment or preview certificate is
# named strictly under this host (`<unit>.$applied_hostname`), so "foreign"
# means exactly "neither this host's name nor under it". The 2026-08-10 live
# reboot proved the narrower filter wrong: it kept only the host pair,
# discarded every tenant certificate, and nginx could not start against the
# surviving vhosts that referenced them — the host came back without ingress.
#
# It does not make a clone safe. The SSH host key, the machine-id and the ACME
# account key still come across, and the written rule -- do not create Droplets
# from snapshots of booted hosts -- is still the operative one. What this closes
# is the single case where a private key is not merely copied but served.
discard_foreign_tls() {
	tls_site=/etc/nginx/http.d/20-tls.conf
	if [ -e "$tls_site" ] || [ -L "$tls_site" ]; then
		if [ -L "$tls_site" ] || [ ! -f "$tls_site" ]; then
			return 1
		fi
		if ! /bin/busybox grep -Fxq "	server_name $applied_hostname;" \
			"$tls_site"
		then
			/bin/busybox rm -f -- "$tls_site" || return 1
			printf '[ajo] discarded a TLS site issued to another host\n'
		fi
	fi

	# The certificate and key too, not only the block that served them. A private
	# key belonging to another host is duplication whether or not nginx offers
	# it, and leaving it would also let a later renew-cert pick it back up.
	for tls_material in /etc/ssl/ajo/*; do
		if [ ! -e "$tls_material" ] && [ ! -L "$tls_material" ]; then
			continue
		fi
		case ${tls_material##*/} in
			"$applied_hostname.pem" | "$applied_hostname.key" | \
			*".$applied_hostname.pem" | *".$applied_hostname.key") continue ;;
		esac
		/bin/busybox rm -rf -- "$tls_material" || return 1
		printf '[ajo] discarded TLS material for another host\n'
	done
}

render_ingress_site() {
	# The half of floor row B6 that accepts. The refusal is baked; this names the
	# host, and the name can only come from the metadata service, so it can only
	# be written here.
	#
	# It proxies to the loopback port an App is deployed on, and maps the
	# upstream being absent to 503 rather than nginx's default 502. The
	# distinction is not cosmetic: 502 says the thing behind me answered badly,
	# 503 says there is nothing behind me yet, and on a host with no App the
	# second one is true.
	#
	# That also keeps the boot test honest. With no App deployed the named Host
	# still answers 503 while an unknown Host gets no response line at all, which
	# is what proves Host-based selection -- the body was never the point.
	#
	# The ACME challenge location is here from the start. It costs nothing while
	# unused, and adding it later would mean rewriting a file that nginx is
	# already serving.
	case $applied_hostname in
		'' | unavailable) return 1 ;;
		*[!a-z0-9.-]* | -* | *- | .* | *.) return 1 ;;
	esac

	ingress_site_temp=/etc/nginx/http.d/10-host.conf.ajo
	if ! printf '%s\n' \
		"server {" \
		"	listen 80;" \
		"	listen [::]:80;" \
		"	server_name $applied_hostname;" \
		"	limit_conn ajo_per_ip 32;" \
		"	location /.well-known/acme-challenge/ {" \
		"		alias /var/www/acme/;" \
		"	}" \
		"	location / {" \
		"		proxy_pass http://127.0.0.1:8080;" \
		"		proxy_http_version 1.1;" \
		"		proxy_buffering off;" \
		"		proxy_set_header Host \$host;" \
		"		proxy_set_header X-Forwarded-For \$remote_addr;" \
		"		proxy_set_header X-Forwarded-Proto \$scheme;" \
		"		proxy_connect_timeout 5s;" \
		"		proxy_read_timeout 30s;" \
		"		proxy_intercept_errors on;" \
		"		error_page 502 504 = @absent;" \
		"	}" \
		"	location @absent {" \
		"		return 503;" \
		"	}" \
		"}" > "$ingress_site_temp"
	then
		/bin/busybox rm -f -- "$ingress_site_temp"
		return 1
	fi
	if ! /bin/busybox chmod 0644 "$ingress_site_temp" ||
		! /bin/busybox chown 0:0 "$ingress_site_temp" ||
		! /bin/busybox mv -f "$ingress_site_temp" /etc/nginx/http.d/10-host.conf
	then
		/bin/busybox rm -f -- "$ingress_site_temp"
		return 1
	fi
	/bin/busybox sync /etc/nginx/http.d/10-host.conf || return 1

	discard_foreign_tls || return 1

	# The init script does this before its own `nginx -t`, and so must we: nginx
	# resolves the pid directory while parsing, so checking a config without it
	# fails for a reason that has nothing to do with the config.
	/bin/busybox mkdir -p /run/nginx || return 1
	/bin/busybox chown nginx:nginx /run/nginx || return 1

	# Fail closed on the config, not on the first request. OpenRC starts nginx
	# only after this service succeeds, so a config that cannot parse must stop
	# the host from reporting ready rather than leave nginx dead behind a host
	# that says it is fine.
	#
	# And say WHY. A fail-closed step that swallows its diagnostic turns a
	# one-line config error into a boot that degrades with no explanation.
	ingress_check_output=/tmp/ajo-nginx-check
	if ! /usr/sbin/nginx -t > "$ingress_check_output" 2>&1; then
		while IFS= read -r ingress_check_line || [ -n "$ingress_check_line" ]; do
			printf '[ajo] [error] nginx: %s\n' "$ingress_check_line" >&2
		done < "$ingress_check_output"
		/bin/busybox rm -f -- "$ingress_check_output"
		return 1
	fi
	/bin/busybox rm -f -- "$ingress_check_output"

	# The ACME configuration is rendered here for the same reason the vhost is:
	# it needs the host's name, and the name only exists after the metadata
	# service has been read.
	#
	# One file, one authority, baked at build time. Rendering two and letting a
	# flag choose is what put an unexercised production path on a nightly timer.
	render_acme_authority "$AJO_ACME_AUTHORITY" "$AJO_ACME_DIRECTORY" \
		/etc/acme-client.conf || return 1

	printf '[ajo] ingress-ready host=%s\n' "$applied_hostname"
}

seal_metadata_route() {
	# Blocks IMDS for the OPERATOR uid, not for the host. Rootless Podman runs
	# every helper as ajo-ops, so pasta proxies a tenant's traffic under uid 1000
	# and this rule is the container boundary the floor asks for. Root is
	# untouched.
	#
	# A host-wide DROP was tried first and it BRICKS THE HOST: this service runs
	# on every boot, not only the first, and re-reads IMDS every time. Measured
	# 2026-07-25 -- the second boot degraded with imds_id_fetch_exhausted,
	# authorized_key_count=0, and OpenRC then refused to start sshd because
	# ajo-first-boot had failed. Unreachable, permanently. Floor row B6 says
	# "unreachable from container namespaces" and means exactly that.
	if ! /usr/sbin/iptables -C OUTPUT -d 169.254.169.254/32 \
		-m owner --uid-owner 1000 -j DROP 2>/dev/null
	then
		/usr/sbin/iptables -A OUTPUT -d 169.254.169.254/32 \
			-m owner --uid-owner 1000 -j DROP || return 1
	fi
	/usr/sbin/iptables -C OUTPUT -d 169.254.169.254/32 \
		-m owner --uid-owner 1000 -j DROP 2>/dev/null || return 1

	# Persist it, so the seal survives a reboot: the iptables service restores
	# this file from the boot runlevel, before networking comes up in default.
	seal_temp=/etc/iptables/rules-save.ajo
	if ! /usr/sbin/iptables-save > "$seal_temp"; then
		/bin/busybox rm -f -- "$seal_temp"
		return 1
	fi
	if ! /bin/busybox grep -Fq '169.254.169.254' "$seal_temp"; then
		/bin/busybox rm -f -- "$seal_temp"
		return 1
	fi
	if ! /bin/busybox chmod 0644 "$seal_temp" ||
		! /bin/busybox chown 0:0 "$seal_temp" ||
		! /bin/busybox mv -f "$seal_temp" /etc/iptables/rules-save
	then
		/bin/busybox rm -f -- "$seal_temp"
		return 1
	fi
	/bin/busybox sync /etc/iptables/rules-save || return 1
	/bin/busybox grep -Fq '169.254.169.254' /etc/iptables/rules-save || return 1
	# The kernel rule is the only evidence this boundary is up, and the console
	# is the only thing the boot test can read. An Owner watching a first boot
	# wants to know the tenant boundary came up too, so this is operational
	# output rather than a line added to make a test possible.
	printf '[ajo] metadata-sealed uid=1000 address=169.254.169.254\n'
}

prepare_grow_work() {
	grow_work_dir=$(
		/bin/busybox mktemp -d /tmp/ajo-grow.XXXXXX
	) || return 1
	case $grow_work_dir in
		/tmp/ajo-grow.??????) ;;
		*) return 1 ;;
	esac
	grow_work_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$grow_work_dir"
	) || return 1
	[ "$grow_work_state" = '0:0:700:directory' ] || return 1
	grow_table_path=$grow_work_dir/partition-table
	grow_stdout_path=$grow_work_dir/stdout
	grow_stderr_path=$grow_work_dir/stderr
}

cleanup_grow_work() {
	[ -n "$grow_work_dir" ] || return 0
	case $grow_work_dir in
		/tmp/ajo-grow.??????) ;;
		*) return 1 ;;
	esac
	if [ ! -d "$grow_work_dir" ] || [ -L "$grow_work_dir" ]; then
		return 1
	fi
	if ! /bin/busybox rm -rf -- "$grow_work_dir"; then
		return 1
	fi
	[ ! -e "$grow_work_dir" ] || return 1
	grow_work_dir=
	grow_table_path=
	grow_stdout_path=
	grow_stderr_path=
}

replay_grow_diagnostics() {
	diagnostic_context=$1
	diagnostic_path=$2
	if [ ! -f "$diagnostic_path" ] || [ -L "$diagnostic_path" ]; then
		error "$diagnostic_context produced no readable diagnostic"
		return
	fi
	while IFS= read -r diagnostic_line || [ -n "$diagnostic_line" ]; do
		error "$diagnostic_context: $diagnostic_line"
	done < "$diagnostic_path"
}

read_uint_file() {
	uint_path=$1
	/bin/busybox awk '
		NR == 1 && $0 ~ /^[0-9]+$/ {
			print
			valid = 1
			next
		}
		{ valid = 0 }
		END { exit NR == 1 && valid ? 0 : 1 }
	' "$uint_path"
}

detect_root_storage() {
	root_mount_fields=$(
		/bin/busybox awk '
			$5 == "/" {
				root_count++
				separator = 0
				for (field = 6; field <= NF; field++) {
					if ($field == "-") {
						separator = field
						break
					}
				}
				if (separator &&
				    $(separator + 1) == "ext4" &&
				    $(separator + 2) ~ /^\/dev\/[^[:space:]]+$/) {
					print $3 "|" $(separator + 2)
					valid = 1
				}
			}
			END { exit root_count == 1 && valid ? 0 : 1 }
		' /proc/self/mountinfo
	) || return 1
	IFS='|' read -r root_mount_device root_mount_source <<EOF
$root_mount_fields
EOF
	root_partition=$(
		/bin/busybox readlink -f "$root_mount_source"
	) || return 1
	case $root_partition in
		/dev/*) ;;
		*) return 1 ;;
	esac
	[ -b "$root_partition" ] || return 1
	root_partition_name=${root_partition##*/}
	root_partition_class=/sys/class/block/$root_partition_name
	root_partition_sysfs=$(
		/bin/busybox readlink -f "$root_partition_class"
	) || return 1
	[ -r "$root_partition_class/dev" ] &&
		[ -r "$root_partition_class/partition" ] &&
		[ -r "$root_partition_class/size" ] || return 1
	partition_mount_device=$(
		/bin/busybox awk '
			NR == 1 && $0 ~ /^[0-9]+:[0-9]+$/ {
				printf "%s", $0
				valid = 1
			}
			END { exit NR == 1 && valid ? 0 : 1 }
		' "$root_partition_class/dev"
	) || return 1
	[ "$partition_mount_device" = "$root_mount_device" ] || return 1
	root_partition_number=$(
		read_uint_file "$root_partition_class/partition"
	) || return 1
	[ "$root_partition_number" -eq 1 ] || return 1

	root_device_sysfs=${root_partition_sysfs%/*}
	[ "$root_device_sysfs" != "$root_partition_sysfs" ] || return 1
	root_device_name=${root_device_sysfs##*/}
	root_device_class=/sys/class/block/$root_device_name
	observed_device_sysfs=$(
		/bin/busybox readlink -f "$root_device_class"
	) || return 1
	[ "$observed_device_sysfs" = "$root_device_sysfs" ] || return 1
	root_device=/dev/$root_device_name
	[ -b "$root_device" ] || return 1
	[ -r "$root_device_class/size" ] || return 1
	device_size_sectors=$(
		read_uint_file "$root_device_class/size"
	) || return 1
	[ "$device_size_sectors" -gt 0 ] || return 1
}

read_partition_table() {
	: > "$grow_stderr_path" || return 1
	if /sbin/sfdisk --dump "$root_device" \
		> "$grow_table_path" 2> "$grow_stderr_path"
	then
		:
	else
		replay_grow_diagnostics 'sfdisk read' "$grow_stderr_path"
		return 1
	fi
	table_fields=$(
		/bin/busybox awk -v root="$root_partition" '
			function named_value(record, name,    marker, position, value) {
				marker = name "="
				position = index(record, marker)
				if (!position)
					return ""
				value = substr(record, position + length(marker))
				sub(/,.*/, "", value)
				gsub(/[[:space:]]/, "", value)
				return value
			}
			$1 == "label:" {
				label = $2
				label_count++
				next
			}
			$1 == "label-id:" {
				label_id = $2
				label_id_count++
				next
			}
			$1 == "first-lba:" {
				first_lba = $2
				first_count++
				next
			}
			$1 == "last-lba:" {
				last_lba = $2
				last_count++
				next
			}
			$1 == "sector-size:" {
				sector_size = $2
				sector_count++
				next
			}
			$2 == ":" && $1 ~ /^\/dev\// {
				partition_count++
				if ($1 != root)
					invalid = 1
				start = named_value($0, "start")
				size = named_value($0, "size")
				type = toupper(named_value($0, "type"))
				uuid = named_value($0, "uuid")
			}
			END {
				if (label != "gpt" ||
				    label_count != 1 || label_id_count != 1 ||
				    first_count != 1 || last_count != 1 ||
				    sector_count != 1 || partition_count != 1 ||
				    first_lba !~ /^[0-9]+$/ ||
				    last_lba !~ /^[0-9]+$/ ||
				    sector_size !~ /^[0-9]+$/ ||
				    start !~ /^[0-9]+$/ || size !~ /^[0-9]+$/ ||
				    type != \
				    "0FC63DAF-8483-4772-8E79-3D69D8477DE4")
					invalid = 1
				if (!invalid)
					print label_id "|" first_lba "|" last_lba "|" \
						sector_size "|" start "|" size "|" uuid "|" type
				exit invalid ? 1 : 0
			}
		' "$grow_table_path"
	) || return 1
	IFS='|' read -r table_disk_uuid table_first_lba table_last_lba \
		table_sector_size table_partition_start table_partition_size \
		table_partition_uuid table_partition_type <<EOF
$table_fields
EOF
	if [ "$table_first_lba" -ne 2048 ] ||
		[ "$table_sector_size" -ne 512 ] ||
		[ "$table_partition_start" -ne 2048 ] ||
		[ "$table_partition_size" -le 0 ]
	then
		return 1
	fi
	table_partition_end=$(
		/bin/busybox awk \
			-v start="$table_partition_start" \
			-v size="$table_partition_size" '
			BEGIN {
				end = start + size - 1
				if (end < start || end != int(end))
					exit 1
				printf "%.0f\n", end
			}
		'
	) || return 1
	if [ "$table_partition_end" -gt "$table_last_lba" ]; then
		return 1
	fi
}

verify_partition_boot_contract() {
	: > "$grow_stderr_path" || return 1
	if partition_label=$(
		/sbin/sfdisk --part-label "$root_device" 1 \
			2> "$grow_stderr_path"
	); then
		:
	else
		replay_grow_diagnostics \
			'sfdisk partition-name read' "$grow_stderr_path"
		grow_failure_reason=root_partition_name_read_failed
		return 1
	fi
	if [ "$partition_label" != root ]; then
		grow_failure_reason=root_partition_name_invalid
		return 1
	fi
	: > "$grow_stderr_path" || return 1
	if partition_attributes=$(
		/sbin/sfdisk --part-attrs "$root_device" 1 \
			2> "$grow_stderr_path"
	); then
		:
	else
		replay_grow_diagnostics \
			'sfdisk partition-attributes read' "$grow_stderr_path"
		grow_failure_reason=root_partition_attributes_read_failed
		return 1
	fi
	if [ "$partition_attributes" != LegacyBIOSBootable ]; then
		grow_failure_reason=root_partition_boot_attribute_invalid
		return 1
	fi
}

partition_fills_label() {
	partition_tail_sectors=$((table_last_lba - table_partition_end))
	[ "$partition_tail_sectors" -ge 0 ] &&
		[ "$partition_tail_sectors" -lt "$table_first_lba" ]
}

read_filesystem_geometry() {
	: > "$grow_stderr_path" || return 1
	if /usr/sbin/dumpe2fs -h "$root_partition" \
		> "$grow_stdout_path" 2> "$grow_stderr_path"
	then
		:
	else
		replay_grow_diagnostics 'dumpe2fs' "$grow_stderr_path"
		return 1
	fi
	filesystem_fields=$(
		/bin/busybox awk -F ':' '
			$1 == "Block count" {
				value = $2
				gsub(/[[:space:]]/, "", value)
				block_count = value
				block_count_rows++
			}
			$1 == "Block size" {
				value = $2
				gsub(/[[:space:]]/, "", value)
				block_size = value
				block_size_rows++
			}
			END {
				if (block_count_rows != 1 || block_size_rows != 1 ||
				    block_count !~ /^[0-9]+$/ ||
				    block_size !~ /^[0-9]+$/ ||
				    block_count == 0 || block_size == 0)
					exit 1
				print block_count "|" block_size
			}
		' "$grow_stdout_path"
	) || return 1
	IFS='|' read -r filesystem_blocks filesystem_block_size <<EOF
$filesystem_fields
EOF
	filesystem_bytes=$(
		/bin/busybox awk \
			-v blocks="$filesystem_blocks" \
			-v block_size="$filesystem_block_size" '
			BEGIN {
				bytes = blocks * block_size
				if (bytes <= 0 || bytes != int(bytes))
					exit 1
				printf "%.0f\n", bytes
			}
		'
	) || return 1
}

verify_root_quota_features() {
	: > "$grow_stderr_path" || return 1
	if /usr/sbin/dumpe2fs -h "$root_partition" \
		> "$grow_stdout_path" 2> "$grow_stderr_path"
	then
		:
	else
		replay_grow_diagnostics 'dumpe2fs quota features' "$grow_stderr_path"
		return 1
	fi
	/bin/busybox awk -F ':' '
		$1 == "Filesystem features" {
			for (field = 2; field <= NF; field++) {
				count = split($field, features, /[[:space:]]+/)
				for (feature_index = 1; feature_index <= count; feature_index++) {
					if (features[feature_index] == "quota") quota++
					if (features[feature_index] == "project") project++
				}
			}
			rows++
		}
		END { exit rows == 1 && quota == 1 && project == 1 ? 0 : 1 }
	' "$grow_stdout_path"
}

verify_partition_filesystem_size() {
	partition_bytes=$(
		/bin/busybox awk \
			-v sectors="$table_partition_size" '
			BEGIN {
				bytes = sectors * 512
				if (bytes <= 0 || bytes != int(bytes))
					exit 1
				printf "%.0f\n", bytes
			}
		'
	) || return 1
	# A partition is a whole number of 512-byte sectors, which is rarely a whole
	# number of filesystem blocks, so the filesystem can never match it exactly.
	# Observed: an 8 GiB grow leaves a 16775135-sector partition, 3584 bytes
	# short of a 4 KiB boundary. Require that it fills the partition to within
	# one block, and never exceeds it.
	if [ "$filesystem_bytes" -gt "$partition_bytes" ]; then
		return 1
	fi
	unused_bytes=$((partition_bytes - filesystem_bytes))
	[ "$unused_bytes" -lt "$filesystem_block_size" ]
}

verify_partition_identity_preserved() {
	[ "$table_disk_uuid" = "$original_disk_uuid" ] &&
		[ "$table_partition_uuid" = "$original_partition_uuid" ] &&
		[ "$table_partition_type" = "$original_partition_type" ] &&
		[ "$table_partition_start" -eq "$original_partition_start" ]
}

grow_root_filesystem() {
	grow_failure_reason=storage_growth_failed
	growth_occurred=unavailable
	filesystem_size_bytes=unavailable
	if ! prepare_grow_work; then
		grow_failure_reason=storage_staging_failed
		return 1
	fi
	if ! detect_root_storage; then
		grow_failure_reason=root_storage_detection_failed
		return 1
	fi
	if ! read_partition_table; then
		grow_failure_reason=root_partition_table_invalid
		return 1
	fi
	if ! verify_partition_boot_contract; then
		return 1
	fi

	original_disk_uuid=$table_disk_uuid
	original_partition_uuid=$table_partition_uuid
	original_partition_type=$table_partition_type
	original_partition_start=$table_partition_start
	original_partition_size=$table_partition_size
	label_device_last_lba=$((table_last_lba + GPT_TRAILING_SECTORS))
	device_last_lba=$((device_size_sectors - 1))
	if [ "$device_last_lba" -lt "$label_device_last_lba" ]; then
		grow_failure_reason=gpt_exceeds_root_device
		return 1
	fi

	if ! read_filesystem_geometry; then
		grow_failure_reason=root_filesystem_geometry_invalid
		return 1
	fi
	if ! verify_root_quota_features; then
		grow_failure_reason=root_filesystem_quota_features_invalid
		return 1
	fi
	filesystem_blocks_before=$filesystem_blocks
	filesystem_block_size_before=$filesystem_block_size
	filesystem_bytes_before=$filesystem_bytes

	partition_table_changed=no
	if [ "$device_last_lba" -gt "$label_device_last_lba" ]; then
		: > "$grow_stdout_path" || return 1
		if /sbin/sfdisk --lock=yes --no-reread --no-tell-kernel \
			--relocate gpt-bak-std "$root_device" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'sfdisk GPT relocation' "$grow_stdout_path"
			grow_failure_reason=gpt_backup_relocation_failed
			return 1
		fi
		if ! read_partition_table; then
			grow_failure_reason=relocated_gpt_invalid
			return 1
		fi
		if ! verify_partition_identity_preserved; then
			grow_failure_reason=gpt_relocation_changed_partition
			return 1
		fi
		if ! verify_partition_boot_contract; then
			return 1
		fi
		label_device_last_lba=$((table_last_lba + GPT_TRAILING_SECTORS))
		if [ "$device_last_lba" -ne "$label_device_last_lba" ]; then
			grow_failure_reason=gpt_backup_relocation_unverified
			return 1
		fi
	fi

	if ! partition_fills_label; then
		: > "$grow_stdout_path" || return 1
		if printf ', +\n' |
			/sbin/sfdisk --lock=yes --no-reread --no-tell-kernel \
				-N 1 "$root_device" \
				> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'sfdisk root-partition resize' "$grow_stdout_path"
			grow_failure_reason=root_partition_resize_failed
			return 1
		fi
		partition_table_changed=yes
		if ! read_partition_table; then
			grow_failure_reason=resized_root_partition_table_invalid
			return 1
		fi
		if ! verify_partition_identity_preserved; then
			grow_failure_reason=root_partition_identity_changed
			return 1
		fi
		if [ "$table_partition_size" -le "$original_partition_size" ]; then
			grow_failure_reason=root_partition_did_not_grow
			return 1
		fi
		if ! partition_fills_label; then
			grow_failure_reason=root_partition_does_not_fill_device
			return 1
		fi
		if ! verify_partition_boot_contract; then
			return 1
		fi
		: > "$grow_stdout_path" || return 1
		if /sbin/sfdisk --verify "$root_device" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'sfdisk root-partition verification' "$grow_stdout_path"
			grow_failure_reason=root_partition_verification_failed
			return 1
		fi
	fi

	if [ "$partition_table_changed" = yes ]; then
		: > "$grow_stdout_path" || return 1
		if /usr/sbin/partx --update --nr 1 "$root_device" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics \
				'partx root-partition update' "$grow_stdout_path"
			grow_failure_reason=root_partition_reread_failed
			return 1
		fi
	fi
	kernel_partition_size=$(
		read_uint_file "$root_partition_class/size"
	) || {
		grow_failure_reason=kernel_partition_size_read_failed
		return 1
	}
	if [ "$kernel_partition_size" -ne "$table_partition_size" ]; then
		grow_failure_reason=kernel_partition_size_stale
		return 1
	fi

	if verify_partition_filesystem_size; then
		growth_occurred=no
		filesystem_size_bytes=$filesystem_bytes
	elif [ "$filesystem_bytes" -lt "$partition_bytes" ]; then
		filesystem_size_bytes=unavailable
		: > "$grow_stdout_path" || return 1
		if /usr/sbin/resize2fs "$root_partition" \
			> "$grow_stdout_path" 2>&1
		then
			:
		else
			replay_grow_diagnostics 'resize2fs' "$grow_stdout_path"
			grow_failure_reason=root_filesystem_resize_failed
			return 1
		fi
		if ! read_filesystem_geometry; then
			grow_failure_reason=resized_root_filesystem_geometry_invalid
			return 1
		fi
		if [ "$filesystem_block_size" -ne "$filesystem_block_size_before" ]; then
			grow_failure_reason=root_filesystem_block_size_changed
			return 1
		fi
		if [ "$filesystem_blocks" -le "$filesystem_blocks_before" ]; then
			grow_failure_reason=root_filesystem_did_not_grow
			return 1
		fi
		if ! verify_partition_filesystem_size; then
			grow_failure_reason=root_filesystem_does_not_fill_partition
			return 1
		fi
		growth_occurred=yes
		filesystem_size_bytes=$filesystem_bytes
	else
		grow_failure_reason=root_filesystem_exceeds_partition
		return 1
	fi
	if ! verify_root_quota_features; then
		grow_failure_reason=resized_root_filesystem_quota_features_invalid
		return 1
	fi

	if [ "$growth_occurred" = no ]; then
		if [ "$partition_table_changed" != no ] ||
			[ "$filesystem_bytes" -ne "$filesystem_bytes_before" ]
		then
			grow_failure_reason=storage_noop_unverified
			return 1
		fi
	fi
	if ! cleanup_grow_work; then
		grow_failure_reason=storage_cleanup_failed
		return 1
	fi
}

fetch_metadata_leaf() {
	metadata_leaf=$1
	metadata_max_bytes=$2
	metadata_output_path=$3
	case $metadata_leaf in
		id|hostname|public-keys) ;;
		*) return 1 ;;
	esac
	case $metadata_output_path in
		"$metadata_work_dir"/*) ;;
		*) return 1 ;;
	esac
	metadata_url=$IMDS_BASE_URL/$metadata_leaf
	metadata_capture_bytes=$((metadata_max_bytes + 1))
	metadata_attempt=1
	while [ "$metadata_attempt" -le "$IMDS_ATTEMPT_LIMIT" ]; do
		metadata_fetch_fifo=$metadata_work_dir/fetch.fifo
		if [ -e "$metadata_fetch_fifo" ] ||
			[ -L "$metadata_fetch_fifo" ] ||
			[ -e "$metadata_output_path" ] ||
			[ -L "$metadata_output_path" ]
		then
			return 1
		fi
		if ! /bin/busybox mkfifo -m 0600 "$metadata_fetch_fifo"; then
			return 1
		fi
		(
			/bin/busybox timeout -s KILL "$IMDS_DEADLINE_SECONDS" \
				/usr/bin/wget \
				--connect-timeout="$IMDS_CONNECT_TIMEOUT_SECONDS" \
				--read-timeout="$IMDS_READ_TIMEOUT_SECONDS" \
				--max-redirect=0 \
				--no-proxy \
				--tries=1 \
				--quiet \
				--output-document=- \
				"$metadata_url"
		) > "$metadata_fetch_fifo" 2>/dev/null &
		metadata_fetch_pid=$!
		metadata_reader_status=0
		if /bin/busybox head -c "$metadata_capture_bytes" \
			< "$metadata_fetch_fifo" > "$metadata_output_path"
		then
			metadata_reader_status=0
		else
			metadata_reader_status=$?
		fi
		metadata_wget_status=0
		if wait "$metadata_fetch_pid"; then
			metadata_wget_status=0
		else
			metadata_wget_status=$?
		fi
		if ! /bin/busybox rm -f -- "$metadata_fetch_fifo"; then
			return 1
		fi
		metadata_fetch_fifo=
		if [ ! -f "$metadata_output_path" ] ||
			[ -L "$metadata_output_path" ]
		then
			return 1
		fi
		metadata_response_size=$(
			/bin/busybox stat -c '%s' -- "$metadata_output_path"
		) || return 1
		if [ "$metadata_response_size" -gt "$metadata_max_bytes" ]; then
			return 2
		fi
		if [ "$metadata_reader_status" -eq 0 ] &&
			[ "$metadata_wget_status" -eq 0 ]
		then
			return 0
		fi
		if ! /bin/busybox rm -f -- "$metadata_output_path"; then
			return 1
		fi
		if [ "$metadata_attempt" -lt "$IMDS_ATTEMPT_LIMIT" ]; then
			/bin/busybox sleep "$IMDS_RETRY_DELAY_SECONDS" || return 1
		fi
		metadata_attempt=$((metadata_attempt + 1))
	done
	return 1
}

write_machine_id() {
	if ! /bin/busybox hexdump -n 16 -e '16/1 "%02x"' /dev/urandom; then
		return 1
	fi
	printf '\n'
}

write_receipt_content() {
	printf '%s\n' \
		"schema	ajo.firstboot.receipt/v3" \
		"result	$receipt_result" \
		"machine_id	$machine_id" \
		"host_key_type	ssh-ed25519" \
		"host_key_fingerprint	$host_key_fingerprint" \
		"dmi_vendor	$dmi_vendor" \
		"instance_id	$instance_id" \
		"hostname	$applied_hostname" \
		"authorized_key_count	$authorized_key_count" \
		"growth_occurred	$growth_occurred" \
		"filesystem_size_bytes	$filesystem_size_bytes" \
		"reason	$receipt_reason"
}

write_state_content() {
	printf '%s\n' \
		"schema	ajo.hostimage.state/v1" \
		"result	$receipt_result" \
		"host_key_type	ssh-ed25519" \
		"host_key_fingerprint	$host_key_fingerprint" \
		"dmi_vendor	$dmi_vendor" \
		"hostname	$applied_hostname" \
		"authorized_key_count	$authorized_key_count" \
		"growth_occurred	$growth_occurred" \
		"filesystem_size_bytes	$filesystem_size_bytes" \
		"reason	$receipt_reason"
}

validate_receipt() {
	validated_receipt_path=$1
	if [ ! -f "$validated_receipt_path" ] ||
		[ -L "$validated_receipt_path" ]
	then
		return 1
	fi
	/bin/busybox awk -F '	' \
		-v result="$receipt_result" \
		-v machine="$machine_id" \
		-v fingerprint="$host_key_fingerprint" \
		-v vendor="$dmi_vendor" \
		-v instance="$instance_id" \
		-v hostname="$applied_hostname" \
		-v key_count="$authorized_key_count" \
		-v growth="$growth_occurred" \
		-v filesystem_size="$filesystem_size_bytes" \
		-v reason="$receipt_reason" '
		NR == 1 { valid = $0 == "schema\tajo.firstboot.receipt/v3" }
		NR == 2 { valid = valid && $1 == "result" && $2 == result && NF == 2 }
		NR == 3 { valid = valid && $1 == "machine_id" && $2 == machine && NF == 2 }
		NR == 4 { valid = valid && $0 == "host_key_type\tssh-ed25519" }
		NR == 5 {
			valid = valid && $1 == "host_key_fingerprint" &&
				$2 == fingerprint && NF == 2
		}
		NR == 6 { valid = valid && $1 == "dmi_vendor" && $2 == vendor && NF == 2 }
		NR == 7 {
			valid = valid && $1 == "instance_id" &&
				$2 == instance && NF == 2
		}
		NR == 8 { valid = valid && $1 == "hostname" && $2 == hostname && NF == 2 }
		NR == 9 {
			valid = valid && $1 == "authorized_key_count" &&
				$2 == key_count && NF == 2
		}
		NR == 10 {
			valid = valid && $1 == "growth_occurred" &&
				$2 == growth && NF == 2 &&
				(growth == "yes" || growth == "no" ||
				growth == "unavailable")
		}
		NR == 11 {
			valid = valid && $1 == "filesystem_size_bytes" &&
				$2 == filesystem_size && NF == 2 &&
				(filesystem_size == "unavailable" ||
				filesystem_size ~ /^[1-9][0-9]*$/)
		}
		NR == 12 { valid = valid && $1 == "reason" && $2 == reason && NF == 2 }
		END {
			if (result == "ready" &&
			    (growth == "unavailable" ||
			    filesystem_size == "unavailable"))
				valid = 0
			exit NR == 12 && valid ? 0 : 1
		}
	' "$validated_receipt_path"
}

validate_state() {
	validated_state_path=$1
	if [ ! -f "$validated_state_path" ] ||
		[ -L "$validated_state_path" ]
	then
		return 1
	fi
	/bin/busybox awk -F '	' \
		-v result="$receipt_result" \
		-v fingerprint="$host_key_fingerprint" \
		-v vendor="$dmi_vendor" \
		-v hostname="$applied_hostname" \
		-v key_count="$authorized_key_count" \
		-v growth="$growth_occurred" \
		-v filesystem_size="$filesystem_size_bytes" \
		-v reason="$receipt_reason" '
		NR == 1 {
			valid = $1 == "schema" &&
				$2 == "ajo.hostimage.state/v1" && NF == 2
		}
		NR == 2 { valid = valid && $1 == "result" && $2 == result && NF == 2 }
		NR == 3 {
			valid = valid && $1 == "host_key_type" &&
				$2 == "ssh-ed25519" && NF == 2
		}
		NR == 4 {
			valid = valid && $1 == "host_key_fingerprint" &&
				$2 == fingerprint && NF == 2
		}
		NR == 5 { valid = valid && $1 == "dmi_vendor" && $2 == vendor && NF == 2 }
		NR == 6 { valid = valid && $1 == "hostname" && $2 == hostname && NF == 2 }
		NR == 7 {
			valid = valid && $1 == "authorized_key_count" &&
				$2 == key_count && NF == 2
		}
		NR == 8 {
			valid = valid && $1 == "growth_occurred" &&
				$2 == growth && NF == 2 &&
				(growth == "yes" || growth == "no" ||
				growth == "unavailable")
		}
		NR == 9 {
			valid = valid && $1 == "filesystem_size_bytes" &&
				$2 == filesystem_size && NF == 2 &&
				(filesystem_size == "unavailable" ||
				filesystem_size ~ /^[1-9][0-9]*$/)
		}
		NR == 10 { valid = valid && $1 == "reason" && $2 == reason && NF == 2 }
		END {
			if (result == "ready" &&
			    (growth == "unavailable" ||
			    filesystem_size == "unavailable"))
				valid = 0
			exit NR == 10 && valid ? 0 : 1
		}
	' "$validated_state_path"
}

discard_atomic_temps() {
	discard_status=0
	for discard_path in "$atomic_public_temp" "$atomic_temp"; do
		[ -n "$discard_path" ] || continue
		if [ -e "$discard_path" ] || [ -L "$discard_path" ]; then
			if ! /bin/busybox rm -f -- "$discard_path"; then
				discard_status=1
			fi
			if [ -e "$discard_path" ] || [ -L "$discard_path" ]; then
				discard_status=1
			fi
		fi
	done
	[ "$discard_status" -eq 0 ]
}

remove_new_host_key() {
	remove_status=0
	if [ -e "$host_key_path" ] || [ -L "$host_key_path" ]; then
		if [ -L "$host_key_path" ] || [ ! -f "$host_key_path" ]; then
			return 1
		fi
		remove_digest=$(file_digest "$host_key_path") || return 1
		[ -n "$new_private_digest" ] || return 1
		[ "$remove_digest" = "$new_private_digest" ] || return 1
		if ! /bin/busybox rm -f -- "$host_key_path"; then
			return 1
		fi
		if [ -e "$host_key_path" ] || [ -L "$host_key_path" ]; then
			return 1
		fi
	fi
	if [ -e "$host_public_path" ] || [ -L "$host_public_path" ]; then
		if [ -L "$host_public_path" ] || [ ! -f "$host_public_path" ]; then
			return 1
		fi
		remove_digest=$(file_digest "$host_public_path") || return 1
		[ -n "$new_public_digest" ] || return 1
		[ "$remove_digest" = "$new_public_digest" ] || return 1
		if ! /bin/busybox rm -f -- "$host_public_path"; then
			remove_status=1
		fi
		if [ -e "$host_public_path" ] || [ -L "$host_public_path" ]; then
			remove_status=1
		fi
	fi
	if ! /bin/busybox sync /etc/ssh; then
		remove_status=1
	fi
	[ "$remove_status" -eq 0 ]
}

atomic_write() {
	atomic_kind=$1
	atomic_temp=
	atomic_public_temp=
	case $atomic_kind in
		machine_id)
			atomic_target=$machine_id_path
			atomic_parent=/etc
			atomic_mode=0444
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		host_key)
			atomic_target=$host_key_path
			atomic_parent=/etc/ssh
			atomic_mode=0600
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		hostname)
			atomic_target=$hostname_path
			atomic_parent=/etc
			atomic_mode=0644
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		authorized_keys)
			atomic_target=$authorized_keys_path
			atomic_parent=/home/ajo-ops/.ssh
			atomic_mode=0600
			atomic_owner=1000:1000
			atomic_parent_state='1000:1000:700:directory'
			;;
		receipt)
			atomic_target=$receipt_path
			atomic_parent=/var/lib/ajo
			atomic_mode=0600
			atomic_owner=0:0
			atomic_parent_state='0:0:700:directory'
			;;
		state)
			atomic_target=$state_path
			atomic_parent=/var/lib/ajo-state
			atomic_mode=0644
			atomic_owner=0:0
			atomic_parent_state='0:0:755:directory'
			;;
		*) return 1 ;;
	esac
	if [ ! -d "$atomic_parent" ] || [ -L "$atomic_parent" ]; then
		return 1
	fi
	observed_parent_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$atomic_parent"
	) || return 1
	[ "$observed_parent_state" = "$atomic_parent_state" ] || return 1
	[ ! -L "$atomic_target" ] || return 1
	if [ -e "$atomic_target" ] && [ ! -f "$atomic_target" ]; then
		return 1
	fi
	if [ "$atomic_kind" = host_key ]; then
		[ ! -L "$host_public_path" ] || return 1
		if [ -e "$atomic_target" ] || [ -e "$host_public_path" ]; then
			return 1
		fi
	fi
	atomic_temp=$(
		/bin/busybox mktemp "$atomic_parent/.ajo.${atomic_target##*/}.XXXXXX"
	) || return 1
	if [ ! -f "$atomic_temp" ] || [ -L "$atomic_temp" ]; then
		discard_atomic_temps
		return 1
	fi
	atomic_parent_device=$(
		/bin/busybox stat -c '%d' -- "$atomic_parent"
	) || {
		discard_atomic_temps
		return 1
	}
	atomic_temp_device=$(
		/bin/busybox stat -c '%d' -- "$atomic_temp"
	) || {
		discard_atomic_temps
		return 1
	}
	[ "$atomic_parent_device" = "$atomic_temp_device" ] || {
		discard_atomic_temps
		return 1
	}

	if [ "$atomic_kind" = host_key ]; then
		if ! /bin/busybox rm -f -- "$atomic_temp"; then
			discard_atomic_temps
			return 1
		fi
		[ ! -e "$atomic_temp" ] || return 1
		if ! /usr/bin/ssh-keygen -q -t ed25519 -N '' \
			-f "$atomic_temp" >/dev/null 2>&1
		then
			discard_atomic_temps
			return 1
		fi
		atomic_public_temp=$atomic_temp.pub
		if [ ! -f "$atomic_temp" ] || [ -L "$atomic_temp" ] ||
			[ ! -f "$atomic_public_temp" ] || [ -L "$atomic_public_temp" ]
		then
			discard_atomic_temps
			return 1
		fi
		atomic_public_device=$(
			/bin/busybox stat -c '%d' -- "$atomic_public_temp"
		) || {
			discard_atomic_temps
			return 1
		}
		[ "$atomic_parent_device" = "$atomic_public_device" ] || {
			discard_atomic_temps
			return 1
		}
		if ! /bin/busybox chown 0:0 "$atomic_temp" "$atomic_public_temp" ||
			! /bin/busybox chmod 0600 "$atomic_temp" ||
			! /bin/busybox chmod 0644 "$atomic_public_temp"
		then
			discard_atomic_temps
			return 1
		fi
		if ! validate_host_key_pair "$atomic_temp" "$atomic_public_temp"; then
			discard_atomic_temps
			return 1
		fi
		new_private_digest=$(file_digest "$atomic_temp") || {
			discard_atomic_temps
			return 1
		}
		new_public_digest=$(file_digest "$atomic_public_temp") || {
			discard_atomic_temps
			return 1
		}
		if ! /bin/busybox sync "$atomic_temp" "$atomic_public_temp"; then
			discard_atomic_temps
			return 1
		fi
		if ! /bin/busybox mv -f -- "$atomic_public_temp" "$host_public_path"; then
			discard_atomic_temps
			return 1
		fi
		atomic_public_temp=
		published_public_digest=$(file_digest "$host_public_path") || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		[ "$published_public_digest" = "$new_public_digest" ] || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		published_public_state=$(
			/bin/busybox stat -c '%u:%g:%a:%F' -- "$host_public_path"
		) || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		[ "$published_public_state" = '0:0:644:regular file' ] || {
			remove_new_host_key
			discard_atomic_temps
			return 1
		}
		if ! /bin/busybox sync "$atomic_parent"; then
			remove_new_host_key
			discard_atomic_temps
			return 1
		fi
		if ! /bin/busybox mv -f -- "$atomic_temp" "$host_key_path"; then
			remove_new_host_key
			discard_atomic_temps
			return 1
		fi
		atomic_temp=
		if ! /bin/busybox sync "$atomic_parent"; then
			remove_new_host_key
			return 1
		fi
		if ! validate_host_key_pair "$host_key_path" "$host_public_path"; then
			remove_new_host_key
			return 1
		fi
		published_private_digest=$(file_digest "$host_key_path") || {
			remove_new_host_key
			return 1
		}
		published_public_digest=$(file_digest "$host_public_path") || {
			remove_new_host_key
			return 1
		}
		if [ "$published_private_digest" != "$new_private_digest" ] ||
			[ "$published_public_digest" != "$new_public_digest" ]
		then
			remove_new_host_key
			return 1
		fi
		return 0
	fi

	case $atomic_kind in
		machine_id)
			if ! write_machine_id > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
		hostname)
			if ! printf '%s\n' "$applied_hostname" > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
		authorized_keys)
			if ! /bin/busybox cat "$metadata_public_keys_path" \
				> "$atomic_temp"
			then
				discard_atomic_temps
				return 1
			fi
			;;
		receipt)
			if ! write_receipt_content > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
		state)
			if ! write_state_content > "$atomic_temp"; then
				discard_atomic_temps
				return 1
			fi
			;;
	esac
	atomic_digest=$(file_digest "$atomic_temp") || {
		discard_atomic_temps
		return 1
	}
	if ! /bin/busybox chown "$atomic_owner" "$atomic_temp" ||
		! /bin/busybox chmod "$atomic_mode" "$atomic_temp"
	then
		discard_atomic_temps
		return 1
	fi
	atomic_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$atomic_temp"
	) || {
		discard_atomic_temps
		return 1
	}
	[ "$atomic_state" = "$atomic_owner:${atomic_mode#0}:regular file" ] || {
		discard_atomic_temps
		return 1
	}
	case $atomic_kind in
		machine_id)
			validate_machine_id "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
		hostname)
			validate_hostname_file "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
		authorized_keys)
			validate_authorized_keys "$atomic_temp" >/dev/null || {
				discard_atomic_temps
				return 1
			}
			;;
		receipt)
			validate_receipt "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
		state)
			validate_state "$atomic_temp" || {
				discard_atomic_temps
				return 1
			}
			;;
	esac
	if ! /bin/busybox sync "$atomic_temp"; then
		discard_atomic_temps
		return 1
	fi
	if ! /bin/busybox mv -f -- "$atomic_temp" "$atomic_target"; then
		discard_atomic_temps
		return 1
	fi
	atomic_temp=
	/bin/busybox sync "$atomic_parent" || return 1
	[ ! -L "$atomic_target" ] || return 1
	published_state=$(
		/bin/busybox stat -c '%u:%g:%a:%F' -- "$atomic_target"
	) || return 1
	[ "$published_state" = "$atomic_owner:${atomic_mode#0}:regular file" ] ||
		return 1
	published_digest=$(file_digest "$atomic_target") || return 1
	[ "$published_digest" = "$atomic_digest" ] || return 1
	case $atomic_kind in
		machine_id) validate_machine_id "$atomic_target" ;;
		hostname) validate_hostname_file "$atomic_target" ;;
		authorized_keys) validate_authorized_keys "$atomic_target" >/dev/null ;;
		receipt) validate_receipt "$atomic_target" ;;
		state) validate_state "$atomic_target" ;;
	esac
}

publish_receipt() {
	receipt_result=$1
	receipt_reason=$2
	case $receipt_result in
		ready)
			[ -z "$receipt_reason" ] || return 1
			;;
		degraded)
			[ -n "$receipt_reason" ] || return 1
			;;
		*) return 1 ;;
	esac
	case $receipt_reason in
		*'	'*|*'
'*) return 1 ;;
	esac
	atomic_write receipt || return 1
	atomic_write state
}

degrade() {
	degraded_reason=$1
	if ! cleanup_metadata_work; then
		error 'cannot remove private first-boot metadata staging'
		degraded_reason=${degraded_reason}_metadata_cleanup_failed
	fi
	if ! publish_receipt degraded "$degraded_reason"; then
		error "cannot publish degraded first-boot receipt: $degraded_reason"
	fi
	console_result degraded
	error "first boot degraded: $degraded_reason"
	exit 1
}

degrade_after_access() {
	degraded_reason=$1
	if ! cleanup_grow_work; then
		error 'cannot remove private storage-growth staging'
		degraded_reason=${degraded_reason}_storage_cleanup_failed
	fi
	if ! publish_receipt degraded "$degraded_reason"; then
		error "cannot publish degraded first-boot receipt: $degraded_reason"
	fi
	console_result degraded
	error "first boot degraded: $degraded_reason"
	# Access is already complete. Returning success lets OpenRC start sshd even
	# though the durable receipt and console correctly report degraded storage.
	exit 0
}

if [ -r "$dmi_path" ] && [ ! -L "$dmi_path" ]; then
	if dmi_vendor=$(
		/bin/busybox awk '
				NR == 1 {
					gsub(/\t/, " ")
					gsub(/\r/, " ")
					printf "%s", $0
					found = 1
					exit
				}
				END { exit found ? 0 : 1 }
			' "$dmi_path"
	); then
		:
	else
		dmi_vendor=unavailable
	fi
else
	dmi_vendor=unavailable
fi

if ! /bin/busybox timeout -k 5 30 /bin/busybox dd \
	if=/dev/random of=/dev/null bs=1 count=1 2>/dev/null
then
	degrade entropy_timeout
fi

if [ -e "$machine_id_path" ] || [ -L "$machine_id_path" ]; then
	if [ -L "$machine_id_path" ] || [ ! -f "$machine_id_path" ]; then
		degrade machine_id_path_invalid
	fi
fi
machine_id_preserved=no
if [ ! -s "$machine_id_path" ]; then
	if ! atomic_write machine_id; then
		degrade machine_id_generation_failed
	fi
else
	machine_id_preserved=yes
fi
if ! validate_machine_id "$machine_id_path"; then
	degrade machine_id_invalid
fi
IFS= read -r machine_id < "$machine_id_path" ||
	degrade machine_id_read_failed
if [ "$machine_id_preserved" = yes ]; then
	printf '[ajo] machine-id preserved\n'
fi

for observed_host_key in /etc/ssh/ssh_host_*; do
	if [ ! -e "$observed_host_key" ] && [ ! -L "$observed_host_key" ]; then
		continue
	fi
	case $observed_host_key in
		"$host_key_path"|"$host_public_path") ;;
		*) degrade unexpected_host_key ;;
	esac
done
if [ -L "$host_key_path" ] || [ -L "$host_public_path" ]; then
	degrade host_key_path_invalid
fi
if [ -e "$host_key_path" ] && [ -e "$host_public_path" ]; then
	if ! validate_host_key_pair "$host_key_path" "$host_public_path"; then
		degrade host_key_invalid
	fi
	host_key_created=no
elif [ ! -e "$host_key_path" ] && [ ! -e "$host_public_path" ]; then
	if ! atomic_write host_key; then
		degrade host_key_generation_failed
	fi
	host_key_created=yes
else
	degrade host_key_incomplete
fi

if ! /usr/sbin/sshd -t -f /etc/ssh/sshd_config >/dev/null 2>&1; then
	if [ "$host_key_created" = yes ]; then
		if ! remove_new_host_key; then
			degrade sshd_validation_cleanup_failed
		fi
	fi
	degrade sshd_validation_failed
fi
if ! /bin/busybox awk '
	/^[[:space:]]*#/ { next }
	tolower($1) == "hostkey" {
		count++
		if ($0 != "HostKey /etc/ssh/ssh_host_ed25519_key")
			invalid = 1
	}
	END { exit count == 1 && !invalid ? 0 : 1 }
' /etc/ssh/sshd_config
then
	if [ "$host_key_created" = yes ]; then
		if ! remove_new_host_key; then
			degrade host_key_config_cleanup_failed
		fi
	fi
	degrade host_key_config_invalid
fi
host_key_fingerprint=$(host_fingerprint "$host_public_path") ||
	degrade host_key_fingerprint_invalid

if [ ! -f "$hostname_path" ] || [ -L "$hostname_path" ] ||
	! validate_hostname_file "$hostname_path"
then
	degrade existing_hostname_invalid
fi
applied_hostname=$(read_valid_hostname "$hostname_path") ||
	degrade existing_hostname_read_failed

if ! prepare_metadata_work; then
	degrade metadata_staging_failed
fi

dmi_serial_capture=$metadata_work_dir/dmi-serial
if [ ! -r "$dmi_serial_path" ] || [ -L "$dmi_serial_path" ]; then
	degrade dmi_serial_unavailable
fi
if ! /bin/busybox head -c $((IMDS_ID_MAX_BYTES + 1)) \
	"$dmi_serial_path" > "$dmi_serial_capture"
then
	degrade dmi_serial_read_failed
fi
dmi_serial_size=$(
	/bin/busybox stat -c '%s' -- "$dmi_serial_capture"
) || degrade dmi_serial_stat_failed
if [ "$dmi_serial_size" -gt "$IMDS_ID_MAX_BYTES" ]; then
	degrade dmi_serial_oversized
fi
dmi_serial=$(read_instance_identifier "$dmi_serial_capture") ||
	degrade dmi_serial_invalid

metadata_id_path=$metadata_work_dir/id
if fetch_metadata_leaf id "$IMDS_ID_MAX_BYTES" "$metadata_id_path"; then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_id_oversized
	fi
	degrade imds_id_fetch_exhausted
fi
instance_id=$(read_instance_identifier "$metadata_id_path") ||
	degrade imds_id_invalid
if [ "$dmi_serial" != "$instance_id" ]; then
	degrade instance_id_dmi_mismatch
fi

metadata_hostname_path=$metadata_work_dir/hostname
if fetch_metadata_leaf hostname \
	"$IMDS_HOSTNAME_MAX_BYTES" "$metadata_hostname_path"
then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_hostname_oversized
	fi
	degrade imds_hostname_fetch_exhausted
fi
if metadata_hostname=$(read_valid_hostname "$metadata_hostname_path"); then
	applied_hostname=$metadata_hostname
	if ! atomic_write hostname; then
		degrade hostname_install_failed
	fi
	if ! /bin/hostname "$applied_hostname"; then
		degrade hostname_apply_failed
	fi
else
	printf '[ajo] [warning] invalid IMDS hostname; keeping hostname=%s\n' \
		"$applied_hostname"
fi

metadata_public_keys_path=$metadata_work_dir/public-keys
if fetch_metadata_leaf public-keys \
	"$IMDS_PUBLIC_KEYS_MAX_BYTES" "$metadata_public_keys_path"
then
	:
else
	metadata_fetch_status=$?
	if [ "$metadata_fetch_status" -eq 2 ]; then
		degrade imds_public_keys_oversized
	fi
	degrade imds_public_keys_fetch_exhausted
fi
metadata_public_keys_size=$(
	/bin/busybox stat -c '%s' -- "$metadata_public_keys_path"
) || degrade imds_public_keys_stat_failed
if [ "$metadata_public_keys_size" -eq 0 ]; then
	degrade imds_public_keys_empty
fi
validated_authorized_key_count=$(
	validate_authorized_keys "$metadata_public_keys_path"
) || degrade imds_public_keys_invalid
if ! atomic_write authorized_keys; then
	degrade authorized_keys_install_failed
fi
authorized_key_count=$validated_authorized_key_count

if ! /usr/sbin/sshd -t -f /etc/ssh/sshd_config >/dev/null 2>&1; then
	degrade sshd_access_validation_failed
fi
if ! cleanup_metadata_work; then
	degrade metadata_cleanup_failed
fi

printf '[ajo] access-ready instance_id=%s hostname=%s authorized_key_count=%s\n' \
	"$instance_id" "$applied_hostname" "$authorized_key_count"
if ! grow_root_filesystem; then
	degrade_after_access "$grow_failure_reason"
fi
if ! /usr/local/libexec/ajo/app-boundary initialize; then
	degrade_after_access resource_boundaries_failed
fi
if ! publish_receipt ready ''; then
	degrade_after_access ready_receipt_write_failed
fi
if ! render_ingress_site; then
	degrade_after_access ingress_site_render_failed
fi
if ! seal_metadata_route; then
	degrade_after_access metadata_route_seal_failed
fi
host_ready
console_result ready
exit 0
AJO_FIRST_BOOT
	set_guest_file_mode "$first_boot_path" 0755
	"$BUSYBOX" ash -n "$first_boot_path" ||
		die 'guest first-boot executable has invalid ash syntax'

	first_boot_service=$mount_dir/etc/init.d/ajo-first-boot
	[ ! -L "$first_boot_service" ] ||
		die 'guest first-boot OpenRC service path is a symlink'
	cat > "$first_boot_service" <<'AJO_FIRST_BOOT_SERVICE'
#!/sbin/openrc-run

description="Establish Ajo host identity and Owner access"
command="/usr/local/libexec/ajo/first-boot"

depend() {
	# net is a hard dependency: IMDS supplies the Owner key, so a boot without
	# a lease must wait rather than reach access-ready with no key installed.
	need root dev localmount net
	before sshd
}

start() {
	ebegin "$description"
	"$command"
	start_status=$?
	eend "$start_status"
	return "$start_status"
}
AJO_FIRST_BOOT_SERVICE
	set_guest_file_mode "$first_boot_service" 0755
	"$BUSYBOX" ash -n "$first_boot_service" ||
		die 'guest first-boot OpenRC service has invalid ash syntax'
}

configure_boot_access() {
	network_dir=$mount_dir/etc/network
	if [ ! -d "$network_dir" ] || [ -L "$network_dir" ]; then
		die 'guest network configuration directory is unavailable'
	fi
	interfaces_path=$network_dir/interfaces
	[ ! -L "$interfaces_path" ] ||
		die 'guest network interfaces path is a symlink'
	printf '%s\n' \
		'auto lo' \
		'iface lo inet loopback' \
		'' \
		'auto eth0' \
		'iface eth0 inet dhcp' > "$interfaces_path" ||
		die 'cannot write guest network interfaces'
	set_guest_file_mode "$interfaces_path" 0644
	awk '
		NR == 1 { valid = $0 == "auto lo" }
		NR == 2 { valid = valid && $0 == "iface lo inet loopback" }
		NR == 3 { valid = valid && $0 == "" }
		NR == 4 { valid = valid && $0 == "auto eth0" }
		NR == 5 { valid = valid && $0 == "iface eth0 inet dhcp" }
		END { exit NR == 5 && valid ? 0 : 1 }
	' "$interfaces_path" ||
		die 'guest network interfaces are invalid'

	hostname_path=$mount_dir/etc/hostname
	[ ! -L "$hostname_path" ] ||
		die 'guest hostname path is a symlink'
	printf 'ajo-server\n' > "$hostname_path" ||
		die 'cannot write guest hostname'
	set_guest_file_mode "$hostname_path" 0644
	awk 'NR == 1 { valid = $0 == "ajo-server" }
		END { exit NR == 1 && valid ? 0 : 1 }' "$hostname_path" ||
		die 'guest hostname is invalid'

	configure_openrc_cgroup_mode
	configure_first_boot_identity

	for service_name in \
		devfs mdev modules sysctl bootmisc syslog hostname local networking \
		iptables killprocs mount-ro ajo-first-boot sshd crond ntpd
	do
		service_path=$mount_dir/etc/init.d/$service_name
		[ -e "$service_path" ] ||
			die "required OpenRC service is missing: /etc/init.d/$service_name"
		[ -f "$service_path" ] ||
			die "required OpenRC service is not a file: /etc/init.d/$service_name"
		[ -x "$service_path" ] ||
			die "required OpenRC service is not executable: /etc/init.d/$service_name"
	done

	for runlevel_name in sysinit boot default shutdown; do
		runlevel_path=$mount_dir/etc/runlevels/$runlevel_name
		[ ! -L "$runlevel_path" ] ||
			die "guest OpenRC runlevel is a symlink: /etc/runlevels/$runlevel_name"
		if [ -e "$runlevel_path" ]; then
			[ -d "$runlevel_path" ] ||
				die "guest OpenRC runlevel is not a directory: /etc/runlevels/$runlevel_name"
			rm -rf -- "$runlevel_path" ||
				die "cannot reset guest OpenRC runlevel: /etc/runlevels/$runlevel_name"
		fi
		mkdir -m 0755 "$runlevel_path" ||
			die "cannot create guest OpenRC runlevel: /etc/runlevels/$runlevel_name"
		set_guest_directory_mode "$runlevel_path" 0755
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
		runlevel_name=${runlevel_service%%:*}
		service_name=${runlevel_service#*:}
		service_link=$mount_dir/etc/runlevels/$runlevel_name/$service_name
		ln -s "/etc/init.d/$service_name" "$service_link" ||
			die "cannot enable guest OpenRC service: $runlevel_name/$service_name"
		service_target=$(readlink "$service_link") ||
			die "cannot inspect guest OpenRC service link: $runlevel_name/$service_name"
		[ "$service_target" = "/etc/init.d/$service_name" ] ||
			die "guest OpenRC service link is invalid: $runlevel_name/$service_name"
	done
	# The host's clock, resident: renewal is scheduled by wall clock and
	# acme-client's TLS validation requires a sane one, so the design's
	# [MEASURE] (resident vs one-shot) resolves itself once the numbers are
	# on the table -- the ntpd applet already ships inside busybox and its
	# init script inside busybox-openrc (zero new packages; the resident
	# cost lands in the smoke's process budget where it is measured), while
	# a one-shot leaves the clock drifting between runs on exactly the
	# machine whose certificates depend on it. The pool is the
	# vendor-neutral default; -N keeps the daemon at normal priority.
	ntpd_conf_path=$mount_dir/etc/conf.d/ntpd
	[ ! -L "$ntpd_conf_path" ] ||
		die 'guest ntpd configuration path is a symlink'
	printf '%s\n' 'NTPD_OPTS="-N -p pool.ntp.org"' > "$ntpd_conf_path" ||
		die 'cannot write guest ntpd configuration'
	chown 0:0 "$ntpd_conf_path" ||
		die 'cannot own guest ntpd configuration'
	set_guest_file_mode "$ntpd_conf_path" 0644
	grep -Fqx 'NTPD_OPTS="-N -p pool.ntp.org"' "$ntpd_conf_path" ||
		die 'guest ntpd configuration is invalid'

	securetty_path=$mount_dir/etc/securetty
	if [ ! -f "$securetty_path" ] || [ -L "$securetty_path" ]; then
		die 'guest securetty file is unavailable'
	fi
	sed -i '/^ttyS0$/d' "$securetty_path" ||
		die 'cannot normalize the guest serial securetty entry'
	printf 'ttyS0\n' >> "$securetty_path" ||
		die 'cannot append the guest serial securetty entry'
	set_guest_file_mode "$securetty_path" 0644
	securetty_count=$(grep -Fxc 'ttyS0' "$securetty_path") ||
		die 'cannot verify the guest serial securetty entry'
	[ "$securetty_count" -eq 1 ] ||
		die 'guest serial securetty entry is not unique'

	inittab_path=$mount_dir/etc/inittab
	if [ ! -f "$inittab_path" ] || [ -L "$inittab_path" ]; then
		die 'guest inittab file is unavailable'
	fi
	sed -i '/^[[:space:]]*ttyS0:/d' "$inittab_path" ||
		die 'cannot normalize the guest serial getty'
	serial_getty='ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100'
	printf '%s\n' "$serial_getty" >> "$inittab_path" ||
		die 'cannot append the guest serial getty'
	set_guest_file_mode "$inittab_path" 0644
	serial_getty_count=$(grep -c '^ttyS0:' "$inittab_path") ||
		die 'cannot verify the guest serial getty'
	[ "$serial_getty_count" -eq 1 ] ||
		die 'guest serial getty is not unique'
	grep -Fqx "$serial_getty" "$inittab_path" ||
		die 'guest serial getty is invalid'

	sshd_conf_dir=$mount_dir/etc/conf.d
	if [ ! -d "$sshd_conf_dir" ] || [ -L "$sshd_conf_dir" ]; then
		die 'guest OpenRC configuration directory is unavailable'
	fi
	sshd_conf_path=$sshd_conf_dir/sshd
	[ ! -L "$sshd_conf_path" ] ||
		die 'guest OpenRC sshd configuration path is a symlink'
	printf '%s\n' \
		'sshd_disable_keygen=yes' \
		'rc_need="ajo-first-boot"' > "$sshd_conf_path" ||
		die 'cannot configure guest OpenRC sshd'
	set_guest_file_mode "$sshd_conf_path" 0644
	grep -Fqx 'sshd_disable_keygen=yes' "$sshd_conf_path" ||
		die 'guest SSH host key generation policy is invalid'
	grep -Fqx 'rc_need="ajo-first-boot"' "$sshd_conf_path" ||
		die 'guest SSH first-boot dependency is invalid'

	sshd_config_path=$mount_dir/etc/ssh/sshd_config
	if [ ! -f "$sshd_config_path" ] || [ -L "$sshd_config_path" ]; then
		die 'guest sshd_config is unavailable'
	fi
	set_sshd_directive PermitRootLogin no
	set_sshd_directive PasswordAuthentication no
	set_sshd_directive KbdInteractiveAuthentication no
	set_sshd_directive ChallengeResponseAuthentication no
	set_sshd_directive HostKey /etc/ssh/ssh_host_ed25519_key
	# Alpine's stock sshd_config ships `AllowTcpForwarding no`, and sshd takes
	# the FIRST occurrence of a keyword -- an inherited default this build never
	# wrote silently decided access policy until a live session hit it
	# (2026-07-28). The tunnel is load-bearing product surface: the admin's
	# documented access path, and later its auth, is `ssh -L` to the loopback
	# port nginx proxies. `local` permits exactly that direction and PermitOpen
	# pins the only destination -- the App port the image itself renders into
	# both vhosts. A second permitted port must arrive with the vhost that
	# proxies it.
	set_sshd_directive AllowTcpForwarding local
	set_sshd_directive PermitOpen 127.0.0.1:8080

	for account_file in passwd group shadow; do
		account_path=$mount_dir/etc/$account_file
		if [ ! -f "$account_path" ] || [ -L "$account_path" ]; then
			die "guest account database is unavailable: /etc/$account_file"
		fi
	done
	awk -F: '
		$1 == "ajo-ops" || $3 == "1000" { conflict = 1 }
		END { exit conflict ? 1 : 0 }
	' "$mount_dir/etc/passwd" ||
		die 'guest ajo-ops name or UID 1000 is already in use'
	awk -F: '
		$1 == "ajo-ops" || $3 == "1000" { conflict = 1 }
		END { exit conflict ? 1 : 0 }
	' "$mount_dir/etc/group" ||
		die 'guest ajo-ops group name or GID 1000 is already in use'
	awk -F: '
		$1 == "ajo-ops" { conflict = 1 }
		END { exit conflict ? 1 : 0 }
	' "$mount_dir/etc/shadow" ||
		die 'guest ajo-ops shadow record is already present'
	printf 'ajo-ops:x:1000:1000::/home/ajo-ops:/bin/ash\n' \
		>> "$mount_dir/etc/passwd" ||
		die 'cannot append the guest ajo-ops password record'
	printf 'ajo-ops:x:1000:\n' >> "$mount_dir/etc/group" ||
		die 'cannot append the guest ajo-ops group record'
	# "*" not "!": both mean the account has no usable password, but "!" marks
	# it LOCKED and OpenSSH without PAM then refuses every authentication
	# method, public keys included. That made the host report access-ready
	# while being impossible to log into. "*" keeps password login impossible
	# and leaves key authentication working, which is what cloud images use.
	printf 'ajo-ops:*:::::::\n' >> "$mount_dir/etc/shadow" ||
		die 'cannot append the guest ajo-ops shadow record'
	set_guest_file_mode "$mount_dir/etc/passwd" 0644
	set_guest_file_mode "$mount_dir/etc/group" 0644
	set_guest_file_mode "$mount_dir/etc/shadow" 0640
	passwd_count=$(grep -Fxc \
		'ajo-ops:x:1000:1000::/home/ajo-ops:/bin/ash' \
		"$mount_dir/etc/passwd") ||
		die 'guest ajo-ops password record is invalid'
	[ "$passwd_count" -eq 1 ] ||
		die 'guest ajo-ops password record is not unique'
	group_count=$(grep -Fxc 'ajo-ops:x:1000:' "$mount_dir/etc/group") ||
		die 'guest ajo-ops group record is invalid'
	[ "$group_count" -eq 1 ] ||
		die 'guest ajo-ops group record is not unique'
	shadow_count=$(grep -Fxc 'ajo-ops:*:::::::' \
		"$mount_dir/etc/shadow") ||
		die 'guest ajo-ops shadow record is invalid'
	[ "$shadow_count" -eq 1 ] ||
		die 'guest ajo-ops shadow record is not unique'

	configure_rootless_runtime
	configure_apps_projection
	configure_data_projection
	configure_images_projection
	configure_port_registry
	configure_security_check
	configure_resource_boundaries
	configure_containment
	configure_app_backups
	configure_preview_lifecycle
	configure_app_vhost
	configure_app_launcher
	configure_backup_connect
	configure_ops_agent
	configure_app_data_root
	configure_metadata_route
	configure_ingress

	operator_home=$mount_dir/home/ajo-ops
	operator_ssh=$operator_home/.ssh
	if [ -e "$operator_home" ] || [ -L "$operator_home" ]; then
		die 'guest ajo-ops home path is already in use'
	fi
	mkdir -m 0700 "$operator_home" ||
		die 'cannot create the guest ajo-ops home directory'
	mkdir -m 0700 "$operator_ssh" ||
		die 'cannot create the guest ajo-ops SSH directory'
	set_guest_directory_mode "$operator_home" 0700
	set_guest_directory_mode "$operator_ssh" 0700
	chown 1000:1000 "$operator_home" "$operator_ssh" ||
		die 'cannot own the guest ajo-ops directories'
	operator_home_state=$(stat -c '%u:%g:%a:%F' -- "$operator_home") ||
		die 'cannot inspect the guest ajo-ops home directory'
	[ "$operator_home_state" = '1000:1000:700:directory' ] ||
		die 'guest ajo-ops home directory is invalid'
	operator_ssh_state=$(stat -c '%u:%g:%a:%F' -- "$operator_ssh") ||
		die 'cannot inspect the guest ajo-ops SSH directory'
	[ "$operator_ssh_state" = '1000:1000:700:directory' ] ||
		die 'guest ajo-ops SSH directory is invalid'
	operator_ssh_entry=$(find "$operator_ssh" \
		-mindepth 1 -maxdepth 1 -print -quit) ||
		die 'cannot inspect the guest ajo-ops SSH directory contents'
	[ -z "$operator_ssh_entry" ] ||
		die 'guest ajo-ops SSH directory is not empty'

	configure_podman_runroot

	doas_path=$mount_dir/etc/doas.conf
	[ ! -L "$doas_path" ] ||
		die 'guest doas configuration path is a symlink'
	printf '%s\n' \
		'# ajo-ops has no password by design; a password rule cannot work, and baking one is forbidden.' \
		'permit nopass ajo-ops as root' > "$doas_path" ||
		die 'cannot write guest doas policy'
	set_guest_file_mode "$doas_path" 0400
	awk '
		NR == 1 {
			valid = $0 == "# ajo-ops has no password by design; a password rule cannot work, and baking one is forbidden."
		}
		NR == 2 { valid = valid && $0 == "permit nopass ajo-ops as root" }
		END { exit NR == 2 && valid ? 0 : 1 }
	' "$doas_path" ||
		die 'guest doas policy is invalid'

	inspect_shared_root_mount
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
	case $guest_kernel_release_value in
		''|[!A-Za-z0-9]*|*[!A-Za-z0-9._+-]*)
			die 'guest kernel module release is invalid'
			;;
	esac
	printf '%s\n' "$guest_kernel_release_value"
}

guest_quota_module_path() {
	guest_quota_kernel_release=$1
	guest_quota_module_name=$2
	case $guest_quota_module_name in
		quota_tree|quota_v2) ;;
		*) die "unsupported guest quota module: $guest_quota_module_name" ;;
	esac
	guest_quota_module_dir=$mount_dir/lib/modules/$guest_quota_kernel_release/kernel/fs/quota
	if [ ! -d "$guest_quota_module_dir" ] || [ -L "$guest_quota_module_dir" ]; then
		die 'guest kernel package quota module directory is unavailable'
	fi
	guest_quota_module=
	for guest_quota_candidate in \
		"$guest_quota_module_dir/$guest_quota_module_name.ko"*
	do
		[ -f "$guest_quota_candidate" ] && [ ! -L "$guest_quota_candidate" ] ||
			continue
		case ${guest_quota_candidate##*/} in
			"$guest_quota_module_name.ko" | \
				"$guest_quota_module_name.ko.gz" | \
				"$guest_quota_module_name.ko.xz" | \
				"$guest_quota_module_name.ko.zst") ;;
			*) continue ;;
		esac
		[ -z "$guest_quota_module" ] ||
			die "guest kernel package provides multiple $guest_quota_module_name modules"
		guest_quota_module=$guest_quota_candidate
	done
	[ -n "$guest_quota_module" ] ||
		die "guest kernel package omits required project quota module: $guest_quota_module_name"
	printf '%s\n' "$guest_quota_module"
}

configure_root_initramfs() {
	guest_initramfs_kernel_release=$(guest_kernel_release) || exit 1
	guest_quota_tree_module=$(
		guest_quota_module_path "$guest_initramfs_kernel_release" quota_tree
	) || exit 1
	guest_quota_v2_module=$(
		guest_quota_module_path "$guest_initramfs_kernel_release" quota_v2
	) || exit 1
	guest_kernel_module_prefix=$mount_dir/lib/modules/$guest_initramfs_kernel_release/
	guest_quota_tree_feature=${guest_quota_tree_module#"$guest_kernel_module_prefix"}
	guest_quota_v2_feature=${guest_quota_v2_module#"$guest_kernel_module_prefix"}
	[ "$guest_quota_tree_feature" != "$guest_quota_tree_module" ] &&
		[ "$guest_quota_v2_feature" != "$guest_quota_v2_module" ] ||
		die 'guest quota module path is outside its kernel module tree'

	mkinitfs_dir=$mount_dir/etc/mkinitfs
	if [ ! -d "$mkinitfs_dir" ] || [ -L "$mkinitfs_dir" ]; then
		die 'guest mkinitfs configuration directory is unavailable'
	fi
	mkinitfs_features_dir=$mkinitfs_dir/features.d
	if [ ! -d "$mkinitfs_features_dir" ] || [ -L "$mkinitfs_features_dir" ]; then
		die 'guest mkinitfs feature directory is unavailable'
	fi
	mkinitfs_quota_feature=$mkinitfs_features_dir/ajo-root.modules
	if [ -e "$mkinitfs_quota_feature" ] || [ -L "$mkinitfs_quota_feature" ]; then
		die 'guest mkinitfs quota feature path is already in use'
	fi
	printf '%s\n' \
		"$guest_quota_tree_feature" \
		"$guest_quota_v2_feature" > "$mkinitfs_quota_feature" ||
		die 'cannot write guest mkinitfs quota feature'
	chown 0:0 "$mkinitfs_quota_feature" ||
		die 'cannot own guest mkinitfs quota feature'
	set_guest_file_mode "$mkinitfs_quota_feature" 0644
	mkinitfs_quota_feature_state=$(
		stat -c '%u:%g:%a' -- "$mkinitfs_quota_feature"
	) || die 'cannot inspect guest mkinitfs quota feature'
	[ "$mkinitfs_quota_feature_state" = '0:0:644' ] ||
		die 'guest mkinitfs quota feature ownership or mode is invalid'
	awk -v quota_tree="$guest_quota_tree_feature" \
		-v quota_v2="$guest_quota_v2_feature" '
		NR == 1 { valid = $0 == quota_tree }
		NR == 2 { valid = valid && $0 == quota_v2 }
		END { exit NR == 2 && valid ? 0 : 1 }
	' "$mkinitfs_quota_feature" ||
		die 'guest mkinitfs quota feature is invalid'

	mkinitfs_config=$mkinitfs_dir/mkinitfs.conf
	mkinitfs_config_staging=$mkinitfs_dir/.mkinitfs.conf.ajo
	if [ ! -f "$mkinitfs_config" ] || [ -L "$mkinitfs_config" ]; then
		die 'guest mkinitfs configuration is unavailable'
	fi
	if [ -e "$mkinitfs_config_staging" ] || [ -L "$mkinitfs_config_staging" ]; then
		die 'guest mkinitfs configuration staging path is already in use'
	fi
	grep -Fqx \
		'features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio"' \
		"$mkinitfs_config" ||
		die 'guest mkinitfs feature configuration is unexpected'
	printf '%s\n' \
		'features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio ajo-root"' \
		> "$mkinitfs_config_staging" ||
		die 'cannot stage guest mkinitfs configuration'
	chown 0:0 "$mkinitfs_config_staging" ||
		die 'cannot own guest mkinitfs configuration'
	set_guest_file_mode "$mkinitfs_config_staging" 0644
	mv "$mkinitfs_config_staging" "$mkinitfs_config" ||
		die 'cannot publish guest mkinitfs configuration'
	mkinitfs_config_state=$(stat -c '%u:%g:%a' -- "$mkinitfs_config") ||
		die 'cannot inspect guest mkinitfs configuration'
	[ "$mkinitfs_config_state" = '0:0:644' ] ||
		die 'guest mkinitfs configuration ownership or mode is invalid'
	grep -Fqx \
		'features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio ajo-root"' \
		"$mkinitfs_config" ||
		die 'guest mkinitfs quota feature is not enabled'

	mkinitfs_log=$work_dir/mkinitfs.log
	if [ -e "$mkinitfs_log" ] || [ -L "$mkinitfs_log" ]; then
		die 'guest mkinitfs log path is already in use'
	fi
	if SOURCE_DATE_EPOCH=$source_date_epoch \
		chroot "$mount_dir" /sbin/mkinitfs "$guest_initramfs_kernel_release" \
			> "$mkinitfs_log" 2>&1
	then
		replay_log log "$mkinitfs_log"
	else
		replay_log error "$mkinitfs_log"
		die 'cannot regenerate guest initramfs with project quota support'
	fi
	rm -f -- "$mkinitfs_log"
}

configure_root() {
	awk -F: '
		$1 == "root" { count++ }
		END { exit count == 1 ? 0 : 1 }
	' "$mount_dir/etc/shadow" ||
		die 'guest root password record is invalid'
	sed -i 's/^root:[^:]*:/root:!:/' "$mount_dir/etc/shadow" ||
		die 'cannot lock the guest root account'
	grep -q '^root:!:' "$mount_dir/etc/shadow" ||
		die 'guest root account did not become locked'

	configure_boot_access
	configure_root_initramfs

	printf 'LABEL=root\t/\t\text4\trelatime,prjquota\t0 1\n' \
		> "$mount_dir/etc/fstab"

	kernel_file=
	for candidate in "$mount_dir"/boot/vmlinuz-*; do
		[ -f "$candidate" ] || continue
		[ -z "$kernel_file" ] ||
			die 'multiple kernels are unsupported'
		kernel_file=${candidate##*/}
	done
	initrd_file=
	for candidate in "$mount_dir"/boot/initramfs-*; do
		[ -f "$candidate" ] || continue
		[ -z "$initrd_file" ] ||
			die 'multiple initramfs files are unsupported'
		initrd_file=${candidate##*/}
	done
	[ -n "$kernel_file" ] && [ -n "$initrd_file" ] ||
		die 'kernel or initramfs is unavailable'
	# rootflags replaces the initramfs default mount options wholesale, so ro
	# must be restated: without it the root mounts read-write and the boot
	# fsck silently skips the only filesystem it exists to check.
	cat > "$mount_dir/boot/extlinux.conf" <<EOF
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
	mkdir -p "$mount_dir/proc" "$mount_dir/dev"
	set_guest_directory_mode "$mount_dir/proc" 0755
	set_guest_directory_mode "$mount_dir/dev" 0755
	proc_mount_record=pending
	if mount -t proc -o nosuid,nodev,noexec proc "$mount_dir/proc"; then
		proc_mount_record=unidentified
	else
		die 'cannot mount the minimal extlinux process view'
	fi
	if identified_mount_record=$(mount_record "$mount_dir/proc"); then
		proc_mount_record=$identified_mount_record
	elif release_mount_state "$mount_dir/proc" "$proc_mount_record"; then
		proc_mount_record=
		die 'cannot identify the extlinux process mount'
	else
		error 'cannot release the unidentified extlinux process mount'
		die 'cannot identify the extlinux process mount'
	fi
	extlinux_device=$mount_dir/dev/${root_dev##*/}
	[ ! -e "$extlinux_device" ] && [ ! -L "$extlinux_device" ] ||
		die 'temporary extlinux device path is unavailable'
	device_major_hex=$(stat -c '%t' "$root_dev") ||
		die 'cannot inspect the root device major number'
	device_minor_hex=$(stat -c '%T' "$root_dev") ||
		die 'cannot inspect the root device minor number'
	case $device_major_hex:$device_minor_hex in
		:*|*:|*[!0-9a-f:]*)
			die 'root device numbers are invalid'
			;;
	esac
	device_major=$(printf '%d' "0x$device_major_hex") ||
		die 'cannot decode the root device major number'
	device_minor=$(printf '%d' "0x$device_minor_hex") ||
		die 'cannot decode the root device minor number'
	mknod "$extlinux_device" b "$device_major" "$device_minor" ||
		die 'cannot create the temporary extlinux device'
	extlinux_log=$work_dir/extlinux.log
	if chroot "$mount_dir" extlinux --install /boot \
		> "$extlinux_log" 2>&1
	then
		replay_log log "$extlinux_log"
	else
		replay_log error "$extlinux_log"
		die 'cannot install extlinux'
	fi
	rm -f -- "$extlinux_log"
	rm -f -- "$extlinux_device" ||
		die 'cannot remove the temporary extlinux device'
	release_mount "$mount_dir/proc" "$proc_mount_record" ||
		die 'cannot release the extlinux process mount'
	proc_mount_record=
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
	[ ! -e "$timestamp_failure" ] && [ ! -L "$timestamp_failure" ] ||
		die 'timestamp failure marker is unsafe'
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

write_package_inventory() {
	guest_packages_unsorted=$work_dir/packages.unsorted.tsv
	if ! awk '
		BEGIN {
			RS = ""
			FS = "\n"
			OFS = "\t"
		}
		{
			name = version = arch = ""
			for (line = 1; line <= NF; line++) {
				if ($line ~ /^P:/)
					name = substr($line, 3)
				else if ($line ~ /^V:/)
					version = substr($line, 3)
				else if ($line ~ /^A:/)
					arch = substr($line, 3)
			}
			if (!name || !version || !arch)
				invalid = 1
			else
				print name, version, arch
		}
		END { exit invalid }
	' "$mount_dir/lib/apk/db/installed" > "$guest_packages_unsorted"
	then
		die 'cannot inspect the guest package inventory'
	fi
	LC_ALL=C sort "$guest_packages_unsorted" > "$work_dir/packages.tsv" ||
		die 'cannot sort the guest package inventory'

	locked_packages_unsorted=$work_dir/locked-packages.unsorted.tsv
	if ! awk -F '\t' '
		$1 == "package" {
			arch = $5 == "noarch" ? "x86_64" : $5
			print $3 "\t" $4 "\t" arch
		}
	' "$source_snapshot/src/inputs.lock" > "$locked_packages_unsorted"
	then
		die 'cannot inspect the locked package inventory'
	fi
	LC_ALL=C sort "$locked_packages_unsorted" \
		> "$work_dir/locked-packages.tsv" ||
		die 'cannot sort the locked package inventory'
	cmp -s "$work_dir/packages.tsv" "$work_dir/locked-packages.tsv" ||
		die 'guest package inventory does not match inputs.lock'
	package_count=$(wc -l < "$work_dir/packages.tsv" |
		awk '{ print $1 }')
	case $package_count in
		0|*[!0-9]*) die 'guest package count is invalid' ;;
	esac
}

tree_digest() {
	tree_archive=$work_dir/rootfs-tree.tar
	tar \
		--sort=name \
		--format=gnu \
		--numeric-owner \
		--xattrs \
		--xattrs-include='*' \
		--acls \
		-C "$mount_dir" -cf "$tree_archive" . ||
		die 'cannot inspect the guest root filesystem tree'
	tree_hash=$(sha256_file "$tree_archive")
	rm -f "$tree_archive" ||
		die 'cannot remove guest tree inspection state'
	printf '%s\n' "$tree_hash"
}

inspect_operator_account() {
	awk -F: '
		$1 == "ajo-ops" {
			count++
			if ($3 != "1000" || $4 != "1000")
				invalid = 1
		}
		END { exit count == 1 && !invalid ? 0 : 1 }
	' "$mount_dir/etc/passwd" ||
		die 'guest ajo-ops account is missing or has the wrong UID or GID'
	# "*", never "!". Both deny password login, but "!" marks the account locked
	# and OpenSSH without PAM then refuses public-key authentication too, which
	# leaves the host reporting access-ready while being impossible to enter.
	awk -F: '
		$1 == "ajo-ops" {
			count++
			if ($2 != "*")
				invalid = 1
		}
		END { exit count == 1 && !invalid ? 0 : 1 }
	' "$mount_dir/etc/shadow" ||
		die 'guest ajo-ops account is missing or has a usable or locked password'
	operator_ssh=$mount_dir/home/ajo-ops/.ssh
	if [ ! -d "$operator_ssh" ] || [ -L "$operator_ssh" ]; then
		die 'guest ajo-ops SSH path is not a directory'
	fi
	operator_ssh_state=$(stat -c '%u:%g:%a:%F' -- "$operator_ssh") ||
		die 'cannot inspect the guest ajo-ops SSH directory'
	[ "$operator_ssh_state" = '1000:1000:700:directory' ] ||
		die 'guest ajo-ops SSH directory ownership or mode is invalid'
	authorized_keys=$operator_ssh/authorized_keys
	if [ -e "$authorized_keys" ] || [ -L "$authorized_keys" ]; then
		die 'guest ajo-ops account contains baked authorized_keys'
	fi
}

inspect_guest_directory() {
	inspected_directory_path=$1
	inspected_directory_expected_mode=$2
	inspected_directory_expected_owner=$3
	inspected_directory_display_path=${inspected_directory_path#"$mount_dir"}
	[ -n "$inspected_directory_display_path" ] ||
		inspected_directory_display_path=/
	if [ ! -d "$inspected_directory_path" ] ||
		[ -L "$inspected_directory_path" ]; then
		die "guest directory is unavailable: $inspected_directory_display_path"
	fi
	inspected_directory_state=$(
		stat -c '%a %u:%g' -- "$inspected_directory_path"
	) || die "cannot inspect guest directory: $inspected_directory_display_path"
	inspected_directory_mode=${inspected_directory_state%% *}
	inspected_directory_owner=${inspected_directory_state#* }
	[ "$inspected_directory_mode" = \
		"${inspected_directory_expected_mode#0}" ] ||
		die "guest directory mode is invalid: $inspected_directory_display_path (expected $inspected_directory_expected_mode, observed 0$inspected_directory_mode)"
	[ "$inspected_directory_owner" = \
		"$inspected_directory_expected_owner" ] ||
		die "guest directory ownership is invalid: $inspected_directory_display_path (expected $inspected_directory_expected_owner, observed $inspected_directory_owner)"
}

inspect_guest_directories() {
	inspect_guest_directory "$mount_dir" 0755 0:0
	inspect_guest_directory "$mount_dir/etc" 0755 0:0
	inspect_guest_directory "$mount_dir/etc/ssh" 0755 0:0
	inspect_guest_directory "$mount_dir/etc/init.d" 0755 0:0
	inspect_guest_directory "$mount_dir/etc/conf.d" 0755 0:0
	inspect_guest_directory "$mount_dir/etc/local.d" 0755 0:0
	inspect_guest_directory "$mount_dir/etc/runlevels" 0755 0:0
	inspect_guest_directory "$mount_dir/etc/doas.d" 0755 0:0
	inspect_guest_directory "$mount_dir/usr/local/libexec" 0755 0:0
	inspect_guest_directory "$mount_dir/usr/local/libexec/ajo" 0755 0:0
	inspect_guest_directory "$mount_dir/var/lib/ajo" 0700 0:0
	inspect_guest_directory "$mount_dir/var/lib/ajo-state" 0755 0:0
	inspect_guest_directory "$mount_dir/var/lib/ajo-state/apps" 0755 1000:1000
	inspect_guest_directory "$mount_dir/var/lib/ajo-state/backup" 0755 0:0
	inspect_guest_directory "$mount_dir/var/lib/ajo-state/bkp" 0755 1000:1000
	inspect_guest_directory "$mount_dir/var/lib/ajo-state/storage" 0755 0:0
	inspect_guest_directory "$mount_dir/var/lib/ajo-data" 0755 1000:1000
	inspect_guest_directory "$mount_dir/var/lib/ajo-bkp" 0700 1000:1000
	inspect_guest_directory "$mount_dir/var/lib/ajo-logs" 0755 1000:1000
	inspect_guest_directory "$mount_dir/var/lib/ajo-backups" 0700 1000:1000
	inspect_guest_directory "$mount_dir/home/ajo-ops" 0700 1000:1000
	inspect_guest_directory "$mount_dir/home/ajo-ops/.ssh" 0700 1000:1000
}

inspect_resource_boundaries() {
	resource_config=$mount_dir/etc/ajo-resource-limits.conf
	[ -f "$resource_config" ] && [ ! -L "$resource_config" ] ||
		die 'guest resource limit configuration is unavailable'
	[ "$(stat -c '%u:%g:%a' -- "$resource_config")" = '0:0:644' ] ||
		die 'guest resource limit configuration is unsafe'
	for resource_contract in \
		'AJO_APP_MEMORY_MAX=268435456' \
		"AJO_APP_CPU_MAX='50000 100000'" \
		'AJO_APP_PIDS_MAX=128' \
		'AJO_APP_PROJECT_ID_BASE=100000' \
		'AJO_APP_QUOTA_KIB=524288' \
		'AJO_APP_QUOTA_INODES=50000' \
		'AJO_BACKUP_PROJECT_ID=200000' \
		'AJO_BACKUP_QUOTA_KIB=2097152' \
		'AJO_BACKUP_QUOTA_INODES=8192' \
		'AJO_HOST_FREE_KIB_FLOOR=524288' \
		'AJO_HOST_FREE_INODE_FLOOR=8192' \
		'AJO_DEPLOY_WRITE_KIB_HEADROOM=524288' \
		'AJO_DEPLOY_WRITE_INODE_HEADROOM=16384' \
		'AJO_BACKUP_WRITE_KIB_HEADROOM=589824' \
		'AJO_BACKUP_WRITE_INODE_HEADROOM=128'
	do
		grep -Fqx "$resource_contract" "$resource_config" ||
			die "guest resource limit configuration omits: $resource_contract"
	done
	grep -Fq 'app-boundary initialize' \
		"$mount_dir/usr/local/libexec/ajo/first-boot" ||
		die 'first boot does not initialize the resource boundaries'
}

inspect_root_quota() {
	quota_header=$work_dir/root-quota.header
	quota_errors=$work_dir/root-quota.errors
	if dumpe2fs -h "$root_dev" > "$quota_header" 2> "$quota_errors"; then
		:
	else
		replay_log error "$quota_errors"
		die 'cannot inspect the sealed root quota features'
	fi
	rm -f -- "$quota_errors"
	awk -F ':' '
		$1 == "Filesystem features" {
			for (field = 2; field <= NF; field++) {
				count = split($field, features, /[[:space:]]+/)
				for (feature_index = 1; feature_index <= count; feature_index++) {
					if (features[feature_index] == "quota") quota++
					if (features[feature_index] == "project") project++
				}
			}
			feature_rows++
		}
		$1 == "Project quota inode" {
			value = $2
			gsub(/[[:space:]]/, "", value)
			if (value ~ /^[1-9][0-9]*$/) project_inode++
			inode_rows++
		}
		END {
			exit feature_rows == 1 && quota == 1 && project == 1 &&
				inode_rows == 1 && project_inode == 1 ? 0 : 1
		}
	' "$quota_header" || die 'sealed root project quota metadata is invalid'
	rm -f -- "$quota_header"
	# The entry is written aligned, so the contract is its fields, not its
	# column spacing.
	awk '
		$1 == "LABEL=root" && $2 == "/" && $3 == "ext4" &&
		$4 == "relatime,prjquota" && $5 == "0" && $6 == "1" { entries++ }
		END { exit entries == 1 ? 0 : 1 }
	' "$mount_dir/etc/fstab" ||
		die 'sealed root does not mount with project quota accounting'
}

inspect_initramfs_quota() {
	initramfs_kernel_release=$(guest_kernel_release) || exit 1
	initramfs_quota_tree_module=$(
		guest_quota_module_path "$initramfs_kernel_release" quota_tree
	) || exit 1
	initramfs_quota_v2_module=$(
		guest_quota_module_path "$initramfs_kernel_release" quota_v2
	) || exit 1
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
	initramfs_errors=$work_dir/initramfs.errors
	for initramfs_work_path in \
		"$initramfs_archive" "$initramfs_listing" "$initramfs_errors"
	do
		if [ -e "$initramfs_work_path" ] || [ -L "$initramfs_work_path" ]; then
			die 'sealed initramfs inspection path is already in use'
		fi
	done
	if "$BUSYBOX" gzip -dc "$initramfs_path" > "$initramfs_archive"; then
		:
	else
		die 'sealed initramfs is not a valid gzip archive'
	fi
	if "$BUSYBOX" cpio -t < "$initramfs_archive" \
		> "$initramfs_listing" 2> "$initramfs_errors"
	then
		:
	else
		replay_log error "$initramfs_errors"
		die 'cannot inspect sealed initramfs contents'
	fi
	rm -f -- "$initramfs_archive" "$initramfs_errors"
	for initramfs_required_module in \
		"$initramfs_quota_tree_module" "$initramfs_quota_v2_module"
	do
		initramfs_required_entry=${initramfs_required_module#"$mount_dir/"}
		[ "$initramfs_required_entry" != "$initramfs_required_module" ] ||
			die 'required quota module is outside the sealed root'
		# The sealed root keeps modules under /lib while the initramfs it
		# produces is merged-usr, so the entry is accepted under either name.
		initramfs_module_count=$(awk -v required="$initramfs_required_entry" '
			$0 == required || $0 == "usr/" required { count++ }
			END { print count + 0 }
		' "$initramfs_listing") ||
			die 'cannot inspect sealed initramfs quota module inventory'
		if [ "$initramfs_module_count" -ne 1 ]; then
			# A refusal names what it did see, so the deviation is readable
			# without rebuilding to look.
			awk '/quota/ { print "sealed initramfs holds: " $0 }' \
				"$initramfs_listing" | prefix_stream '[ajo] [error] ' >&2
			die "sealed initramfs does not contain required project quota module: /$initramfs_required_entry"
		fi
	done
	rm -f -- "$initramfs_listing"
}

inspect_root() {
	inspect_guest_directories
	write_package_inventory
	for required_path in \
		usr/sbin/sshd \
		usr/bin/ssh-keygen \
		usr/bin/wget \
		sbin/sfdisk \
		usr/sbin/dumpe2fs \
		usr/sbin/partx \
		usr/sbin/resize2fs \
		usr/sbin/setquota \
		usr/sbin/repquota \
		bin/chattr \
		bin/lsattr \
		usr/local/libexec/ajo/app-boundary \
		usr/local/libexec/ajo/backup-connect \
		usr/local/libexec/ajo/backup-kit \
		usr/local/libexec/ajo/security-update \
		usr/bin/podman \
		usr/sbin/nginx \
		usr/bin/acme-client
	do
		[ -x "$mount_dir/$required_path" ] ||
			die "required guest command is unavailable: /$required_path"
	done
	[ ! -e "$mount_dir/usr/bin/ssh" ] ||
		die 'guest unexpectedly contains the OpenSSH client'
	inspect_operator_account
	inspect_rootless_id_maps
	inspect_guest_modules
	inspect_metadata_route
	inspect_ingress
	inspect_openrc_cgroup_mode
	inspect_shared_root_mount
	inspect_resource_boundaries
	inspect_root_quota
	inspect_initramfs_quota
	unlocked_accounts=$(awk -F: '
		$2 !~ /^[!*]+$/ { print $1 }
	' "$mount_dir/etc/shadow") ||
		die 'cannot inspect guest password state'
	[ -z "$unlocked_accounts" ] ||
		die "guest contains an unlocked or reusable password: $unlocked_accounts"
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
	extlinux_attribute_output=$(lsattr -d \
		"$mount_dir/boot/ldlinux.sys") ||
		die 'cannot inspect the extlinux loader attributes'
	extlinux_flags=${extlinux_attribute_output%% *}
	case $extlinux_flags in
		*i*) ;;
		*) die 'extlinux loader is not immutable' ;;
	esac
	rootfs_used_kib=$(du -sk -x "$mount_dir" | awk '{ print $1 }') ||
		die 'cannot measure the guest root filesystem'
	case $rootfs_used_kib in
		0|*[!0-9]*) die 'guest root filesystem measurement is invalid' ;;
	esac
	rootfs_tree_sha256=$(tree_digest)
}

write_manifest() {
	artifact_path=$work_dir/image.qcow2.bz2
	artifact_sha256=$(sha256_file "$artifact_path")
	artifact_sha512=$(sha512_file "$artifact_path")
	artifact_bytes=$(stat -c '%s' "$artifact_path") ||
		die 'cannot measure the final image'
	manifest_path=$work_dir/manifest.tsv
	{
		printf 'format\tajo.hostimage.manifest/v1\n'
		printf 'profile\tdigitalocean\n'
		printf 'source_commit\t%s\n' "$source_commit"
		printf 'source_tree\t%s\n' "$source_tree"
		printf 'source_provenance\t%s\n' "$source_provenance"
		printf 'source_date_epoch\t%s\n' "$source_date_epoch"
		printf 'build_identity_sha256\t%s\n' "$build_identity"
		printf 'build_module_sha256\t%s\n' "$build_module_sha256"
		printf 'profile_config_sha256\t%s\n' "$profile_config_sha256"
		printf 'inputs_config_sha256\t%s\n' "$inputs_config_sha256"
		printf 'inputs_lock_sha256\t%s\n' "$lock_sha256"
		printf 'inputs_module_sha256\t%s\n' "$inputs_module_sha256"
		printf 'builder_packages_sha256\t%s\n' "$builder_packages_sha256"
		printf 'builder_toolchain_sha256\t%s\n' \
			"$builder_toolchain_sha256"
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
		printf 'artifact\timage.qcow2.bz2\n'
		printf 'artifact_size_bytes\t%s\n' "$artifact_bytes"
		printf 'artifact_sha256\t%s\n' "$artifact_sha256"
		printf 'artifact_sha512\t%s\n' "$artifact_sha512"
		printf 'rootfs_used_kib\t%s\n' "$rootfs_used_kib"
		printf 'package_count\t%s\n' "$package_count"
		printf 'rootfs_tree_sha256\t%s\n' "$rootfs_tree_sha256"
		printf 'rootfs_tree_scope\t%s\n' \
			'gnu-tar-path-content-owner-mode-mtime-link-device-xattrs-acls'
		printf '%s\n' \
			'equivalence_basis	guest-visible-disk-bytes+rootfs_tree_sha256+extlinux_flags+manifest' \
			'nondeterministic_scope	qcow2-container+bzip2-representation'
		printf 'nondeterministic_field\tartifact_size_bytes\n'
		printf 'nondeterministic_field\tartifact_sha256\n'
		printf 'nondeterministic_field\tartifact_sha512\n'
		printf 'extlinux_flags\t%s\n' "$extlinux_flags"
		printf 'host_contract_ready\ttrue\n'
		while IFS="$(printf '\t')" read -r \
			package_name package_version package_arch
		do
			printf 'package\t%s\t%s\t%s\n' \
				"$package_name" "$package_version" "$package_arch"
		done < "$work_dir/packages.tsv"
		printf 'result\tpass\n'
	} > "$manifest_path"
}

stage_release() {
	stage_dir=$(mktemp -d "$output_parent/.ajo-digitalocean.XXXXXX") ||
		die 'cannot create image publication staging'
	stage_identity=$(path_identity "$stage_dir") ||
		die 'cannot identify image publication staging'
	chmod 0700 "$stage_dir"
	cp "$work_dir/image.qcow2.bz2" "$stage_dir/image.qcow2.bz2"
	cp "$work_dir/manifest.tsv" "$stage_dir/manifest.tsv"
	cp "$source_snapshot/src/inputs.lock" "$stage_dir/inputs.lock"
	chmod 0644 \
		"$stage_dir/image.qcow2.bz2" \
		"$stage_dir/manifest.tsv" \
		"$stage_dir/inputs.lock"
	(
		CDPATH='' cd -- "$stage_dir"
		sha256sum image.qcow2.bz2 manifest.tsv inputs.lock \
			> checksums.sha256
		sha512sum image.qcow2.bz2 manifest.tsv inputs.lock \
			> checksums.sha512
	)
	chmod 0644 "$stage_dir/checksums.sha256" "$stage_dir/checksums.sha512"
	chmod 0755 "$stage_dir"
	stage_identity=$(path_identity "$stage_dir") ||
		die 'cannot reidentify image publication staging'
}

publish_release() {
	current_output_identity=$(path_identity "$output_parent") ||
		die 'image output parent became unavailable'
	[ "$current_output_identity" = "$output_parent_identity" ] ||
		die 'image output parent identity changed'
	[ ! -e "$release_dir" ] && [ ! -L "$release_dir" ] ||
		die 'image release appeared during the build'
	current_stage_identity=$(path_identity "$stage_dir") ||
		die 'image publication staging became unavailable'
	[ "$current_stage_identity" = "$stage_identity" ] ||
		die 'image publication staging identity changed'
	mv -T -n -- "$stage_dir" "$release_dir" ||
		die 'cannot publish the image release'
	published_identity=$(path_identity "$release_dir") ||
		die 'published image release is unavailable'
	[ "$published_identity" = "$stage_identity" ] ||
		die 'image release publication lost a create-only race'
	stage_dir=
	stage_identity=
	log "image release: $release_dir"
}

validate_isolated_network() {
	route_count=$(awk 'NR > 1 { count++ } END { print count + 0 }' \
		/proc/net/route) ||
		die 'cannot inspect the isolated network namespace'
	[ "$route_count" -eq 0 ] ||
		die 'DigitalOcean image worker still has a network route'
}

run_worker() {
	[ "${AJO_IMAGE_NAMESPACE:-}" = worker ] ||
		die 'DigitalOcean image worker is private'
	validate_isolated_network

	umask 077
	work_dir=$(mktemp -d /tmp/ajo-image.XXXXXX) ||
		die 'cannot create the private image workspace'
	work_identity=$(path_identity "$work_dir") ||
		die 'cannot identify the private image workspace'
	trap cleanup EXIT
	trap 'handle_signal 129' HUP
	trap 'handle_signal 130' INT
	trap 'handle_signal 143' TERM

	copy_source_snapshot
	AJO_WORK_DIR=$work_dir
	AJO_WORK_IDENTITY=$work_identity
	AJO_IMAGE_NAMESPACE=snapshot
	export AJO_WORK_DIR AJO_WORK_IDENTITY AJO_IMAGE_NAMESPACE
	exec "$source_snapshot/src/providers/digitalocean.sh" \
		snapshot "$output_parent"
}

run_snapshot() {
	[ "${AJO_IMAGE_NAMESPACE:-}" = snapshot ] ||
		die 'DigitalOcean image snapshot is private'
	validate_isolated_network
	work_dir=${AJO_WORK_DIR:-}
	expected_work_identity=${AJO_WORK_IDENTITY:-}
	case $work_dir in
		/tmp/ajo-image.??????) ;;
		*) die 'private image workspace path is invalid' ;;
	esac
	[ "$repo_root" = "$work_dir/source" ] ||
		die 'private source snapshot path is invalid'
	work_identity=$(path_identity "$work_dir") ||
		die 'private image workspace is unavailable'
	[ "$work_identity" = "$expected_work_identity" ] ||
		die 'private image workspace identity changed'
	trap cleanup EXIT
	trap 'handle_signal 129' HUP
	trap 'handle_signal 130' INT
	trap 'handle_signal 143' TERM

	source_snapshot=$repo_root
	# shellcheck source=/dev/null
	. "$source_snapshot/src/inputs.conf"
	# shellcheck source=/dev/null
	. "$source_snapshot/src/providers/digitalocean.conf"
	prepare_private_cache
	connect_image
	partition_image

	mount_dir=$work_dir/root
	mkdir -m 0755 "$mount_dir"
	write_builder_mke2fs_config
	E2FSPROGS_FAKE_TIME=$source_date_epoch \
		MKE2FS_CONFIG="$mke2fs_config_path" \
		mkfs.ext4 -q -F -L root -U "$root_uuid" -m 1 \
		-O quota,project,^64bit \
		-E nodiscard,lazy_itable_init=0,lazy_journal_init=0,quotatype=prjquota \
		"$root_dev" ||
		die 'cannot create the ext4 root filesystem'
	root_mount_record=pending
	if mount -o prjquota "$root_dev" "$mount_dir"; then
		root_mount_record=unidentified
	else
		die 'cannot mount the image root filesystem'
	fi
	if identified_mount_record=$(mount_record "$mount_dir"); then
		root_mount_record=$identified_mount_record
	elif release_mount_state "$mount_dir" "$root_mount_record"; then
		root_mount_record=
		die 'cannot identify the image root mount'
	else
		error 'cannot release the unidentified image root mount'
		die 'cannot identify the image root mount'
	fi

	"$source_snapshot/src/inputs.sh" materialize digitalocean \
		--cache "$cache_mount_dir" \
		--root "$mount_dir"
	normalize_materialized_directory_modes
	release_mount "$cache_mount_dir" "$cache_mount_record" ||
		die 'cannot release the sealed input cache mount'
	cache_mount_record=

	configure_root

	inspect_root
	cd /
	release_mount "$mount_dir" "$root_mount_record" ||
		die 'cannot release the image root mount'
	root_mount_record=
	fsck_log=$work_dir/e2fsck.log
	if e2fsck -fn "$root_dev" > "$fsck_log" 2>&1; then
		rm -f -- "$fsck_log"
	else
		replay_log error "$fsck_log"
		die 'completed root filesystem is inconsistent'
	fi
	disconnect_nbd ||
		die 'cannot disconnect the completed image'

	bzip2 -9 -c "$image_path" > "$work_dir/image.qcow2.bz2" ||
		die 'cannot compress the final DigitalOcean image'
	write_manifest
	stage_release

	publish_release
}

[ "$#" -eq 2 ] || die 'invalid private DigitalOcean image invocation'
mode=$1
output_parent=$2
script_dir=${0%/*}
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	die 'cannot resolve DigitalOcean image module directory'
# The module lives in src/providers/; every source path is repository-relative, so
# the root above it is the working reference in all three modes (in snapshot
# mode the copied source tree mirrors the same layout).
repo_root=$(CDPATH='' cd -- "$script_dir/../.." && pwd -P) ||
	die 'cannot resolve the repository root'
input_cache=${AJO_INPUT_CACHE:-/var/cache/ajo-inputs}
source_commit=${AJO_SOURCE_COMMIT:-}
source_tree=${AJO_SOURCE_TREE:-}
source_provenance=${AJO_SOURCE_PROVENANCE:-}
source_date_epoch=${SOURCE_DATE_EPOCH:-}

case $mode in
	run)
		AJO_IMAGE_NAMESPACE=outer
		export AJO_IMAGE_NAMESPACE
		validate_preflight
		AJO_IMAGE_NAMESPACE=worker
		export AJO_IMAGE_NAMESPACE
		exec unshare -m -n --propagation private -- \
			"$repo_root/src/providers/digitalocean.sh" worker "$output_parent"
		;;
	worker)
		validate_preflight
		run_worker
		;;
	snapshot)
		validate_preflight
		run_snapshot
		;;
	*) die 'invalid private DigitalOcean image mode' ;;
esac
