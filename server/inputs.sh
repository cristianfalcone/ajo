#!/bin/sh
# Seal and verify the exact Alpine inputs for the active DigitalOcean image.
set -eu
LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

BUNDLE_MAX_BYTES=134217728
BUNDLE_MAX_EXPANDED_BYTES=268435456
BUNDLE_MAX_MEMBERS=512

work_dir=
cache_temp=
lock_temp=
canonical_lock_file=
lock_digest=
policy_digest=
materialization_root=
materialization_root_identity=
verified_objects_dir=
bundle_output=
bundle_parent=
bundle_temp=
bundle_file=
expected_bundle_sha256=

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

die_with_log() {
	failure_message=$1
	failure_log=$2
	if [ -f "$failure_log" ] && [ ! -L "$failure_log" ]; then
		while IFS= read -r failure_line || [ -n "$failure_line" ]; do
			error "$failure_line"
		done < "$failure_log"
	fi
	die "$failure_message"
}

show_usage() {
	prefix=$1
	printf '%s%s\n' \
		"$prefix" 'usage: ./inputs.sh lock digitalocean --cache DIR' \
		"$prefix" '       ./inputs.sh verify --cache DIR' \
		"$prefix" '       ./inputs.sh materialize digitalocean --cache DIR --root DIR [--bundle FILE]' \
		"$prefix" '       ./inputs.sh verify-bundle FILE --sha256 SHA256' \
		"$prefix" '       ./inputs.sh --help'
}

usage_error() {
	show_usage '[ajo] [error] ' >&2
	exit 2
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e

	case ${cache_temp:-} in
		"$cache_dir"/.ajo-object.*)
			[ -L "$cache_temp" ] ||
				rm -f -- "$cache_temp" ||
				cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove an unexpected cache temporary'
			cleanup_status=1
			;;
	esac
	cache_temp=

	case ${bundle_temp:-} in
		"$bundle_parent"/.ajo-inputs-bundle.*)
			[ -L "$bundle_temp" ] ||
				rm -f -- "$bundle_temp" ||
				cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove an unexpected bundle temporary'
			cleanup_status=1
			;;
	esac
	bundle_temp=

	case ${lock_temp:-} in
		*/.inputs.lock.*)
			[ -L "$lock_temp" ] ||
				rm -f -- "$lock_temp" ||
				cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove an unexpected lock temporary'
			cleanup_status=1
			;;
	esac
	lock_temp=

	case ${work_dir:-} in
		/tmp/ajo-inputs.*)
			rm -rf -- "$work_dir" || cleanup_status=1
			;;
		'') ;;
		*)
			error 'refusing to remove an unexpected work directory'
			cleanup_status=1
			;;
	esac
	work_dir=
	exit "$cleanup_status"
}

require_command() {
	command -v "$1" >/dev/null 2>&1 ||
		die "required command is unavailable: $1"
}

