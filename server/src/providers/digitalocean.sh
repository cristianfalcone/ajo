#!/bin/sh
# Concrete, offline HostImage builder for the active DigitalOcean profile.
# image.sh supplies the build context; sourcing this module does not run it.
# shellcheck disable=SC2154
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
	printf '%s\n' "$source_inputs" | awk -F '\t' -v name="$1" '
		$2 == name { print $1; found++ }
		END { exit found == 1 ? 0 : 1 }
	'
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

# Bind material source and builder inputs; provenance labels do not change bytes.
identify_build() {
	build_identity=$(
		printf 'ajo.hostimage.build/v3\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$source_commit" \
			"$source_tree" \
			"$source_date_epoch" \
			"$source_inputs_sha256" \
			"$builder_packages_sha256" \
			"$builder_toolchain_sha256" \
			"$builder_mke2fs_config_sha256" \
			"$builder_kernel_release" |
			sha256sum
	) || die 'cannot derive build identity'
	build_identity=${build_identity%% *}
	validate_hex 64 "$build_identity" ||
		die 'build identity is invalid'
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

	source_records=$(source_inventory "$repo_root") ||
		die 'source inventory is invalid or a declared file is unavailable'
	source_inputs=$(source_content "$source_records")
	source_inputs_sha256=$(printf '%s\n' "$source_inputs" | sha256sum)
	source_inputs_sha256=${source_inputs_sha256%% *}
	[ -x "$repo_root/src/inputs.sh" ] ||
		die 'src/inputs.sh is not executable'

	build_module_sha256=$(source_input_sha256 src/providers/digitalocean.sh)
	profile_config_sha256=$(source_input_sha256 src/providers/digitalocean.conf)
	inputs_config_sha256=$(source_input_sha256 src/inputs.conf)
	lock_sha256=$(source_input_sha256 src/inputs.lock)
	inputs_module_sha256=$(source_input_sha256 src/inputs.sh)
	source_input_sha256 src/image.sh >/dev/null || die 'image dispatcher is not declared'
	source_input_sha256 src/source.sh >/dev/null || die 'source inventory module is not declared'
	load_builder_mke2fs_config
	identify_builder_environment
	identify_build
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
	mkdir -m 0700 "$source_snapshot" || die 'cannot create private source snapshot'
	while IFS="$(printf '\t')" read -r source_hash source_name source_file_identity; do
		[ "$(source_identity "$repo_root/$source_name")" = "$source_file_identity" ] ||
			die "source input identity changed before snapshotting: $source_name"
		[ "$(sha256_file "$repo_root/$source_name")" = "$source_hash" ] ||
			die "source input changed before snapshotting: $source_name"
		mkdir -p "$source_snapshot/${source_name%/*}" || die 'cannot create source snapshot directory'
		cp "$repo_root/$source_name" "$source_snapshot/$source_name" ||
			die "cannot snapshot source file: $source_name"
		[ "$(source_identity "$repo_root/$source_name")" = "$source_file_identity" ] ||
			die "source input identity changed while snapshotting: $source_name"
		[ "$(sha256_file "$source_snapshot/$source_name")" = \
			"$source_hash" ] &&
			[ "$(sha256_file "$repo_root/$source_name")" = \
			"$source_hash" ] ||
			die "source file changed while snapshotting: $source_name"
		case $source_name in
			*.sh) chmod 0755 "$source_snapshot/$source_name" || die 'cannot set source snapshot mode' ;;
		esac
	done <<EOF
$source_records
EOF
	snapshot_records=$(source_inventory "$source_snapshot") || die 'source snapshot inventory is invalid'
	[ "$(source_content "$snapshot_records")" = "$source_inputs" ] ||
		die 'source snapshot inventory changed'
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
			while IFS="$(printf '\t')" read -r _source_hash source_name; do
				expected_blob=$(source_git rev-parse \
					--verify "$source_commit:$source_name") ||
					die "source file is absent from the declared commit: $source_name"
				snapshot_blob=$(source_git hash-object --no-filters \
					"$source_snapshot/$source_name") ||
					die "cannot identify source snapshot: $source_name"
				[ "$snapshot_blob" = "$expected_blob" ] ||
					die "source snapshot differs from the declared commit: $source_name"
			done <<EOF
