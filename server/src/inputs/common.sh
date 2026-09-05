#!/bin/sh
# Private inputs module; shares the command's validated context.
# shellcheck disable=SC2154
# Pin and verify the exact Alpine inputs for the active host image. The lock
# is the pin list; the cache is a plain mirror of it, and every cached file is
# verified against the lock's checksum before every use.
set -eu
LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

work_dir=
cache_temp=
lock_temp=
canonical_lock_file=
lock_digest=
materialization_root=
materialization_root_identity=
verified_dir=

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
		"$prefix" 'usage: ./src/inputs.sh lock digitalocean --cache DIR' \
		"$prefix" '       ./src/inputs.sh verify --cache DIR' \
		"$prefix" '       ./src/inputs.sh materialize digitalocean --cache DIR --root DIR' \
		"$prefix" '       ./src/inputs.sh --help'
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
		"$cache_dir"/*/.ajo-blob.*)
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

validate_config_values() {
	for config_value
	do
		printf '%s\n' "$config_value" |
			awk '
				NR != 1 || $0 !~ /^[[:graph:]]+$/ { invalid = 1 }
				END { exit invalid || NR != 1 }
			' ||
			die 'inputs configuration contains an invalid scalar value'
	done
}

validate_config() {
	validate_config_values \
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

# shellcheck source=cache.sh
. "$inputs_modules/cache.sh"
# shellcheck source=format.sh
. "$inputs_modules/format.sh"
# shellcheck source=root.sh
. "$inputs_modules/root.sh"
# shellcheck source=lock.sh
. "$inputs_modules/lock.sh"