validate_cache_dir() {
	case $cache_dir in
		/*) ;;
		*) die 'cache path must be absolute' ;;
	esac
	[ "$cache_dir" != / ] ||
		die 'cache path must not be the filesystem root'
	[ -d "$cache_dir" ] || die 'cache directory is unavailable'
	[ ! -L "$cache_dir" ] || die 'cache path must not be a symbolic link'

	cache_resolved=$(CDPATH='' cd -- "$cache_dir" && pwd -P) ||
		die 'cannot resolve cache directory'
	[ "$cache_resolved" = "$cache_dir" ] ||
		die 'cache path must be canonical'

	cache_component=$cache_dir
	while [ "$cache_component" != / ]; do
		[ ! -L "$cache_component" ] ||
			die 'cache path contains a symbolic link'
		cache_component=${cache_component%/*}
		[ -n "$cache_component" ] || cache_component=/
	done

	cache_owner=$(stat -c '%u' "$cache_dir") ||
		die 'cannot inspect cache owner'
	[ "$cache_owner" = "$(id -u)" ] ||
		die 'cache directory must be owned by the current user'

	cache_mode=$(stat -c '%a' "$cache_dir") ||
		die 'cannot inspect cache permissions'
	case $cache_mode in
		[0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;;
		*) die 'cache directory has an unsupported mode' ;;
	esac
	cache_other=${cache_mode#"${cache_mode%?}"}
	cache_without_other=${cache_mode%?}
	cache_group=${cache_without_other#"${cache_without_other%?}"}
	case "$cache_group$cache_other" in
		*[2367]*) die 'cache directory must not be group/world-writable' ;;
	esac
}

validate_materialization_root_path() {
	case $materialization_root in
		/*) ;;
		*) die 'materialization root must be absolute' ;;
	esac
	[ "$materialization_root" != / ] ||
		die 'materialization root must not be the filesystem root'
	case $materialization_root in
		*[!A-Za-z0-9_./-]*)
			die 'materialization root contains unsupported characters'
			;;
	esac
}

validate_bundle_output() {
	case $bundle_output in
		/*) ;;
		*) die 'bundle output path must be absolute' ;;
	esac
	[ "$bundle_output" != / ] ||
		die 'bundle output path must not be the filesystem root'
	case $bundle_output in
		*[!A-Za-z0-9_./-]*)
			die 'bundle output path contains unsupported characters'
			;;
	esac
	[ ! -e "$bundle_output" ] && [ ! -L "$bundle_output" ] ||
		die 'bundle output already exists'

	bundle_parent=${bundle_output%/*}
	[ -n "$bundle_parent" ] || bundle_parent=/
	[ -d "$bundle_parent" ] && [ ! -L "$bundle_parent" ] ||
		die 'bundle output parent is unavailable'
	bundle_parent_resolved=$(
		CDPATH='' cd -- "$bundle_parent" && pwd -P
	) || die 'cannot resolve bundle output parent'
	[ "$bundle_parent_resolved" = "$bundle_parent" ] ||
		die 'bundle output parent must be canonical'
	bundle_parent_owner=$(stat -c '%u' "$bundle_parent") ||
		die 'cannot inspect bundle output parent owner'
	[ "$bundle_parent_owner" = "$(id -u)" ] ||
		die 'bundle output parent must be owned by the current user'
	bundle_parent_mode=$(stat -c '%a' "$bundle_parent") ||
		die 'cannot inspect bundle output parent permissions'
	bundle_other=${bundle_parent_mode#"${bundle_parent_mode%?}"}
	bundle_without_other=${bundle_parent_mode%?}
	bundle_group=${bundle_without_other#"${bundle_without_other%?}"}
	case "$bundle_group$bundle_other" in
		*[2367]*)
			die 'bundle output parent must not be group/world-writable'
			;;
	esac

	case "$bundle_output/" in
		"$cache_dir/"*)
			die 'bundle output must be outside the input cache'
			;;
		"$materialization_root/"*)
			die 'bundle output must be outside the materialization root'
			;;
	esac
}

validate_materialization_root() {
	validate_materialization_root_path
	[ "$(id -u)" -eq 0 ] ||
		die 'root privileges are required to materialize Alpine inputs'
	[ -d "$materialization_root" ] ||
		die 'materialization root is unavailable'
	[ ! -L "$materialization_root" ] ||
		die 'materialization root must not be a symbolic link'

	materialization_resolved=$(
		CDPATH='' cd -- "$materialization_root" && pwd -P
	) || die 'cannot resolve materialization root'
	[ "$materialization_resolved" = "$materialization_root" ] ||
		die 'materialization root must be canonical'

	materialization_component=$materialization_root
	while [ "$materialization_component" != / ]; do
		[ ! -L "$materialization_component" ] ||
			die 'materialization root contains a symbolic link'
		materialization_component=${materialization_component%/*}
		[ -n "$materialization_component" ] ||
			materialization_component=/
	done

	materialization_root_identity=$(
		stat -c '%d:%i:%u:%a:%F' "$materialization_root"
	) || die 'cannot inspect materialization root'
	IFS=: read -r materialization_device materialization_inode \
		materialization_owner materialization_mode materialization_type \
		materialization_extra <<EOF
$materialization_root_identity
EOF
	case "$materialization_device:$materialization_inode" in
		:*|*:|*:*:*|*[!0-9:]*) die 'materialization root identity is invalid' ;;
	esac
	[ "$materialization_owner" = 0 ] ||
		die 'materialization root must be owned by root'
	[ "$materialization_type" = directory ] &&
		[ -z "$materialization_extra" ] ||
		die 'materialization root identity is invalid'
	case $materialization_mode in
		700|755) ;;
		*) die 'materialization root must use mode 0700 or 0755' ;;
	esac

	case "$materialization_root/" in
		"$cache_dir/"*)
			die 'materialization root must be outside the input cache'
			;;
	esac
	case "$cache_dir/" in
		"$materialization_root/"*)
			die 'input cache must be outside the materialization root'
			;;
	esac

	[ -r /proc/self/mountinfo ] ||
		die 'cannot inspect materialization mounts'
	awk -v target="$materialization_root" '
		$5 == target { matches++ }
		END { exit matches == 1 ? 0 : 1 }
	' /proc/self/mountinfo ||
		die 'materialization root must be one exact mount'

	for materialization_entry in \
		"$materialization_root"/* \
		"$materialization_root"/.[!.]* \
		"$materialization_root"/..?*
	do
		[ -e "$materialization_entry" ] ||
			[ -L "$materialization_entry" ] ||
			continue
		if [ "$materialization_entry" = \
			"$materialization_root/lost+found" ] &&
			[ -d "$materialization_entry" ] &&
			[ ! -L "$materialization_entry" ] &&
			[ "$(stat -c '%u:%a' "$materialization_entry")" = 0:700 ]
		then
			continue
		fi
		die 'materialization root must be empty except for lost+found'
	done
}

verify_materialization_root_identity() {
	current_materialization_identity=$(
		stat -c '%d:%i:%u:%a:%F' "$materialization_root"
	) || die 'materialization root became unavailable'
	[ "$current_materialization_identity" = \
		"$materialization_root_identity" ] ||
		die 'materialization root identity changed'
	[ -d "$materialization_root" ] &&
		[ ! -L "$materialization_root" ] ||
		die 'materialization root identity changed'
	awk -v target="$materialization_root" '
		$5 == target { matches++ }
		END { exit matches == 1 ? 0 : 1 }
	' /proc/self/mountinfo ||
		die 'materialization root mount changed'
}

snapshot_lock() {
	canonical_lock_file=$lock_file
	[ -f "$canonical_lock_file" ] && [ ! -L "$canonical_lock_file" ] ||
		die 'inputs lock is unavailable'
	lock_snapshot=$work_dir/inputs.lock
	cp "$canonical_lock_file" "$lock_snapshot" ||
		die 'cannot snapshot inputs lock'
	chmod 0400 "$lock_snapshot" ||
		die 'cannot protect inputs lock snapshot'
	if [ ! -f "$canonical_lock_file" ] ||
		[ -L "$canonical_lock_file" ] ||
		! cmp -s "$lock_snapshot" "$canonical_lock_file"
	then
		die 'inputs lock changed while snapshotting'
	fi
	lock_file=$lock_snapshot
}

is_sha256() {
	[ "${#1}" -eq 64 ] || return 1
	case $1 in
		*[!0-9a-f]*) return 1 ;;
	esac
}

validate_policy_values() {
	for policy_value
	do
		printf '%s\n' "$policy_value" |
			awk '
				NR != 1 || $0 !~ /^[[:graph:]]+$/ { invalid = 1 }
				END { exit invalid || NR != 1 }
			' ||
			die 'input policy contains an invalid scalar value'
	done
}

validate_config() {
	validate_policy_values \
		"$ALPINE_RELEASE" \
		"$ALPINE_MIRROR" \
		"$ALPINE_ARCH" \
		"$ALPINE_RELEASE_KEY_URL" \
		"$ALPINE_RELEASE_KEY_FINGERPRINT" \
		"$ALPINE_RELEASE_KEY_SHA256" \
		"$ALPINE_APK_KEY_FILE" \
		"$ALPINE_APK_KEY_ID" \
		"$ALPINE_APK_KEY_URL" \
		"$ALPINE_APK_KEY_SHA256" \
		"$ALPINE_BASE_SHA256" \
		"$ALPINE_BASE_SHA512" \
		"$ALPINE_BASE_SIZE"
	printf '%s\n' "$ALPINE_RELEASE" |
		awk '/^[0-9]+\.[0-9]+\.[0-9]+$/ { valid = 1 } END { exit !valid }' ||
		die 'Alpine release is invalid'
	ALPINE_BRANCH=${ALPINE_RELEASE%.*}
	[ "$ALPINE_ARCH" = x86_64 ] ||
		die 'Alpine architecture is unsupported'
	[ "$ALPINE_MIRROR" = 'https://dl-cdn.alpinelinux.org/alpine' ] ||
		die 'Alpine mirror is unsupported'
	[ "$ALPINE_RELEASE_KEY_URL" = 'https://alpinelinux.org/keys/ncopa.asc' ] ||
		die 'Alpine release key provenance is unsupported'
	is_sha256 "$ALPINE_RELEASE_KEY_SHA256" ||
		die 'Alpine release key digest is invalid'
	[ "${#ALPINE_RELEASE_KEY_FINGERPRINT}" -eq 40 ] ||
		die 'Alpine release key fingerprint is invalid'
	case $ALPINE_RELEASE_KEY_FINGERPRINT in
		*[!0-9A-F]*) die 'Alpine release key fingerprint is invalid' ;;
	esac
	[ "$ALPINE_APK_KEY_ID" = 6165ee59 ] ||
		die 'Alpine APK key ID is unsupported'
	[ "$ALPINE_APK_KEY_FILE" = \
		'alpine-devel@lists.alpinelinux.org-6165ee59.rsa.pub' ] ||
		die 'Alpine APK key filename is unsupported'
	is_sha256 "$ALPINE_APK_KEY_SHA256" ||
		die 'Alpine APK key digest is invalid'
	is_sha256 "$ALPINE_BASE_SHA256" ||
		die 'Alpine base digest is invalid'
	[ "${#ALPINE_BASE_SHA512}" -eq 128 ] ||
		die 'Alpine base SHA-512 is invalid'
	case $ALPINE_BASE_SHA512 in
		*[!0-9a-f]*) die 'Alpine base SHA-512 is invalid' ;;
	esac
	case $ALPINE_BASE_SIZE in
		0|[1-9][0-9]*) ;;
		*) die 'Alpine base size is invalid' ;;
	esac
}

prepare_work_dir() {
	umask 077
	work_dir=$(mktemp -d /tmp/ajo-inputs.XXXXXX) ||
		die 'cannot create inputs work directory'
	case $work_dir in
		/tmp/ajo-inputs.*) ;;
		*) die 'unexpected inputs work directory' ;;
	esac
	trap cleanup EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	mkdir "$work_dir/state" "$work_dir/staging"
}

prepare_expected_roots() {
	expected_roots_unsorted=$work_dir/expected-roots.unsorted
	printf '%s\n' "$AJO_INPUT_ROOTS" |
		awk '
			NF {
				if (NF != 1 || $0 != $1 ||
				    $1 !~ /^[A-Za-z0-9][A-Za-z0-9._+~-]*$/)
					exit 1
				print
			}
		' > "$expected_roots_unsorted" ||
		die 'package root set is invalid'
	LC_ALL=C sort "$expected_roots_unsorted" > "$work_dir/expected-roots" ||
		die 'cannot canonicalize package root set'
	[ -s "$work_dir/expected-roots" ] ||
		die 'package root set is empty'
	[ "$(LC_ALL=C sort -u "$work_dir/expected-roots" |
		wc -l | awk '{ print $1 }')" = \
		"$(wc -l < "$work_dir/expected-roots" |
		awk '{ print $1 }')" ] ||
		die 'package root set contains duplicates'
}

validate_lock() {
	[ -f "$lock_file" ] && [ ! -L "$lock_file" ] ||
		die 'inputs lock is unavailable'
	case $lock_file in
		/*) ;;
		*) die 'inputs lock path must be absolute' ;;
	esac

	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	release_dir=$ALPINE_MIRROR/v$ALPINE_BRANCH/releases/$ALPINE_ARCH
	if ! awk -F '\t' \
		-v state="$work_dir/state" \
		-v expected_roots="$work_dir/expected-roots" \
		-v release="$ALPINE_RELEASE" \
		-v branch="$ALPINE_BRANCH" \
		-v arch="$ALPINE_ARCH" \
		-v mirror="$ALPINE_MIRROR" \
		-v base_file="$base_file" \
		-v base_sha="$ALPINE_BASE_SHA256" \
		-v base_size="$ALPINE_BASE_SIZE" \
		-v release_dir="$release_dir" \
		-v release_key_url="$ALPINE_RELEASE_KEY_URL" \
		-v release_key_fingerprint="$ALPINE_RELEASE_KEY_FINGERPRINT" \
		-v release_key_sha="$ALPINE_RELEASE_KEY_SHA256" \
		-v apk_key_url="$ALPINE_APK_KEY_URL" \
		-v apk_key_file="$ALPINE_APK_KEY_FILE" \
		-v apk_key_id="$ALPINE_APK_KEY_ID" \
		-v apk_key_sha="$ALPINE_APK_KEY_SHA256" '
		function invalid() {
			bad = 1
		}
		function is_sha(value) {
			return length(value) == 64 && value ~ /^[0-9a-f]+$/
		}
		function is_size(value) {
			return value ~ /^(0|[1-9][0-9]*)$/
		}
		function is_value(value) {
			return value != "" && value ~ /^[[:graph:]]+$/
		}
		function is_file(value) {
			return value ~ /^[A-Za-z0-9][A-Za-z0-9._+@~-]*$/ &&
				index(value, "..") == 0
		}
		function rank(type) {
			if (type == "format") return 1
			if (type == "target") return 2
			if (type == "base") return 3
			if (type == "checksum") return 4
			if (type == "signature") return 5
			if (type == "trust") return 6
			if (type == "repository") return 7
			if (type == "root") return 8
			if (type == "package") return 9
			if (type == "toolchain") return 10
			return 0
		}
		function order(type, current_rank) {
			current_rank = rank(type)
			if (!current_rank || current_rank < last_rank ||
			    (current_rank == last_rank && $0 <= last_line))
				invalid()
			last_rank = current_rank
			last_line = $0
		}
		function blob(kind, name, file, sha, size) {
			print kind, name, file, sha, size > state "/blobs.tsv"
		}
		BEGIN {
			OFS = "\t"
			while ((getline expected < expected_roots) > 0)
				expected_root[expected] = 1
			close(expected_roots)
		}
		{
			if ($0 == "" || index($0, "\r"))
				invalid()
			order($1)
		}
		$1 == "format" {
			if (NF != 2 || $2 != "ajo.inputs.lock/v1" || ++formats != 1)
				invalid()
			next
		}
		$1 == "target" {
			if (NF != 6 || $2 != "digitalocean" || $3 != "alpine" ||
			    $4 != release || $5 != branch || $6 != arch ||
			    ++targets != 1)
				invalid()
			next
		}
		$1 == "base" {
			if (NF != 6 || $2 != base_file ||
			    $3 != release_dir "/" base_file ||
			    $4 != base_sha || $5 != base_size ||
			    $6 != "sha256" || ++bases != 1)
				invalid()
			print $2, $3, $4, $5 > state "/base.tsv"
			blob("base", "minirootfs", $2, $4, $5)
			next
		}
		$1 == "checksum" {
			if (NF != 7 || ($2 != "sha256" && $2 != "sha512") ||
			    $3 != base_file "." $2 ||
			    $4 != release_dir "/" $3 || !is_sha($5) ||
			    !is_size($6) || $7 != "sha256" ||
			    ++checksum[$2] != 1)
				invalid()
			print $2, $3, $4, $5, $6 > state "/checksums.tsv"
			blob("checksum", $2, $3, $5, $6)
			next
		}
		$1 == "signature" {
			if (NF != 6 || $2 != base_file ".asc" ||
			    $3 != release_dir "/" $2 || !is_sha($4) ||
			    !is_size($5) || $6 != "sha256" ||
			    ++signatures != 1)
				invalid()
			print $2, $3, $4, $5 > state "/signature.tsv"
			blob("signature", "minirootfs", $2, $4, $5)
			next
		}
		$1 == "trust" {
			if (NF != 8 || ($2 != "apk" && $2 != "release") ||
			    !is_file($4) || !is_value($5) || !is_sha($6) ||
			    !is_size($7) || $8 != "sha256" || ++trust[$2] != 1)
				invalid()
			if ($2 == "apk" &&
			    ($3 != apk_key_id || $4 != apk_key_file ||
			     $5 != apk_key_url || $6 != apk_key_sha))
				invalid()
			if ($2 == "release" &&
			    ($3 != release_key_fingerprint || $4 != "ncopa.asc" ||
			     $5 != release_key_url || $6 != release_key_sha))
				invalid()
			print $2, $3, $4, $5, $6, $7 > state "/trust.tsv"
			blob("trust", $2, $4, $6, $7)
			next
		}
		$1 == "repository" {
			if (NF != 8 || ($2 != "main" && $2 != "community") ||
			    $3 != mirror "/v" branch "/" $2 "/" arch ||
			    $4 != "APKINDEX.tar.gz" || !is_sha($5) ||
			    !is_size($6) || $7 != apk_key_id ||
			    $8 != "sha256" || ++repository[$2] != 1)
				invalid()
			print $2, $3, $4, $5, $6, $7 > state "/repositories.tsv"
			blob("repository", $2, $4, $5, $6)
			next
		}
		$1 == "root" {
			if (NF != 3 || !is_value($2) || !is_value($3) ||
			    !($2 in expected_root) || ++root[$2] != 1)
				invalid()
			root_version[$2] = $3
			print $2, $3 > state "/roots.tsv"
			next
		}
		$1 == "package" {
			if (NF != 10 || ($2 != "main" && $2 != "community") ||
			    !is_value($3) || !is_value($4) ||
			    ($5 != arch && $5 != "noarch") ||
			    !is_file($6) || $7 !=
			    mirror "/v" branch "/" $2 "/" arch "/" $6 ||
			    !is_sha($8) || !is_size($9) || $10 != "sha256" ||
			    ++package_identity[$3 SUBSEP $4 SUBSEP $5] != 1 ||
			    ++package_name[$3] != 1)
				invalid()
			package_version[$3] = $4
			print $2, $3, $4, $5, $6, $7, $8, $9 \
				> state "/packages.tsv"
			blob("package", $2 ":" $3, $6, $8, $9)
			next
		}
		$1 == "toolchain" {
			if (NF != 6 || $2 != "apk-tools" || !is_value($3) ||
			    $4 != arch || !is_sha($5) || $6 != "sha256" ||
			    ++toolchains != 1)
				invalid()
			toolchain_version = $3
			print $2, $3, $4, $5 > state "/toolchain.tsv"
			next
		}
		{
			invalid()
		}
		END {
			if (formats != 1 || targets != 1 || bases != 1 ||
			    checksum["sha256"] != 1 || checksum["sha512"] != 1 ||
			    signatures != 1 || trust["apk"] != 1 ||
			    trust["release"] != 1 || repository["main"] != 1 ||
			    repository["community"] != 1 || toolchains != 1)
				invalid()
			for (name in expected_root) {
				if (root[name] != 1 ||
				    package_version[name] != root_version[name])
					invalid()
			}
			for (name in root)
				if (!(name in expected_root))
					invalid()
			if (package_version["apk-tools"] != toolchain_version)
				invalid()
			exit bad ? 1 : 0
		}
	' "$lock_file" >"$work_dir/lock-validation.log" 2>&1; then
		die 'inputs lock is invalid'
	fi
}

sha256_file() {
	file_sha=$(sha256sum "$1") ||
		die 'cannot hash an input blob'
	file_sha=${file_sha%% *}
	is_sha256 "$file_sha" ||
		die 'hash command returned an invalid digest'
	printf '%s\n' "$file_sha"
}

file_size() {
	stat -c '%s' "$1" ||
		die 'cannot inspect an input blob'
}

object_path() {
	object_sha=$1
	is_sha256 "$object_sha" ||
		die 'cache object digest is invalid'
	object_prefix=$(printf '%s\n' "$object_sha" | cut -c 1-2)
	printf '%s/objects/sha256/%s/%s\n' \
		"$cache_dir" "$object_prefix" "$object_sha"
}

verify_blob() {
	blob_path=$1
	expected_sha=$2
	expected_size=$3
	[ -f "$blob_path" ] && [ ! -L "$blob_path" ] ||
		die 'required cache object is unavailable'
	[ "$(file_size "$blob_path")" = "$expected_size" ] ||
		die 'cache object size does not match the lock'
	[ "$(sha256_file "$blob_path")" = "$expected_sha" ] ||
		die 'cache object digest does not match the lock'
}

validate_cas_dir() {
	checked_dir=$1
	[ -d "$checked_dir" ] && [ ! -L "$checked_dir" ] ||
		die 'cache object directory is unsafe'
	checked_owner=$(stat -c '%u' "$checked_dir") ||
		die 'cannot inspect cache object directory owner'
	[ "$checked_owner" = "$(id -u)" ] ||
		die 'cache object directory has an unexpected owner'
	checked_mode=$(stat -c '%a' "$checked_dir") ||
		die 'cannot inspect cache object directory permissions'
	checked_other=${checked_mode#"${checked_mode%?}"}
	checked_without_other=${checked_mode%?}
	checked_group=${checked_without_other#"${checked_without_other%?}"}
	case "$checked_group$checked_other" in
		*[2367]*) die 'cache object directory is group/world-writable' ;;
	esac
}

verify_objects() {
	objects_dir=$cache_dir/objects
	sha_dir=$objects_dir/sha256
	validate_cas_dir "$objects_dir"
	validate_cas_dir "$sha_dir"
	verified_objects_dir=$work_dir/objects/sha256
	mkdir -p "$verified_objects_dir" ||
		die 'cannot initialize verified input snapshots'

	tab=$(printf '\t')
	while IFS="$tab" read -r blob_kind blob_name blob_file blob_sha blob_size
	do
		blob_path=$(object_path "$blob_sha")
		blob_bucket=${blob_path%/*}
		validate_cas_dir "$blob_bucket"
		verify_blob "$blob_path" "$blob_sha" "$blob_size"
		blob_mode=$(stat -c '%a' "$blob_path") ||
			die 'cannot inspect cache object permissions'
		case $blob_mode in
			444|0444) ;;
			*) die 'cache object must be read-only' ;;
		esac
		verified_blob=$verified_objects_dir/$blob_sha
		if [ ! -e "$verified_blob" ] && [ ! -L "$verified_blob" ]; then
			cp "$blob_path" "$verified_blob" ||
				die 'cannot snapshot a verified cache object'
			chmod 0400 "$verified_blob" ||
				die 'cannot protect a verified cache object'
		fi
		verify_blob "$verified_blob" "$blob_sha" "$blob_size"
	done < "$work_dir/state/blobs.tsv"
}

write_policy() {
	policy_output=$1
	{
		printf 'format\tajo.inputs.policy/v1\n'
		printf 'alpine_release\t%s\n' "$ALPINE_RELEASE"
		printf 'alpine_mirror\t%s\n' "$ALPINE_MIRROR"
		printf 'alpine_arch\t%s\n' "$ALPINE_ARCH"
		printf 'release_key_url\t%s\n' "$ALPINE_RELEASE_KEY_URL"
		printf 'release_key_fingerprint\t%s\n' \
			"$ALPINE_RELEASE_KEY_FINGERPRINT"
		printf 'release_key_sha256\t%s\n' \
			"$ALPINE_RELEASE_KEY_SHA256"
		printf 'apk_key_file\t%s\n' "$ALPINE_APK_KEY_FILE"
		printf 'apk_key_id\t%s\n' "$ALPINE_APK_KEY_ID"
		printf 'apk_key_url\t%s\n' "$ALPINE_APK_KEY_URL"
		printf 'apk_key_sha256\t%s\n' "$ALPINE_APK_KEY_SHA256"
		printf 'base_sha256\t%s\n' "$ALPINE_BASE_SHA256"
		printf 'base_sha512\t%s\n' "$ALPINE_BASE_SHA512"
		printf 'base_size\t%s\n' "$ALPINE_BASE_SIZE"
		awk '{ print "root\t" $0 }' "$work_dir/expected-roots"
	} > "$policy_output" ||
		die 'cannot write canonical input policy'
}

load_policy() {
	policy_file=$1
	[ -f "$policy_file" ] && [ ! -L "$policy_file" ] ||
		die 'inputs.bundle policy is unavailable'
	policy_values=$work_dir/policy-values
	expected_roots=$work_dir/expected-roots
	: > "$policy_values"
	: > "$expected_roots"
	if ! awk -F '\t' \
		-v values="$policy_values" \
		-v roots_file="$expected_roots" '
		function invalid() {
			bad = 1
		}
		function scalar(name) {
			if (NF != 2 || $1 != name ||
			    $2 !~ /^[[:graph:]]+$/)
				invalid()
			else
				print $2 > values
		}
		{
			if ($0 == "" || index($0, "\r"))
				invalid()
		}
		NR == 1 {
			if (NF != 2 || $1 != "format" ||
			    $2 != "ajo.inputs.policy/v1")
				invalid()
			next
		}
		NR == 2 { scalar("alpine_release"); next }
		NR == 3 { scalar("alpine_mirror"); next }
		NR == 4 { scalar("alpine_arch"); next }
		NR == 5 { scalar("release_key_url"); next }
		NR == 6 { scalar("release_key_fingerprint"); next }
		NR == 7 { scalar("release_key_sha256"); next }
		NR == 8 { scalar("apk_key_file"); next }
		NR == 9 { scalar("apk_key_id"); next }
		NR == 10 { scalar("apk_key_url"); next }
		NR == 11 { scalar("apk_key_sha256"); next }
		NR == 12 { scalar("base_sha256"); next }
		NR == 13 { scalar("base_sha512"); next }
		NR == 14 { scalar("base_size"); next }
		NR >= 15 {
			if (NF != 2 || $1 != "root" ||
			    $2 !~ /^[A-Za-z0-9][A-Za-z0-9._+~-]*$/ ||
			    (root_count && $2 <= previous_root))
				invalid()
			else {
				print $2 > roots_file
				previous_root = $2
				root_count++
			}
			next
		}
		END {
			close(values)
			close(roots_file)
			if (NR < 15 || root_count < 1)
				invalid()
			exit bad ? 1 : 0
		}
	' "$policy_file"; then
		die 'inputs.bundle policy is invalid'
	fi

	policy_field=0
	while IFS= read -r policy_value || [ -n "$policy_value" ]; do
		policy_field=$((policy_field + 1))
		case $policy_field in
			1) ALPINE_RELEASE=$policy_value ;;
			2) ALPINE_MIRROR=$policy_value ;;
			3) ALPINE_ARCH=$policy_value ;;
			4) ALPINE_RELEASE_KEY_URL=$policy_value ;;
			5) ALPINE_RELEASE_KEY_FINGERPRINT=$policy_value ;;
			6) ALPINE_RELEASE_KEY_SHA256=$policy_value ;;
			7) ALPINE_APK_KEY_FILE=$policy_value ;;
			8) ALPINE_APK_KEY_ID=$policy_value ;;
			9) ALPINE_APK_KEY_URL=$policy_value ;;
			10) ALPINE_APK_KEY_SHA256=$policy_value ;;
			11) ALPINE_BASE_SHA256=$policy_value ;;
			12) ALPINE_BASE_SHA512=$policy_value ;;
			13) ALPINE_BASE_SIZE=$policy_value ;;
			*) die 'inputs.bundle policy has unexpected scalar fields' ;;
		esac
	done < "$policy_values"
	[ "$policy_field" -eq 13 ] ||
		die 'inputs.bundle policy is incomplete'

	validate_config
	canonical_policy=$work_dir/canonical-policy.tsv
	write_policy "$canonical_policy"
	cmp -s "$canonical_policy" "$policy_file" ||
		die 'inputs.bundle policy is not canonical'
	policy_digest=$(sha256_file "$policy_file")
}

write_canonical_bundle() {
	canonical_bundle_root=$1
	canonical_bundle_output=$2
	tar --version 2>/dev/null | grep -Fq 'GNU tar' ||
		die 'GNU tar is required for canonical inputs.bundle'
	tar \
		--sort=name \
		--format=gnu \
		--numeric-owner \
		--owner=0 \
		--group=0 \
		--mode='a-w,a+rX' \
		--mtime='@0' \
		-C "$canonical_bundle_root" \
		-cf "$canonical_bundle_output" . ||
		die 'cannot create canonical inputs.bundle'
}

write_bundle() {
	bundle_root=$work_dir/bundle
	bundle_objects=$bundle_root/objects/sha256
	mkdir -p "$bundle_objects" ||
		die 'cannot initialize inputs bundle'
	cp "$lock_file" "$bundle_root/inputs.lock" ||
		die 'cannot add inputs.lock to the bundle'
	chmod 0444 "$bundle_root/inputs.lock" ||
		die 'cannot protect bundled inputs.lock'
	[ "$(sha256_file "$bundle_root/inputs.lock")" = "$lock_digest" ] ||
		die 'bundled inputs.lock differs from its verified snapshot'
	write_policy "$bundle_root/policy.tsv"
	chmod 0444 "$bundle_root/policy.tsv" ||
		die 'cannot protect bundled input policy'
	policy_digest=$(sha256_file "$bundle_root/policy.tsv")

	bundle_object_count=0
	bundle_object_bytes=0
	for verified_blob in "$verified_objects_dir"/*; do
		[ -f "$verified_blob" ] && [ ! -L "$verified_blob" ] ||
			die 'verified input snapshot is invalid'
		bundle_sha=${verified_blob##*/}
		is_sha256 "$bundle_sha" ||
			die 'verified input snapshot name is invalid'
		bundle_bucket=$(printf '%s\n' "$bundle_sha" | cut -c 1-2)
		mkdir -p "$bundle_objects/$bundle_bucket" ||
			die 'cannot initialize inputs bundle bucket'
		cp "$verified_blob" "$bundle_objects/$bundle_bucket/$bundle_sha" ||
			die 'cannot add a verified object to the bundle'
		chmod 0444 "$bundle_objects/$bundle_bucket/$bundle_sha" ||
			die 'cannot protect a bundled input object'
		bundle_blob_bytes=$(stat -c '%s' "$verified_blob") ||
			die 'cannot measure a bundled input object'
		bundle_object_count=$((bundle_object_count + 1))
		bundle_object_bytes=$((bundle_object_bytes + bundle_blob_bytes))
	done
	[ "$bundle_object_count" -gt 0 ] ||
		die 'inputs bundle has no objects'
	[ "$bundle_object_bytes" -le "$BUNDLE_MAX_EXPANDED_BYTES" ] ||
		die 'inputs bundle objects exceed the verification size limit'

	{
		printf 'format\tajo.inputs.bundle/v1\n'
		printf 'inputs_lock_sha256\t%s\n' "$lock_digest"
		printf 'policy_sha256\t%s\n' "$policy_digest"
		printf 'object_count\t%s\n' "$bundle_object_count"
		printf 'object_bytes\t%s\n' "$bundle_object_bytes"
		printf 'result\tpass\n'
	} > "$bundle_root/bundle.tsv"
	chmod 0444 "$bundle_root/bundle.tsv" ||
		die 'cannot protect inputs bundle manifest'
	find "$bundle_root" -type d -exec chmod 0555 {} \; ||
		die 'cannot protect inputs bundle directories'

	bundle_temp=$(mktemp "$bundle_parent/.ajo-inputs-bundle.XXXXXX") ||
		die 'cannot create inputs bundle temporary'
	write_canonical_bundle "$bundle_root" "$bundle_temp"
	bundle_archive_bytes=$(stat -c '%s' "$bundle_temp") ||
		die 'cannot measure canonical inputs.bundle'
	[ "$bundle_archive_bytes" -le "$BUNDLE_MAX_BYTES" ] ||
		die 'canonical inputs.bundle exceeds the verification size limit'
	chmod 0444 "$bundle_temp" ||
		die 'cannot protect inputs.bundle'
	ln "$bundle_temp" "$bundle_output" ||
		die 'cannot publish inputs.bundle create-only'
	bundle_temp_identity=$(stat -c '%d:%i' "$bundle_temp") ||
		die 'cannot identify inputs bundle temporary'
	bundle_output_identity=$(stat -c '%d:%i' "$bundle_output") ||
		die 'cannot identify published inputs bundle'
	[ "$bundle_temp_identity" = "$bundle_output_identity" ] ||
		die 'published inputs bundle identity changed'
	rm -f -- "$bundle_temp" ||
		die 'cannot remove inputs bundle temporary'
	bundle_temp=
}