$source_inputs
EOF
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
	cp "$repo_root/src/guest/shared-root.sh" "$shared_root_hook" || \
		die 'cannot install guest source: shared-root.sh'
	chown 0:0 "$shared_root_hook" ||
		die 'cannot own guest shared-root boot hook'
	set_guest_file_mode "$shared_root_hook" 0755
	"$BUSYBOX" ash -n "$shared_root_hook" ||
		die 'guest shared-root boot hook has invalid ash syntax'

	# Rootless pasta requires /dev/net/tun. Load tun through the boot modules service.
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
	projection_library=$mount_dir/usr/local/libexec/ajo/projection.sh
	[ ! -L "$projection_library" ] || die 'guest projection library is a symlink'
	cp "$repo_root/src/guest/projection.sh" "$projection_library" ||
		die 'cannot install the guest projection library'
	chown 0:0 "$projection_library" || die 'cannot own the guest projection library'
	set_guest_file_mode "$projection_library" 0644
	"$BUSYBOX" ash -n "$projection_library" || die 'guest projection library has invalid ash syntax'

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
	cp "$repo_root/src/guest/apps-projection.sh" "$apps_projection_path" || \
		die 'cannot install guest source: apps-projection.sh'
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
	cp "$repo_root/src/guest/data-projection.sh" "$data_projection_path" || \
		die 'cannot install guest source: data-projection.sh'
	chown 0:0 "$data_projection_path" ||
		die 'cannot own the guest data projection executable'
	set_guest_file_mode "$data_projection_path" 0755
	"$BUSYBOX" ash -n "$data_projection_path" ||
		die 'guest data projection executable has invalid ash syntax'
}

configure_images_projection() {
	# Publish the operator's image inventory for deployment and rollback controls.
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
	cp "$repo_root/src/guest/images-projection.sh" "$images_projection_path" || \
		die 'cannot install guest source: images-projection.sh'
	chown 0:0 "$images_projection_path" ||
		die 'cannot own the guest images projection executable'
	set_guest_file_mode "$images_projection_path" 0755
	"$BUSYBOX" ash -n "$images_projection_path" ||
		die 'guest images projection executable has invalid ash syntax'
}

configure_port_registry() {
	# Each App name keeps the loopback port assigned on its first deployment.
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
	cp "$repo_root/src/guest/port-claim.sh" "$port_claim_path" || \
		die 'cannot install guest source: port-claim.sh'
	chown 0:0 "$port_claim_path" ||
		die 'cannot own the guest port claim helper'
	set_guest_file_mode "$port_claim_path" 0755
	"$BUSYBOX" ash -n "$port_claim_path" ||
		die 'guest port claim helper has invalid ash syntax'
}

configure_app_vhost() {
	# Derive each App vhost from the App name and the host's validated hostname.
	app_vhost_path=$mount_dir/usr/local/libexec/ajo/app-vhost
	[ ! -L "$app_vhost_path" ] ||
		die 'guest app vhost helper path is a symlink'
	cp "$repo_root/src/guest/app-vhost.sh" "$app_vhost_path" || \
		die 'cannot install guest source: app-vhost.sh'
	chown 0:0 "$app_vhost_path" ||
		die 'cannot own the guest app vhost helper'
	set_guest_file_mode "$app_vhost_path" 0755
	"$BUSYBOX" ash -n "$app_vhost_path" ||
		die 'guest app vhost helper has invalid ash syntax'
}

configure_app_launcher() {
	# Deployment and activation use the same launcher and containment policy.
	# The operator reads per-App secrets from a private environment-file directory.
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
	cp "$repo_root/src/guest/app-launch.sh" "$launcher_path" || \
		die 'cannot install guest source: app-launch.sh'
	chown 0:0 "$launcher_path" ||
		die 'cannot own the guest app launcher executable'
	set_guest_file_mode "$launcher_path" 0755
	"$BUSYBOX" ash -n "$launcher_path" ||
		die 'guest app launcher executable has invalid ash syntax'

	resume_path=$mount_dir/usr/local/libexec/ajo/app-resume
	[ ! -L "$resume_path" ] ||
		die 'guest App resume path is a symlink'
	cp "$repo_root/src/guest/app-resume.sh" "$resume_path" || \
		die 'cannot install guest source: app-resume.sh'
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
	cp "$repo_root/src/guest/backup-connect.sh" "$connect_path" || \
		die 'cannot install guest source: backup-connect.sh'
	chown 0:0 "$connect_path" ||
		die 'cannot own the guest backup connect executable'
	set_guest_file_mode "$connect_path" 0755
	"$BUSYBOX" ash -n "$connect_path" ||
		die 'guest backup connect executable has invalid ash syntax'

	kit_path=$mount_dir/usr/local/libexec/ajo/backup-kit
	[ ! -L "$kit_path" ] ||
		die 'guest backup kit path is a symlink'
	cp "$repo_root/src/guest/backup-kit.sh" "$kit_path" || \
		die 'cannot install guest source: backup-kit.sh'
	chown 0:0 "$kit_path" ||
		die 'cannot own the guest backup kit executable'
	set_guest_file_mode "$kit_path" 0755
	"$BUSYBOX" ash -n "$kit_path" ||
		die 'guest backup kit executable has invalid ash syntax'
}

configure_ops_agent() {
	# Install the typed operations agent; containers receive its FIFO explicitly.
	ops_dir=$mount_dir/var/lib/ajo-ops
	if [ -e "$ops_dir" ] || [ -L "$ops_dir" ]; then
		die 'guest ops directory path is already in use'
	fi
	mkdir -m 0700 "$ops_dir" ||
		die 'cannot create the guest ops directory'
	chown 1000:1000 "$ops_dir" ||
		die 'cannot own the guest ops directory'
	set_guest_directory_mode "$ops_dir" 0700

	# Receipt leaves are readable through an explicit admin mount; their parent
	# remains private. Journals and the import workspace never enter that mount.
	for deploy_directory in deploy deploy/journals deploy/results; do
		deploy_path=$ops_dir/$deploy_directory
		mkdir -m 0700 "$deploy_path" || die 'cannot create private deployment state'
		chown 1000:1000 "$deploy_path" || die 'cannot own private deployment state'
		set_guest_directory_mode "$deploy_path" 0700
	done
	set_guest_directory_mode "$ops_dir/deploy/results" 0755
	deploy_workspace=$mount_dir/var/lib/ajo-deploy
	[ ! -e "$deploy_workspace" ] && [ ! -L "$deploy_workspace" ] ||
		die 'guest deployment workspace path is already in use'
	mkdir -m 0700 "$deploy_workspace" || die 'cannot create deployment workspace'
	chown 1000:1000 "$deploy_workspace" || die 'cannot own deployment workspace'
	set_guest_directory_mode "$deploy_workspace" 0700
	for deploy_program in app-deploy app-import; do
		deploy_program_path=$mount_dir/usr/local/libexec/ajo/$deploy_program
		[ ! -L "$deploy_program_path" ] || die 'guest deployment helper is a symlink'
		cp "$repo_root/src/guest/$deploy_program.sh" "$deploy_program_path" ||
			die 'cannot install guest deployment helper'
		chown 0:0 "$deploy_program_path" || die 'cannot own guest deployment helper'
		set_guest_file_mode "$deploy_program_path" 0755
		"$BUSYBOX" ash -n "$deploy_program_path" || die 'invalid deployment helper syntax'
	done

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
	cp "$repo_root/src/guest/ops-agent.sh" "$ops_agent_path" || \
		die 'cannot install guest source: ops-agent.sh'
	chown 0:0 "$ops_agent_path" ||
		die 'cannot own the guest ops agent executable'
	set_guest_file_mode "$ops_agent_path" 0755
	"$BUSYBOX" ash -n "$ops_agent_path" ||
		die 'guest ops agent executable has invalid ash syntax'

	ops_service_path=$mount_dir/etc/init.d/ajo-ops-agent
	[ ! -L "$ops_service_path" ] ||
		die 'guest ops agent OpenRC service path is a symlink'
	cp "$repo_root/src/guest/ops-agent-service.sh" "$ops_service_path" || \
		die 'cannot install guest source: ops-agent-service.sh'
	set_guest_file_mode "$ops_service_path" 0755
	"$BUSYBOX" ash -n "$ops_service_path" ||
		die 'guest ops agent OpenRC service has invalid ash syntax'
	grep -Fqx 'command_user="ajo-ops:ajo-ops"' "$ops_service_path" ||
		die 'guest ops agent service does not drop to the operator'
}