snapshot_bundle() {
	bundle_source=$bundle_file
	bundle_source_bytes=$(stat -c '%s' "$bundle_source") ||
		die 'cannot measure inputs.bundle'
	case $bundle_source_bytes in
		0|*[!0-9]*) die 'inputs.bundle size is invalid' ;;
	esac
	[ "$bundle_source_bytes" -le "$BUNDLE_MAX_BYTES" ] ||
		die 'inputs.bundle exceeds the verification size limit'

	bundle_snapshot=$work_dir/inputs.bundle
	[ ! -e "$bundle_snapshot" ] && [ ! -L "$bundle_snapshot" ] ||
		die 'private inputs.bundle snapshot already exists'
	if ! timeout -s KILL 15 head \
		-c $((BUNDLE_MAX_BYTES + 1)) "$bundle_source" \
		> "$bundle_snapshot"
	then
		die 'cannot snapshot inputs.bundle'
	fi
	chmod 0400 "$bundle_snapshot" ||
		die 'cannot protect inputs.bundle snapshot'

	bundle_snapshot_bytes=$(stat -c '%s' "$bundle_snapshot") ||
		die 'cannot measure inputs.bundle snapshot'
	[ "$bundle_snapshot_bytes" -le "$BUNDLE_MAX_BYTES" ] ||
		die 'inputs.bundle snapshot exceeds the verification size limit'
	bundle_snapshot_sha256=$(sha256_file "$bundle_snapshot") ||
		die 'cannot hash inputs.bundle snapshot'
	[ "$bundle_snapshot_sha256" = "$expected_bundle_sha256" ] ||
		die 'inputs.bundle does not match its authenticated digest'
	bundle_file=$bundle_snapshot
}

verify_bundle() {
	case $bundle_file in
		/*) ;;
		*) die 'inputs.bundle path must be absolute' ;;
	esac
	[ -f "$bundle_file" ] && [ ! -L "$bundle_file" ] ||
		die 'inputs.bundle is unavailable'
	case $bundle_file in
		*[!A-Za-z0-9_./-]*)
			die 'inputs.bundle path contains unsupported characters'
			;;
	esac
	bundle_file_parent=${bundle_file%/*}
	[ -n "$bundle_file_parent" ] || bundle_file_parent=/
	bundle_file_resolved=$(
		CDPATH='' cd -- "$bundle_file_parent" && pwd -P
	) || die 'cannot resolve inputs.bundle parent'
	bundle_file_leaf=${bundle_file##*/}
	[ "$bundle_file_resolved/$bundle_file_leaf" = "$bundle_file" ] ||
		die 'inputs.bundle path must be canonical'
	bundle_component=$bundle_file_parent
	while [ "$bundle_component" != / ]; do
		[ ! -L "$bundle_component" ] ||
			die 'inputs.bundle path contains a symbolic link'
		bundle_component=${bundle_component%/*}
		[ -n "$bundle_component" ] || bundle_component=/
	done
	snapshot_bundle

	tar --version 2>/dev/null | grep -Fq 'GNU tar' ||
		die 'GNU tar is required to verify inputs.bundle'
	bundle_members=$work_dir/bundle-members.txt
	bundle_verbose=$work_dir/bundle-verbose.txt
	bundle_tar_log=$work_dir/bundle-tar.log
	if ! tar --list --file="$bundle_file" \
		> "$bundle_members" 2> "$bundle_tar_log"
	then
		die_with_log 'cannot list inputs.bundle' "$bundle_tar_log"
	fi
	if ! tar --list --verbose --numeric-owner --file="$bundle_file" \
		> "$bundle_verbose" 2> "$bundle_tar_log"
	then
		die_with_log 'cannot inspect inputs.bundle types' "$bundle_tar_log"
	fi
	[ -s "$bundle_members" ] ||
		die 'inputs.bundle is empty'
	bundle_member_count=$(wc -l < "$bundle_members" |
		awk '{ print $1 }') ||
		die 'cannot count inputs.bundle members'
	case $bundle_member_count in
		0|*[!0-9]*) die 'inputs.bundle member count is invalid' ;;
	esac
	[ "$bundle_member_count" -le "$BUNDLE_MAX_MEMBERS" ] ||
		die 'inputs.bundle contains too many members'
	awk '
		{
			path = $0
			if (path !~ /^\.\// ||
				path ~ /\/\// ||
				path ~ /\/\.\// ||
				path ~ /(^|\/)\.\.($|\/)/ ||
				path ~ /[^A-Za-z0-9._\/-]/)
				invalid = 1
		}
		END { exit invalid ? 1 : 0 }
	' "$bundle_members" ||
		die 'inputs.bundle contains an unsafe member path'
	LC_ALL=C sort "$bundle_members" > "$work_dir/bundle-members.sorted"
	awk '
		previous == $0 { duplicate = 1 }
		{ previous = $0 }
		END { exit duplicate ? 1 : 0 }
	' "$work_dir/bundle-members.sorted" ||
		die 'inputs.bundle contains duplicate members'
	awk -v max_bytes="$BUNDLE_MAX_EXPANDED_BYTES" '
		{
			type = substr($1, 1, 1)
			path = $NF
			size = $3
			if (type != "-" && type != "d")
				invalid = 1
			if (size !~ /^[0-9]+$/)
				invalid = 1
			else if (type == "-")
				total += size
			if (path ~ /\/$/ && type != "d")
				invalid = 1
			if (path !~ /\/$/ && type != "-")
				invalid = 1
		}
		END {
			if (total > max_bytes)
				invalid = 1
			exit invalid ? 1 : 0
		}
	' "$bundle_verbose" ||
		die 'inputs.bundle contains an unsafe member size or type'

	bundle_root=$work_dir/verified-bundle
	mkdir "$bundle_root" ||
		die 'cannot initialize inputs.bundle verification'
	if ! tar \
		--extract \
		--file="$bundle_file" \
		--directory="$bundle_root" \
		--no-same-owner \
		--no-same-permissions \
		> "$bundle_tar_log" 2>&1
	then
		die_with_log 'cannot extract inputs.bundle' "$bundle_tar_log"
	fi
	if [ -n "$(find "$bundle_root" ! -type d ! -type f -print)" ]; then
		die 'inputs.bundle extracted an unsupported filesystem type'
	fi
	find "$bundle_root" -type d -exec chmod 0700 {} \;
	find "$bundle_root" -type f -exec chmod 0444 {} \;
	[ -z "$(find "$bundle_root" -type d ! -perm 0700 -print)" ] &&
		[ -z "$(find "$bundle_root" -type f ! -perm 0444 -print)" ] ||
		die 'cannot normalize extracted inputs.bundle permissions'

	load_policy "$bundle_root/policy.tsv"
	lock_file=$bundle_root/inputs.lock
	snapshot_lock
	validate_lock
	lock_digest=$(sha256_file "$lock_file")

	{
		printf '%s\n' \
			bundle.tsv \
			inputs.lock \
			policy.tsv \
			objects \
			objects/sha256
		awk -F '\t' '
			{
				hash = $4
				print "objects/sha256/" substr(hash, 1, 2)
				print "objects/sha256/" substr(hash, 1, 2) "/" hash
			}
		' "$work_dir/state/blobs.tsv"
	} | LC_ALL=C sort -u > "$work_dir/expected-bundle-paths"
	find "$bundle_root" -mindepth 1 -print \
		> "$work_dir/actual-bundle-paths.raw" ||
		die 'cannot enumerate extracted inputs.bundle'
	: > "$work_dir/actual-bundle-paths.unsorted"
	while IFS= read -r actual_bundle_path ||
		[ -n "$actual_bundle_path" ]
	do
		case $actual_bundle_path in
			"$bundle_root"/*)
				printf '%s\n' \
					"${actual_bundle_path#"$bundle_root"/}" \
					>> "$work_dir/actual-bundle-paths.unsorted"
				;;
			*) die 'extracted inputs.bundle path escaped its root' ;;
		esac
	done < "$work_dir/actual-bundle-paths.raw"
	LC_ALL=C sort "$work_dir/actual-bundle-paths.unsorted" \
		> "$work_dir/actual-bundle-paths"
	cmp -s \
		"$work_dir/expected-bundle-paths" \
		"$work_dir/actual-bundle-paths" ||
		die 'inputs.bundle member inventory does not match inputs.lock'

	bundle_object_count=0
	bundle_object_bytes=0
	for bundle_object in "$bundle_root"/objects/sha256/*/*; do
		[ -f "$bundle_object" ] && [ ! -L "$bundle_object" ] ||
			die 'inputs.bundle object is invalid'
		bundle_blob_bytes=$(stat -c '%s' "$bundle_object") ||
			die 'cannot measure inputs.bundle object'
		bundle_object_count=$((bundle_object_count + 1))
		bundle_object_bytes=$((bundle_object_bytes + bundle_blob_bytes))
	done
	{
		printf 'format\tajo.inputs.bundle/v1\n'
		printf 'inputs_lock_sha256\t%s\n' "$lock_digest"
		printf 'policy_sha256\t%s\n' "$policy_digest"
		printf 'object_count\t%s\n' "$bundle_object_count"
		printf 'object_bytes\t%s\n' "$bundle_object_bytes"
		printf 'result\tpass\n'
	} > "$work_dir/expected-bundle.tsv"
	cmp -s "$work_dir/expected-bundle.tsv" \
		"$bundle_root/bundle.tsv" ||
		die 'inputs.bundle manifest is invalid'

	cache_dir=$bundle_root
	validate_cache_dir
	verify_objects
	canonical_bundle=$work_dir/canonical.inputs.bundle
	[ ! -e "$canonical_bundle" ] && [ ! -L "$canonical_bundle" ] ||
		die 'canonical inputs.bundle output already exists'
	write_canonical_bundle "$bundle_root" "$canonical_bundle"
	cmp -s "$canonical_bundle" "$bundle_file" ||
		die 'inputs.bundle does not use its canonical byte representation'
	verify_release_artifacts
	materialize_locked_root
	[ "$(sha256_file "$lock_file")" = "$lock_digest" ] ||
		die 'bundled inputs.lock changed during verification'
	package_count=$(wc -l < "$work_dir/state/packages.tsv" |
		awk '{ print $1 }')
	log "verified inputs.bundle $lock_digest ($package_count packages)"
}