configure_ingress() {
	# Unknown hosts and direct-IP requests must not select an App.
	# Reject HTTP without a response and TLS before certificate selection.
	ingress_dir=$mount_dir/etc/nginx/http.d
	if [ ! -d "$ingress_dir" ] || [ -L "$ingress_dir" ]; then
		die 'guest nginx site directory is unavailable'
	fi

	# This location fragment is opt-in; it must not live under http.d/*.conf.
	uploads_path=$mount_dir/etc/nginx/ajo-admin-uploads.conf
	if [ -e "$uploads_path" ] || [ -L "$uploads_path" ]; then
		die 'guest admin upload policy path is already in use'
	fi
	cp "$repo_root/src/guest/admin-uploads.conf" "$uploads_path" ||
		die 'cannot install guest admin upload policy'
	chown 0:0 "$uploads_path" ||
		die 'cannot own guest admin upload policy'
	set_guest_file_mode "$uploads_path" 0644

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
	cp "$repo_root/src/guest/renew-cert.sh" "$renew_path" || \
		die 'cannot install guest source: renew-cert.sh'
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
	cp "$repo_root/src/guest/security-check.sh" "$security_path" || \
		die 'cannot install guest source: security-check.sh'
	chown 0:0 "$security_path" ||
		die 'cannot own the guest security check executable'
	set_guest_file_mode "$security_path" 0755
	"$BUSYBOX" ash -n "$security_path" ||
		die 'guest security check executable has invalid ash syntax'

	security_update_path=$mount_dir/usr/local/libexec/ajo/security-update
	[ ! -L "$security_update_path" ] ||
		die 'guest security update path is a symlink'
	cp "$repo_root/src/guest/security-update.sh" "$security_update_path" || \
		die 'cannot install guest source: security-update.sh'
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
	guest_uploads_path=$mount_dir/etc/nginx/ajo-admin-uploads.conf
	[ -f "$guest_uploads_path" ] && [ ! -L "$guest_uploads_path" ] ||
		die 'guest admin upload policy is unavailable'
	[ "$(stat -c '%u:%g:%a' -- "$guest_uploads_path")" = '0:0:644' ] ||
		die 'guest admin upload policy ownership or mode is invalid'
	cmp -s "$repo_root/src/guest/admin-uploads.conf" "$guest_uploads_path" ||
		die 'guest admin upload policy differs from authenticated source'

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
	# Podman's runroot and pause-process state are boot-scoped, but /tmp persists
	# here. Clear the complete operator runtime directory before restoring Apps.
	podman_run_hook=$mount_dir/etc/local.d/podman-run.start
	[ ! -L "$podman_run_hook" ] ||
		die 'guest podman runroot hook path is a symlink'
	cp "$repo_root/src/guest/podman-run.sh" "$podman_run_hook" || \
		die 'cannot install guest source: podman-run.sh'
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
	cp "$repo_root/src/guest/restart-apps.sh" "$app_restart_hook" || \
		die 'cannot install guest source: restart-apps.sh'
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
	cp "$repo_root/src/guest/resource-limits.conf" "$resource_config" || \
		die 'cannot install guest source: resource-limits.conf'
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
	cp "$repo_root/src/guest/app-boundary.sh" "$boundary_path" || \
		die 'cannot install guest source: app-boundary.sh'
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
	cp "$repo_root/src/guest/contain-apps.sh" "$contain_path" || \
		die 'cannot install guest source: contain-apps.sh'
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
	# Root freezes the complete App subtree; the operator creates and owns its
	# verified data archive. Restore requires a matching checksum.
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
	cp "$repo_root/src/guest/backup-apps.sh" "$backup_sweep_path" || \
		die 'cannot install guest source: backup-apps.sh'
	chown 0:0 "$backup_sweep_path" ||
		die 'cannot own the guest backup sweep executable'
	set_guest_file_mode "$backup_sweep_path" 0755
	"$BUSYBOX" ash -n "$backup_sweep_path" ||
		die 'guest backup sweep has invalid ash syntax'

	app_restore_path=$mount_dir/usr/local/libexec/ajo/app-restore
	[ ! -L "$app_restore_path" ] || die 'guest app restore path is a symlink'
	cp "$repo_root/src/guest/app-restore.sh" "$app_restore_path" || \
		die 'cannot install guest source: app-restore.sh'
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
	# Previews expire seven days after deployment. Retirement removes their
	# containers, data, routing, certificate state and port claims.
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
	cp "$repo_root/src/guest/port-release.sh" "$port_release_path" || \
		die 'cannot install guest source: port-release.sh'
	chown 0:0 "$port_release_path" ||
		die 'cannot own the guest port release helper'
	set_guest_file_mode "$port_release_path" 0755
	"$BUSYBOX" ash -n "$port_release_path" ||
		die 'guest port release helper has invalid ash syntax'

	preview_sweep_path=$mount_dir/usr/local/libexec/ajo/preview-sweep
	[ ! -L "$preview_sweep_path" ] ||
		die 'guest preview sweep path is a symlink'
	cp "$repo_root/src/guest/preview-sweep.sh" "$preview_sweep_path" || \
		die 'cannot install guest source: preview-sweep.sh'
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
	boot_record_path=$first_boot_dir/boot-record.sh
	[ ! -L "$boot_record_path" ] || die 'guest boot record module is a symlink'
	cp "$repo_root/src/guest/boot-record.sh" "$boot_record_path" ||
		die 'cannot install guest source: boot-record.sh'
	chown 0:0 "$boot_record_path" || die 'cannot own guest boot record module'
	set_guest_file_mode "$boot_record_path" 0644
	"$BUSYBOX" ash -n "$boot_record_path" || die 'guest boot record module has invalid ash syntax'
	[ ! -L "$first_boot_path" ] ||
		die 'guest first-boot executable path is a symlink'
	cp "$repo_root/src/guest/first-boot.sh" "$first_boot_path" || \
		die 'cannot install guest source: first-boot.sh'
	set_guest_file_mode "$first_boot_path" 0755
	"$BUSYBOX" ash -n "$first_boot_path" ||
		die 'guest first-boot executable has invalid ash syntax'

	first_boot_service=$mount_dir/etc/init.d/ajo-first-boot
	[ ! -L "$first_boot_service" ] ||
		die 'guest first-boot OpenRC service path is a symlink'
	cp "$repo_root/src/guest/first-boot-service.sh" "$first_boot_service" || \
		die 'cannot install guest source: first-boot-service.sh'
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
	# TLS validation and renewal require an accurate clock. Use the existing
	# BusyBox ntpd service at normal priority; boot tests cover its resident cost.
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
	# sshd uses the first matching directive. Set local forwarding explicitly
	# and limit its destination to the App's loopback ingress port.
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
		usr/bin/jq \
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
		printf 'source_inputs_sha256\t%s\n' "$source_inputs_sha256"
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
	exec "$source_snapshot/src/image.sh" \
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