ensure_cas_dir() {
	cas_dir=$1
	if [ ! -e "$cas_dir" ]; then
		mkdir "$cas_dir" 2>/dev/null || true
	fi
	[ -d "$cas_dir" ] && [ ! -L "$cas_dir" ] ||
		die 'cache object directory is unsafe'
	chmod 0700 "$cas_dir" ||
		die 'cannot protect cache object directory'
	cas_owner=$(stat -c '%u' "$cas_dir") ||
		die 'cannot inspect cache object directory'
	[ "$cas_owner" = "$(id -u)" ] ||
		die 'cache object directory has an unexpected owner'
}

seal_blob() {
	source_blob=$1
	expected_sha=$2
	expected_size=$3
	verify_blob "$source_blob" "$expected_sha" "$expected_size"

	ensure_cas_dir "$cache_dir/objects"
	ensure_cas_dir "$cache_dir/objects/sha256"
	sealed_path=$(object_path "$expected_sha")
	ensure_cas_dir "${sealed_path%/*}"

	if [ -e "$sealed_path" ] || [ -L "$sealed_path" ]; then
		verify_blob "$sealed_path" "$expected_sha" "$expected_size"
		return 0
	fi

	cache_temp=$(mktemp "$cache_dir/.ajo-object.XXXXXX") ||
		die 'cannot create cache object temporary'
	cp "$source_blob" "$cache_temp" ||
		die 'cannot stage cache object'
	chmod 0444 "$cache_temp" ||
		die 'cannot protect cache object'
	verify_blob "$cache_temp" "$expected_sha" "$expected_size"

	if ln "$cache_temp" "$sealed_path" 2>/dev/null; then
		rm -f -- "$cache_temp" ||
			die 'cannot remove cache object temporary'
		cache_temp=
		return 0
	fi

	verify_blob "$sealed_path" "$expected_sha" "$expected_size"
	rm -f -- "$cache_temp" ||
		die 'cannot remove cache object temporary'
	cache_temp=
}

locked_blob_path() {
	lookup_kind=$1
	lookup_name=$2
	lookup_sha=$(awk -F '\t' \
		-v kind="$lookup_kind" -v name="$lookup_name" '
			$1 == kind && $2 == name {
				if (++matches == 1)
					sha = $4
			}
			END {
				if (matches != 1)
					exit 1
				print sha
			}
		' "$work_dir/state/blobs.tsv") ||
		die 'inputs lock has an unresolved blob'
	[ -n "$verified_objects_dir" ] ||
		die 'input objects have not been verified'
	verified_lookup=$verified_objects_dir/$lookup_sha
	[ -f "$verified_lookup" ] && [ ! -L "$verified_lookup" ] ||
		die 'verified input snapshot is unavailable'
	printf '%s\n' "$verified_lookup"
}

sha512_file() {
	file_sha512=$(sha512sum "$1") ||
		die 'cannot calculate SHA-512 for an input blob'
	file_sha512=${file_sha512%% *}
	[ "${#file_sha512}" -eq 128 ] ||
		die 'SHA-512 command returned an invalid digest'
	case $file_sha512 in
		*[!0-9a-f]*) die 'SHA-512 command returned an invalid digest' ;;
	esac
	printf '%s\n' "$file_sha512"
}

verify_published_checksum() {
	checksum_path=$1
	checksum_algorithm=$2
	checksum_expected=$3
	checksum_filename=$4
	awk -v expected="$checksum_expected" -v filename="$checksum_filename" '
		NF == 2 && $1 == expected && $2 == filename {
			matches++
			next
		}
		{
			invalid = 1
		}
		END {
			exit invalid || matches != 1
		}
	' "$checksum_path" ||
		die "published $checksum_algorithm checksum is invalid"
}

verify_release_files() {
	release_base=$1
	release_signature=$2
	release_checksum256=$3
	release_checksum512=$4
	release_key=$5
	release_filename=$6
	[ "$(sha256_file "$release_base")" = "$ALPINE_BASE_SHA256" ] ||
		die 'minirootfs SHA-256 is invalid'
	[ "$(sha512_file "$release_base")" = "$ALPINE_BASE_SHA512" ] ||
		die 'minirootfs SHA-512 is invalid'
	[ "$(file_size "$release_base")" = "$ALPINE_BASE_SIZE" ] ||
		die 'minirootfs size is invalid'
	verify_published_checksum "$release_checksum256" sha256 \
		"$ALPINE_BASE_SHA256" "$release_filename"
	verify_published_checksum "$release_checksum512" sha512 \
		"$ALPINE_BASE_SHA512" "$release_filename"

	gpg_home=$(mktemp -d "$work_dir/gnupg.XXXXXX") ||
		die 'cannot create GPG work directory'
	chmod 0700 "$gpg_home"
	if ! gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--with-colons --import-options show-only --import "$release_key" \
		>"$work_dir/release-key.txt" 2>"$work_dir/gpg.log"; then
		die 'cannot inspect Alpine release key'
	fi
	release_fingerprint=$(awk -F ':' '
		$1 == "pub" { pubs++ }
		$1 == "fpr" && !fingerprint { fingerprint = $10 }
		END {
			if (pubs != 1 || !fingerprint)
				exit 1
			print fingerprint
		}
	' "$work_dir/release-key.txt") ||
		die 'Alpine release key structure is invalid'
	[ "$release_fingerprint" = "$ALPINE_RELEASE_KEY_FINGERPRINT" ] ||
		die 'Alpine release key fingerprint is invalid'

	gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--import "$release_key" >>"$work_dir/gpg.log" 2>&1 ||
		die 'cannot import Alpine release key'
	if ! gpg --no-options --no-autostart --batch --homedir "$gpg_home" \
		--status-fd 1 --verify "$release_signature" "$release_base" \
		>"$work_dir/signature.status" 2>>"$work_dir/gpg.log"; then
		die 'Alpine minirootfs signature is invalid'
	fi
	grep -Fq \
		"[GNUPG:] VALIDSIG $ALPINE_RELEASE_KEY_FINGERPRINT " \
		"$work_dir/signature.status" ||
		die 'Alpine minirootfs signature has an unexpected signer'
}

verify_release_artifacts() {
	release_base=$(locked_blob_path base minirootfs)
	release_signature=$(locked_blob_path signature minirootfs)
	release_checksum256=$(locked_blob_path checksum sha256)
	release_checksum512=$(locked_blob_path checksum sha512)
	release_key=$(locked_blob_path trust release)
	verify_release_files \
		"$release_base" \
		"$release_signature" \
		"$release_checksum256" \
		"$release_checksum512" \
		"$release_key" \
		"$base_file"
}

extract_base_file() {
	release_base=$1
	extract_root=$2
	tar -tzf "$release_base" > "$work_dir/archive.list" ||
		die 'cannot inspect Alpine minirootfs'
	awk -F '/' '
		substr($0, 1, 1) == "/" { invalid = 1 }
		{
			for (component = 1; component <= NF; component++)
				if ($component == "..")
					invalid = 1
		}
		END { exit invalid }
	' "$work_dir/archive.list" ||
		die 'Alpine minirootfs contains an unsafe path'
	mkdir "$extract_root"
	tar -xzf "$release_base" -C "$extract_root" ||
		die 'cannot extract Alpine minirootfs'
	[ -x "$extract_root/sbin/apk" ] &&
		[ ! -L "$extract_root/sbin/apk" ] ||
		die 'signed minirootfs does not contain apk'
}

extract_verified_base() {
	extract_root=$1
	release_base=$(locked_blob_path base minirootfs)
	extract_base_file "$release_base" "$extract_root"
}

prepare_locked_repositories() {
	materialized_bootstrap=$1
	materialized_target=$2
	inputs_root=$materialized_bootstrap/var/lib/ajo-inputs
	mkdir -p \
		"$inputs_root/keys" \
		"$inputs_root/main/$ALPINE_ARCH" \
		"$inputs_root/community/$ALPINE_ARCH"

	apk_key_blob=$(locked_blob_path trust apk)
	cp "$apk_key_blob" "$inputs_root/keys/$ALPINE_APK_KEY_FILE" ||
		die 'cannot materialize Alpine APK key'
	chmod 0444 "$inputs_root/keys/$ALPINE_APK_KEY_FILE"
	mkdir -p "$materialized_target/etc/apk/keys"
	for existing_key in "$materialized_target/etc/apk/keys"/*; do
		[ -e "$existing_key" ] || continue
		[ -f "$existing_key" ] && [ ! -L "$existing_key" ] ||
			die 'materialized root contains an unsafe APK key entry'
		rm -f -- "$existing_key" ||
			die 'cannot narrow the materialized APK trust set'
	done
	cp "$apk_key_blob" \
		"$materialized_target/etc/apk/keys/$ALPINE_APK_KEY_FILE" ||
		die 'cannot prepare APK key for package triggers'
	chmod 0444 \
		"$materialized_target/etc/apk/keys/$ALPINE_APK_KEY_FILE"

	tab=$(printf '\t')
	while IFS="$tab" read -r repository_name repository_url \
		repository_file repository_sha repository_size repository_key
	do
		: "$repository_url" "$repository_sha" \
			"$repository_size" "$repository_key"
		repository_blob=$(locked_blob_path repository "$repository_name")
		cp "$repository_blob" \
			"$inputs_root/$repository_name/$ALPINE_ARCH/$repository_file" ||
			die 'cannot materialize APK index'
		chmod 0444 \
			"$inputs_root/$repository_name/$ALPINE_ARCH/$repository_file"
	done < "$work_dir/state/repositories.tsv"

	while IFS="$tab" read -r package_repo package_name package_version \
		package_arch package_file package_url package_sha package_size
	do
		package_blob=$(locked_blob_path package "$package_repo:$package_name")
		cp "$package_blob" \
			"$inputs_root/$package_repo/$ALPINE_ARCH/$package_file" ||
			die 'cannot materialize Alpine package'
		chmod 0444 \
			"$inputs_root/$package_repo/$ALPINE_ARCH/$package_file"
	done < "$work_dir/state/packages.tsv"

	printf '%s\n' \
		"file://$inputs_root/main" \
		"file://$inputs_root/community" \
		> "$inputs_root/repositories"
	chmod 0444 "$inputs_root/repositories"
}

verify_apk_signatures() {
	materialized_bootstrap=$1
	: > "$work_dir/apk-verify.log"
	for repository_name in main community; do
		chroot "$materialized_bootstrap" /sbin/apk \
			--keys-dir /var/lib/ajo-inputs/keys \
			--no-logfile verify \
			"/var/lib/ajo-inputs/$repository_name/$ALPINE_ARCH/APKINDEX.tar.gz" \
			>>"$work_dir/apk-verify.log" 2>&1 ||
			die 'APK index signature is invalid'
	done

	tab=$(printf '\t')
	while IFS="$tab" read -r package_repo package_name package_version \
		package_arch package_file package_url package_sha package_size
	do
		chroot "$materialized_bootstrap" /sbin/apk \
			--keys-dir /var/lib/ajo-inputs/keys \
			--no-logfile verify \
			"/var/lib/ajo-inputs/$package_repo/$ALPINE_ARCH/$package_file" \
			>>"$work_dir/apk-verify.log" 2>&1 ||
			die 'Alpine package signature is invalid'
	done < "$work_dir/state/packages.tsv"
}

validate_toolchain() {
	materialized_root=$1
	tab=$(printf '\t')
	IFS="$tab" read -r toolchain_name toolchain_version toolchain_arch \
		toolchain_sha < "$work_dir/state/toolchain.tsv"
	[ "$toolchain_name" = apk-tools ] &&
		[ "$toolchain_arch" = "$ALPINE_ARCH" ] ||
		die 'locked APK toolchain is invalid'
	[ "$(sha256_file "$materialized_root/sbin/apk")" = "$toolchain_sha" ] ||
		die 'APK binary does not match the lock'
	actual_apk_version=$(chroot "$materialized_root" /sbin/apk --version |
		awk 'NR == 1 { sub(/,$/, "", $2); print $2 }') ||
		die 'cannot inspect APK version'
	[ "$actual_apk_version" = "$toolchain_version" ] ||
		die 'APK version does not match the lock'
	case $actual_apk_version in
		3.*) ;;
		*) die 'locked root does not use apk-tools v3' ;;
	esac
}

validate_installed_inventory() {
	materialized_root=$1
	installed_unsorted=$work_dir/installed.unsorted.tsv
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
	' "$materialized_root/lib/apk/db/installed" > "$installed_unsorted"
	then
		die 'cannot inspect installed APK inventory'
	fi
	LC_ALL=C sort "$installed_unsorted" > "$work_dir/installed.tsv" ||
		die 'cannot sort installed APK inventory'
	awk -F '\t' -v arch="$ALPINE_ARCH" '
		BEGIN { OFS = "\t" }
		{
			installed_arch = $4 == "noarch" ? arch : $4
			print $2, $3, installed_arch
		}
	' \
		"$work_dir/state/packages.tsv" |
		LC_ALL=C sort > "$work_dir/locked-inventory.tsv"
	cmp -s "$work_dir/locked-inventory.tsv" "$work_dir/installed.tsv" ||
		die 'installed APK inventory does not match the lock'
}

narrow_materialized_apk_trust() {
	materialized_root=$1
	materialized_keys=$materialized_root/etc/apk/keys
	[ -d "$materialized_keys" ] && [ ! -L "$materialized_keys" ] ||
		die 'materialized APK trust directory is invalid'
	for materialized_key in "$materialized_keys"/*; do
		[ -e "$materialized_key" ] || continue
		[ -f "$materialized_key" ] && [ ! -L "$materialized_key" ] ||
			die 'materialized APK trust entry is invalid'
		[ "$materialized_key" = \
			"$materialized_keys/$ALPINE_APK_KEY_FILE" ] &&
			continue
		rm -f -- "$materialized_key" ||
			die 'cannot narrow the materialized APK trust set'
	done
}

validate_materialized_root() {
	materialized_root=$1
	[ "$(cat "$materialized_root/etc/alpine-release")" = \
		"$ALPINE_RELEASE" ] ||
		die 'materialized Alpine release is invalid'
	grep -Fqx "VERSION_ID=$ALPINE_RELEASE" \
		"$materialized_root/etc/os-release" ||
		die 'materialized os-release is invalid'
	grep -Eq '^nginx:[^:]*:[0-9]+:[0-9]+:' \
		"$materialized_root/etc/passwd" ||
		die 'nginx package script did not create its account'
	[ -f "$materialized_root/boot/initramfs-virt" ] ||
		die 'linux package trigger did not create initramfs'
	for materialized_service in mdev syslog; do
		[ -f "$materialized_root/etc/init.d/$materialized_service" ] &&
			[ -x "$materialized_root/etc/init.d/$materialized_service" ] ||
			die "materialized $materialized_service service is unavailable"
	done
	chroot "$materialized_root" /bin/busybox --list |
		grep -Fqx flock ||
		die 'materialized BusyBox does not provide flock'
	materialized_keys=$materialized_root/etc/apk/keys
	[ -d "$materialized_keys" ] && [ ! -L "$materialized_keys" ] ||
		die 'materialized APK trust directory is invalid'
	materialized_key_count=0
	for materialized_key in "$materialized_keys"/*; do
		[ -e "$materialized_key" ] ||
			die 'materialized APK trust set is empty'
		[ -f "$materialized_key" ] && [ ! -L "$materialized_key" ] ||
			die 'materialized APK trust entry is invalid'
		[ "$materialized_key" = \
			"$materialized_keys/$ALPINE_APK_KEY_FILE" ] ||
			die 'materialized APK trust set contains an unexpected key'
		[ "$(sha256_file "$materialized_key")" = \
			"$ALPINE_APK_KEY_SHA256" ] ||
			die 'materialized APK trust key is invalid'
		materialized_key_count=$((materialized_key_count + 1))
	done
	[ "$materialized_key_count" -eq 1 ] ||
		die 'materialized APK trust set is invalid'
	validate_toolchain "$materialized_root"
	validate_installed_inventory "$materialized_root"
}

materialize_locked_root() {
	[ "$(id -u)" -eq 0 ] ||
		die 'root privileges are required to materialize Alpine inputs'
	materialized_bootstrap=$work_dir/materialized-bootstrap
	extract_verified_base "$materialized_bootstrap"
	validate_toolchain "$materialized_bootstrap"
	if [ "$#" -eq 0 ]; then
		materialized_target=$materialized_bootstrap/var/lib/ajo-target
		mkdir "$materialized_target"
	elif [ "$#" -eq 1 ]; then
		materialized_target=$1
		verify_materialization_root_identity
	else
		die 'invalid materialization target'
	fi
	prepare_locked_repositories \
		"$materialized_bootstrap" \
		"$materialized_target"
	verify_apk_signatures "$materialized_bootstrap"
	bootstrap_loader=$materialized_bootstrap/lib/ld-musl-x86_64.so.1
	[ -x "$bootstrap_loader" ] ||
		die 'signed minirootfs does not contain the musl loader'

	root_constraints=
	tab=$(printf '\t')
	while IFS="$tab" read -r root_name root_version; do
		root_constraints="$root_constraints $root_name=$root_version"
	done < "$work_dir/state/roots.tsv"
	[ -n "$root_constraints" ] ||
		die 'locked package root set is empty'
	# Root names and versions were parsed from the canonical lock grammar.
	# shellcheck disable=SC2086
	if ! "$bootstrap_loader" \
		--library-path \
		"$materialized_bootstrap/lib:$materialized_bootstrap/usr/lib" \
		"$materialized_bootstrap/sbin/apk" \
		--arch "$ALPINE_ARCH" \
		--keys-dir "$inputs_root/keys" \
		--no-cache \
		--no-logfile \
		--no-network \
		--repositories-file "$inputs_root/repositories" \
		--root "$materialized_target" \
		add --initdb $root_constraints \
		>"$work_dir/apk-install.log" 2>&1; then
		die_with_log \
			'cannot materialize locked Alpine packages' \
			"$work_dir/apk-install.log"
	fi
	narrow_materialized_apk_trust "$materialized_target"
	validate_materialized_root "$materialized_target"
	[ "$#" -eq 0 ] || verify_materialization_root_identity
}

download_blob() {
	download_url=$1
	download_path=$2
	case $download_url in
		https://*) ;;
		*) die 'refusing a non-HTTPS input URL' ;;
	esac
	[ ! -e "$download_path" ] && [ ! -L "$download_path" ] ||
		die 'download destination already exists'
	if ! wget \
		--https-only \
		--max-redirect=0 \
		--no-proxy \
		--tries=1 \
		--timeout=30 \
		--quiet \
		--output-document="$download_path" \
		"$download_url"; then
		die 'cannot download an Alpine input'
	fi
	[ -f "$download_path" ] && [ ! -L "$download_path" ] &&
		[ -s "$download_path" ] ||
		die 'downloaded Alpine input is invalid'
}

stage_release_inputs() {
	release_stage=$work_dir/staging/release
	key_stage=$work_dir/staging/keys
	mkdir "$release_stage" "$key_stage"
	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	release_dir=$ALPINE_MIRROR/v$ALPINE_BRANCH/releases/$ALPINE_ARCH

	download_blob "$release_dir/$base_file" "$release_stage/$base_file"
	download_blob "$release_dir/$base_file.sha256" \
		"$release_stage/$base_file.sha256"
	download_blob "$release_dir/$base_file.sha512" \
		"$release_stage/$base_file.sha512"
	download_blob "$release_dir/$base_file.asc" \
		"$release_stage/$base_file.asc"
	download_blob "$ALPINE_RELEASE_KEY_URL" "$key_stage/ncopa.asc"
	download_blob "$ALPINE_APK_KEY_URL" \
		"$key_stage/$ALPINE_APK_KEY_FILE"

	[ "$(sha256_file "$key_stage/ncopa.asc")" = \
		"$ALPINE_RELEASE_KEY_SHA256" ] ||
		die 'downloaded Alpine release key is not the reviewed key'
	[ "$(sha256_file "$key_stage/$ALPINE_APK_KEY_FILE")" = \
		"$ALPINE_APK_KEY_SHA256" ] ||
		die 'downloaded Alpine APK key is not the reviewed key'
	verify_release_files \
		"$release_stage/$base_file" \
		"$release_stage/$base_file.asc" \
		"$release_stage/$base_file.sha256" \
		"$release_stage/$base_file.sha512" \
		"$key_stage/ncopa.asc" \
		"$base_file"

	bootstrap_root=$work_dir/bootstrap
	extract_base_file "$release_stage/$base_file" "$bootstrap_root"
	[ -f /etc/resolv.conf ] ||
		die 'builder DNS configuration is unavailable'
	cat /etc/resolv.conf > "$bootstrap_root/etc/resolv.conf" ||
		die 'cannot prepare bootstrap DNS configuration'
	embedded_apk_key=$bootstrap_root/etc/apk/keys/$ALPINE_APK_KEY_FILE
	[ -f "$embedded_apk_key" ] && [ ! -L "$embedded_apk_key" ] ||
		die 'signed minirootfs does not contain the reviewed APK key'
	cmp -s "$embedded_apk_key" "$key_stage/$ALPINE_APK_KEY_FILE" ||
		die 'signed minirootfs APK key differs from reviewed provenance'
}

initialize_solver_root() {
	solver_path=$1
	mkdir -p "$bootstrap_root$solver_path"
	if ! chroot "$bootstrap_root" /sbin/apk \
		--root "$solver_path" \
		--no-logfile \
		--no-network \
		add --initdb >>"$work_dir/apk-lock.log" 2>&1; then
		die_with_log \
			'cannot initialize APK resolver root' \
			"$work_dir/apk-lock.log"
	fi
}

stage_repository_index() {
	repository_name=$1
	lock_stage=/var/lib/ajo-lock
	repository_cache=$lock_stage/cache-$repository_name
	repository_solver=$lock_stage/solver-$repository_name
	repository_list=$lock_stage/repositories-$repository_name
	repository_url=$ALPINE_MIRROR/v$ALPINE_BRANCH/$repository_name
	mkdir -p \
		"$bootstrap_root$repository_cache" \
		"$work_dir/staging/repositories/$repository_name"
	printf '%s\n' "$repository_url" \
		> "$bootstrap_root$repository_list"
	initialize_solver_root "$repository_solver"

	if ! chroot "$bootstrap_root" /sbin/apk \
		--arch "$ALPINE_ARCH" \
		--cache-dir "$repository_cache" \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile \
		--network \
		--repositories-file "$repository_list" \
		--root "$repository_solver" \
		update >>"$work_dir/apk-lock.log" 2>&1; then
		die_with_log \
			"cannot capture $repository_name APK index" \
			"$work_dir/apk-lock.log"
	fi

	repository_index=
	for index_candidate in \
		"$bootstrap_root$repository_cache"/APKINDEX.*.tar.gz
	do
		[ -f "$index_candidate" ] || continue
		[ -z "$repository_index" ] ||
			die 'APK resolver produced multiple repository indexes'
		repository_index=$index_candidate
	done
	[ -n "$repository_index" ] ||
		die 'APK resolver did not produce a repository index'
	cp "$repository_index" \
		"$work_dir/staging/repositories/$repository_name/APKINDEX.tar.gz" ||
		die 'cannot stage APK index'
	chmod 0444 \
		"$work_dir/staging/repositories/$repository_name/APKINDEX.tar.gz"
	chroot "$bootstrap_root" /sbin/apk \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile verify \
		"$repository_cache/${repository_index##*/}" \
		>>"$work_dir/apk-lock.log" 2>&1 ||
		die "$repository_name APK index signature is invalid"
}

parse_package_info() {
	package_path=$1
	package_info=$work_dir/package.PKGINFO
	tar -xOzf "$package_path" .PKGINFO \
		>"$package_info" 2>"$work_dir/package-tar.log" ||
		die 'cannot inspect downloaded Alpine package'
	awk '
		/^pkgname = / {
			if (++names == 1)
				name = substr($0, 11)
		}
		/^pkgver = / {
			if (++versions == 1)
				version = substr($0, 10)
		}
		/^arch = / {
			if (++arches == 1)
				arch = substr($0, 8)
		}
		END {
			if (names != 1 || versions != 1 || arches != 1 ||
			    name !~ /^[[:graph:]]+$/ ||
			    version !~ /^[[:graph:]]+$/ ||
			    (arch != "x86_64" && arch != "noarch"))
				exit 1
			printf "%s\t%s\t%s\n", name, version, arch
		}
	' "$package_info" ||
		die 'downloaded Alpine package metadata is invalid'
}

stage_packages() {
	lock_stage=/var/lib/ajo-lock
	combined_cache=$lock_stage/cache-combined
	fetch_solver=$lock_stage/solver-fetch
	remote_repositories=$lock_stage/repositories
	package_output=$lock_stage/packages
	mkdir -p \
		"$bootstrap_root$combined_cache" \
		"$bootstrap_root$package_output" \
		"$work_dir/staging/packages"

	for repository_name in main community; do
		repository_cache=$bootstrap_root$lock_stage/cache-$repository_name
		for index_candidate in "$repository_cache"/APKINDEX.*.tar.gz; do
			[ -f "$index_candidate" ] || continue
			index_name=${index_candidate##*/}
			[ ! -e "$bootstrap_root$combined_cache/$index_name" ] ||
				die 'repository index cache identity collided'
			cp "$index_candidate" \
				"$bootstrap_root$combined_cache/$index_name" ||
				die 'cannot combine repository indexes'
		done
	done
	printf '%s\n' \
		"$ALPINE_MIRROR/v$ALPINE_BRANCH/main" \
		"$ALPINE_MIRROR/v$ALPINE_BRANCH/community" \
		> "$bootstrap_root$remote_repositories"
	initialize_solver_root "$fetch_solver"

	root_arguments=
	while IFS= read -r requested_root; do
		root_arguments="$root_arguments $requested_root"
	done < "$work_dir/expected-roots"
	[ -n "$root_arguments" ] ||
		die 'package root set is empty'
	# Root names are fixed in inputs.conf and validated after lock generation.
	# shellcheck disable=SC2086
	if ! chroot "$bootstrap_root" /sbin/apk \
		--arch "$ALPINE_ARCH" \
		--cache-dir "$combined_cache" \
		--keys-dir /var/lib/ajo-lock/keys \
		--no-logfile \
		--network \
		--repositories-file "$remote_repositories" \
		--root "$fetch_solver" \
		fetch --from repositories --recursive \
		--output "$package_output" --url \
		$root_arguments >"$work_dir/package-urls.txt" \
		2>>"$work_dir/apk-lock.log"; then
		die_with_log \
			'cannot fetch the Alpine package closure' \
			"$work_dir/apk-lock.log"
	fi
	[ -s "$work_dir/package-urls.txt" ] ||
		die 'APK resolver produced an empty package closure'

	main_prefix=$ALPINE_MIRROR/v$ALPINE_BRANCH/main/$ALPINE_ARCH/
	community_prefix=$ALPINE_MIRROR/v$ALPINE_BRANCH/community/$ALPINE_ARCH/
	awk -v main="$main_prefix" -v community="$community_prefix" '
		BEGIN { OFS = "\t" }
		{
			if (index($0, main) == 1) {
				repository = "main"
				filename = substr($0, length(main) + 1)
			} else if (index($0, community) == 1) {
				repository = "community"
				filename = substr($0, length(community) + 1)
			} else {
				invalid = 1
				next
			}
			if (filename !~ /^[A-Za-z0-9][A-Za-z0-9._+@~-]*[.]apk$/ ||
			    index(filename, "..") || seen[filename]++)
				invalid = 1
			else
				print repository, filename, $0
		}
		END { exit invalid }
	' "$work_dir/package-urls.txt" |
		LC_ALL=C sort > "$work_dir/package-plan.tsv" ||
		die 'APK resolver returned an invalid package URL'

	: > "$work_dir/staged-packages.tsv"
	tab=$(printf '\t')
	package_plan_count=0
	while IFS="$tab" read -r package_repo package_file package_url; do
		package_plan_count=$((package_plan_count + 1))
		package_path=$bootstrap_root$package_output/$package_file
		[ -f "$package_path" ] && [ ! -L "$package_path" ] ||
			die 'APK resolver did not download a planned package'
		package_metadata=$(parse_package_info "$package_path")
		package_name=$(printf '%s\n' "$package_metadata" |
			awk -F '\t' '{ print $1 }')
		package_version=$(printf '%s\n' "$package_metadata" |
			awk -F '\t' '{ print $2 }')
		package_payload_arch=$(printf '%s\n' "$package_metadata" |
			awk -F '\t' '{ print $3 }')
		case $package_payload_arch in
			x86_64|noarch) ;;
			*) die 'downloaded Alpine package architecture is invalid' ;;
		esac
		package_sha=$(sha256_file "$package_path")
		package_size=$(file_size "$package_path")
		chroot "$bootstrap_root" /sbin/apk \
			--keys-dir /var/lib/ajo-lock/keys \
			--no-logfile verify \
			"$package_output/$package_file" \
			>>"$work_dir/apk-lock.log" 2>&1 ||
			die 'downloaded Alpine package signature is invalid'
		cp "$package_path" "$work_dir/staging/packages/$package_file" ||
			die 'cannot stage Alpine package'
		chmod 0444 "$work_dir/staging/packages/$package_file"
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$package_repo" \
			"$package_name" \
			"$package_version" \
			"$package_payload_arch" \
			"$package_file" \
			"$package_url" \
			"$package_sha" \
			"$package_size" \
			>> "$work_dir/staged-packages.tsv"
	done < "$work_dir/package-plan.tsv"
	[ "$package_plan_count" -gt 0 ] ||
		die 'APK resolver produced no package plan'

	downloaded_count=0
	for package_path in "$bootstrap_root$package_output"/*; do
		[ -e "$package_path" ] || continue
		[ -f "$package_path" ] && [ ! -L "$package_path" ] ||
			die 'APK resolver created an unexpected output'
		case $package_path in
			*.apk) ;;
			*) die 'APK resolver created a non-package output' ;;
		esac
		downloaded_count=$((downloaded_count + 1))
	done
	[ "$downloaded_count" -eq "$package_plan_count" ] ||
		die 'APK resolver package count differs from its URL plan'

	LC_ALL=C sort -t "$tab" -k 1,1 -k 2,2 \
		"$work_dir/staged-packages.tsv" \
		> "$work_dir/packages.tsv"
	awk -F '\t' '
		++names[$2] != 1 { invalid = 1 }
		END { exit invalid }
	' "$work_dir/packages.tsv" ||
		die 'APK resolver selected multiple versions of a package'
}

derive_locked_roots() {
	awk -F '\t' '
		BEGIN { OFS = "\t" }
		FILENAME == ARGV[1] {
			version[$2] = $3
			next
		}
		{
			if (!($1 in version)) {
				invalid = 1
				next
			}
			print $1, version[$1]
		}
		END { exit invalid }
	' "$work_dir/packages.tsv" "$work_dir/expected-roots" \
		> "$work_dir/roots.tsv" ||
		die 'APK closure does not contain every requested root'
}

write_candidate_lock() {
	candidate_lock=$work_dir/inputs.lock
	release_stage=$work_dir/staging/release
	key_stage=$work_dir/staging/keys
	tab=$(printf '\t')
	base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
	release_dir=$ALPINE_MIRROR/v$ALPINE_BRANCH/releases/$ALPINE_ARCH

	base_signature_sha=$(sha256_file "$release_stage/$base_file.asc")
	base_signature_size=$(file_size "$release_stage/$base_file.asc")
	checksum256_sha=$(sha256_file "$release_stage/$base_file.sha256")
	checksum256_size=$(file_size "$release_stage/$base_file.sha256")
	checksum512_sha=$(sha256_file "$release_stage/$base_file.sha512")
	checksum512_size=$(file_size "$release_stage/$base_file.sha512")
	release_key_size=$(file_size "$key_stage/ncopa.asc")
	apk_key_size=$(file_size "$key_stage/$ALPINE_APK_KEY_FILE")

	bootstrap_version=$(chroot "$bootstrap_root" /sbin/apk --version |
		awk 'NR == 1 { sub(/,$/, "", $2); print $2 }') ||
		die 'cannot inspect bootstrap apk-tools'
	case $bootstrap_version in
		3.*) ;;
		*) die 'signed bootstrap does not use apk-tools v3' ;;
	esac
	bootstrap_sha=$(sha256_file "$bootstrap_root/sbin/apk")
	locked_apk_version=$(awk -F '\t' '$2 == "apk-tools" { print $3 }' \
		"$work_dir/packages.tsv")
	[ "$locked_apk_version" = "$bootstrap_version" ] ||
		die 'repository apk-tools differs from the signed bootstrap'

	{
		printf 'format\tajo.inputs.lock/v1\n'
		printf 'target\tdigitalocean\talpine\t%s\t%s\t%s\n' \
			"$ALPINE_RELEASE" "$ALPINE_BRANCH" "$ALPINE_ARCH"
		printf 'base\t%s\t%s\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$ALPINE_BASE_SHA256" \
			"$ALPINE_BASE_SIZE"
		printf 'checksum\tsha256\t%s.sha256\t%s.sha256\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$checksum256_sha" \
			"$checksum256_size"
		printf 'checksum\tsha512\t%s.sha512\t%s.sha512\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$checksum512_sha" \
			"$checksum512_size"
		printf 'signature\t%s.asc\t%s.asc\t%s\t%s\tsha256\n' \
			"$base_file" \
			"$release_dir/$base_file" \
			"$base_signature_sha" \
			"$base_signature_size"
		printf 'trust\tapk\t%s\t%s\t%s\t%s\t%s\tsha256\n' \
			"$ALPINE_APK_KEY_ID" \
			"$ALPINE_APK_KEY_FILE" \
			"$ALPINE_APK_KEY_URL" \
			"$ALPINE_APK_KEY_SHA256" \
			"$apk_key_size"
		printf 'trust\trelease\t%s\tncopa.asc\t%s\t%s\t%s\tsha256\n' \
			"$ALPINE_RELEASE_KEY_FINGERPRINT" \
			"$ALPINE_RELEASE_KEY_URL" \
			"$ALPINE_RELEASE_KEY_SHA256" \
			"$release_key_size"
		for repository_name in community main; do
			repository_path=$work_dir/staging/repositories/$repository_name/APKINDEX.tar.gz
			printf 'repository\t%s\t%s\tAPKINDEX.tar.gz\t%s\t%s\t%s\tsha256\n' \
				"$repository_name" \
				"$ALPINE_MIRROR/v$ALPINE_BRANCH/$repository_name/$ALPINE_ARCH" \
				"$(sha256_file "$repository_path")" \
				"$(file_size "$repository_path")" \
				"$ALPINE_APK_KEY_ID"
		done
		while IFS="$tab" read -r root_name root_version; do
			printf 'root\t%s\t%s\n' "$root_name" "$root_version"
		done < "$work_dir/roots.tsv"
		while IFS="$tab" read -r package_repo package_name package_version \
			package_arch package_file package_url package_sha package_size
		do
			printf 'package\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tsha256\n' \
				"$package_repo" \
				"$package_name" \
				"$package_version" \
				"$package_arch" \
				"$package_file" \
				"$package_url" \
				"$package_sha" \
				"$package_size"
		done < "$work_dir/packages.tsv"
		printf 'toolchain\tapk-tools\t%s\t%s\t%s\tsha256\n' \
			"$bootstrap_version" "$ALPINE_ARCH" "$bootstrap_sha"
	} > "$candidate_lock"
}

seal_candidate_blobs() {
	tab=$(printf '\t')
	while IFS="$tab" read -r blob_kind blob_name blob_file blob_sha blob_size
	do
		case $blob_kind:$blob_name in
			base:minirootfs)
				blob_source=$work_dir/staging/release/$blob_file
				;;
			checksum:*)
				blob_source=$work_dir/staging/release/$blob_file
				;;
			signature:minirootfs)
				blob_source=$work_dir/staging/release/$blob_file
				;;
			trust:apk)
				blob_source=$work_dir/staging/keys/$blob_file
				;;
			trust:release)
				blob_source=$work_dir/staging/keys/$blob_file
				;;
			repository:*)
				blob_source=$work_dir/staging/repositories/$blob_name/$blob_file
				;;
			package:*)
				blob_source=$work_dir/staging/packages/$blob_file
				;;
			*) die 'candidate lock contains an unknown blob' ;;
		esac
		seal_blob "$blob_source" "$blob_sha" "$blob_size"
	done < "$work_dir/state/blobs.tsv"
}

publish_lock() {
	lock_parent=${lock_file%/*}
	lock_name=${lock_file##*/}
	[ -n "$lock_parent" ] && [ -n "$lock_name" ] ||
		die 'inputs lock destination is invalid'
	[ -d "$lock_parent" ] && [ ! -L "$lock_parent" ] ||
		die 'inputs lock parent is unavailable'
	[ ! -L "$lock_file" ] ||
		die 'inputs lock destination must not be a symbolic link'
	if [ -e "$lock_file" ]; then
		[ -f "$lock_file" ] ||
			die 'inputs lock destination is not a regular file'
		if cmp -s "$candidate_lock" "$lock_file"; then
			return 0
		fi
	fi

	lock_temp=$(mktemp "$lock_parent/.inputs.lock.XXXXXX") ||
		die 'cannot create inputs lock temporary'
	cp "$candidate_lock" "$lock_temp" ||
		die 'cannot stage inputs lock'
	chmod 0644 "$lock_temp" ||
		die 'cannot protect inputs lock'
	mv -f "$lock_temp" "$lock_file" ||
		die 'cannot publish inputs lock'
	lock_temp=
}

lock_inputs() {
	[ "$(id -u)" -eq 0 ] ||
		die 'root privileges are required to lock Alpine inputs'
	: > "$work_dir/apk-lock.log"
	stage_release_inputs
	mkdir -p "$bootstrap_root/var/lib/ajo-lock/keys"
	cp "$work_dir/staging/keys/$ALPINE_APK_KEY_FILE" \
		"$bootstrap_root/var/lib/ajo-lock/keys/$ALPINE_APK_KEY_FILE" ||
		die 'cannot prepare APK trust root'
	chmod 0444 \
		"$bootstrap_root/var/lib/ajo-lock/keys/$ALPINE_APK_KEY_FILE"
	mkdir -p "$work_dir/staging/repositories"
	stage_repository_index main
	stage_repository_index community
	stage_packages
	derive_locked_roots
	write_candidate_lock

	published_lock_file=$lock_file
	lock_file=$candidate_lock
	validate_lock
	seal_candidate_blobs
	verify_objects
	verify_release_artifacts
	materialize_locked_root
	lock_digest=$(sha256_file "$candidate_lock")
	lock_file=$published_lock_file
	publish_lock
	if [ ! -f "$lock_file" ] || [ -L "$lock_file" ] ||
		! cmp -s "$candidate_lock" "$lock_file"
	then
		die 'published inputs lock changed'
	fi
}

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	die 'cannot resolve inputs command directory'
config_file=$script_dir/inputs.conf

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
	show_usage '[ajo] '
	exit 0
fi

[ "$#" -ge 1 ] || usage_error
action=$1
shift
case $action in
	lock)
		[ "$#" -ge 1 ] && [ "$1" = digitalocean ] || usage_error
		shift
		;;
	verify) ;;
	materialize)
		[ "$#" -ge 1 ] && [ "$1" = digitalocean ] || usage_error
		shift
		;;
	verify-bundle)
		[ "$#" -ge 1 ] && [ -n "$1" ] || usage_error
		bundle_file=$1
		shift
		;;
	*) usage_error ;;
esac

cache_dir=
lock_file=$script_dir/inputs.lock
while [ "$#" -gt 0 ]; do
	option=$1
	shift
	case $option in
		--cache)
			[ "$#" -gt 0 ] && [ -n "$1" ] && [ -z "$cache_dir" ] ||
				usage_error
			cache_dir=$1
			shift
			;;
		--root)
			[ "$#" -gt 0 ] && [ -n "$1" ] &&
				[ -z "$materialization_root" ] ||
				usage_error
			materialization_root=$1
			shift
			;;
		--bundle)
			[ "$#" -gt 0 ] && [ -n "$1" ] &&
				[ -z "$bundle_output" ] ||
				usage_error
			bundle_output=$1
			shift
			;;
		--sha256)
			[ "$#" -gt 0 ] && [ -n "$1" ] &&
				[ -z "$expected_bundle_sha256" ] ||
				usage_error
			expected_bundle_sha256=$1
			shift
			;;
		*) usage_error ;;
	esac
done

if [ "$action" != verify-bundle ]; then
	[ -f "$config_file" ] && [ ! -L "$config_file" ] ||
		die 'inputs configuration is unavailable'
	# shellcheck source=/dev/null
	. "$config_file"
fi

[ "$action" = verify-bundle ] || [ -n "$cache_dir" ] || usage_error
case $action in
	materialize)
		[ -n "$materialization_root" ] || usage_error
		validate_materialization_root_path
		[ -z "$bundle_output" ] || validate_bundle_output
		;;
	verify-bundle)
		[ -n "$expected_bundle_sha256" ] || usage_error
		is_sha256 "$expected_bundle_sha256" ||
			die 'authenticated inputs.bundle digest is invalid'
		;;
	*)
		[ -z "$materialization_root" ] || usage_error
		[ -z "$bundle_output" ] || usage_error
		[ -z "$expected_bundle_sha256" ] || usage_error
		;;
esac

require_command id
require_command pwd
require_command stat
require_command awk
[ "$action" = verify-bundle ] || validate_cache_dir
[ "$action" != materialize ] || validate_materialization_root

require_command cat
require_command chmod
require_command chroot
require_command cmp
require_command cp
require_command cut
require_command gpg
require_command grep
require_command ln
require_command mktemp
require_command mkdir
require_command mv
require_command rm
require_command sha256sum
require_command sha512sum
require_command sort
require_command tar
require_command wc
if [ -n "$bundle_output" ] || [ "$action" = verify-bundle ]; then
	require_command find
fi
if [ "$action" = verify-bundle ]; then
	require_command head
	require_command timeout
fi
[ "$action" = verify-bundle ] || validate_config
prepare_work_dir
[ "$action" = verify-bundle ] || prepare_expected_roots

case $action in
	verify-bundle)
		verify_bundle
		exit 0
		;;
	verify)
		snapshot_lock
		validate_lock
		lock_digest=$(sha256_file "$lock_file")
		verify_objects
		verify_release_artifacts
		materialize_locked_root
		if [ ! -f "$canonical_lock_file" ] ||
			[ -L "$canonical_lock_file" ] ||
			! cmp -s "$lock_file" "$canonical_lock_file"
		then
			die 'inputs lock changed during verification'
		fi
		package_count=$(wc -l < "$work_dir/state/packages.tsv" |
			awk '{ print $1 }')
		log "verified inputs.lock $lock_digest ($package_count packages)"
		exit 0
		;;
	materialize)
		snapshot_lock
		validate_lock
		lock_digest=$(sha256_file "$lock_file")
		verify_objects
		verify_release_artifacts
		materialize_locked_root "$materialization_root"
		if [ ! -f "$canonical_lock_file" ] ||
			[ -L "$canonical_lock_file" ] ||
			! cmp -s "$lock_file" "$canonical_lock_file"
		then
			die 'inputs lock changed during materialization'
		fi
		[ -z "$bundle_output" ] || write_bundle
		package_count=$(wc -l < "$work_dir/state/packages.tsv" |
			awk '{ print $1 }')
		log "materialized inputs.lock $lock_digest ($package_count packages)"
		exit 0
		;;
	lock)
		require_command wget
		wget --version 2>/dev/null |
			grep -Fq 'GNU Wget' ||
			die 'GNU Wget is required to lock Alpine inputs'
		lock_inputs
		package_count=$(wc -l < "$work_dir/state/packages.tsv" |
			awk '{ print $1 }')
		log "locked inputs.lock $lock_digest ($package_count packages)"
		exit 0
		;;
esac
