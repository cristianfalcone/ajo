#!/bin/sh
# Lock, verify or materialize the reviewed Alpine inputs.
set -eu
LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH
case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	{ printf '[ajo] [error] cannot resolve inputs command directory\n' >&2; exit 1; }
# Everything the command reads from its checkout is a regular file in it.
for source_file in "$script_dir/lib.sh" "$script_dir/inputs/root.sh" \
	"$script_dir/inputs/lock.sh" "$script_dir/inputs.conf" \
	"$script_dir/providers/digitalocean.conf" "$script_dir/inputs.lock"
do
	if [ ! -f "$source_file" ] || [ -L "$source_file" ] ||
		[ "$(readlink -f "$source_file")" != "$source_file" ]; then
		printf '[ajo] [error] invalid source file: %s\n' "$source_file" >&2
		exit 1
	fi
done
# shellcheck source=lib.sh
. "$script_dir/lib.sh"
# shellcheck source=inputs/root.sh
. "$script_dir/inputs/root.sh"
# shellcheck source=inputs/lock.sh
. "$script_dir/inputs/lock.sh"

show_usage() {
	printf '%s%s\n' \
		"$1" 'usage: ./src/inputs.sh lock --cache DIR' \
		"$1" '       ./src/inputs.sh verify --cache DIR' \
		"$1" '       ./src/inputs.sh materialize --cache DIR --root DIR' \
		"$1" '       ./src/inputs.sh --help'
}

usage_error() {
	show_usage '[ajo] [error] ' >&2
	exit 2
}

work_dir=
cache_temp=
lock_temp=

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	for temporary in "$cache_temp" "$lock_temp"; do
		[ -z "$temporary" ] || rm -f -- "$temporary" || cleanup_status=1
	done
	case $work_dir in
		/tmp/ajo-inputs.*) rm -rf -- "$work_dir" || cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
	show_usage '[ajo] '
	exit 0
fi

[ "$#" -ge 1 ] || usage_error
action=$1
shift
case $action in
	lock|verify|materialize) ;;
	*) usage_error ;;
esac

cache_dir=
target=
while [ "$#" -gt 0 ]; do
	[ "$#" -ge 2 ] && [ -n "$2" ] || usage_error
	case $1 in
		--cache) [ -z "$cache_dir" ] || usage_error; cache_dir=$2 ;;
		--root) [ -z "$target" ] || usage_error; target=$2 ;;
		*) usage_error ;;
	esac
	shift 2
done
[ -n "$cache_dir" ] || usage_error
case $action in
	materialize) [ -n "$target" ] || usage_error ;;
	*) [ -z "$target" ] || usage_error ;;
esac

case $cache_dir in
	/) die 'cache path must not be the filesystem root' ;;
	/*) ;;
	*) die 'cache path must be absolute' ;;
esac
[ -d "$cache_dir" ] &&
	[ "$(CDPATH='' cd -- "$cache_dir" && pwd -P)" = "$cache_dir" ] ||
	die 'cache path must be a canonical directory'
case $target in
	/) die 'materialization root must not be the filesystem root' ;;
	*[!A-Za-z0-9_./-]*)
		die 'materialization root contains unsupported characters' ;;
	/* | '') ;;
	*) die 'materialization root must be absolute' ;;
esac
if [ -n "$target" ]; then
	case $target/ in
		"$cache_dir"/*)
			die 'materialization root must be outside the input cache' ;;
	esac
	case $cache_dir/ in
		"$target"/*)
			die 'input cache must be outside the materialization root' ;;
	esac
fi
# Root writes objects and temporaries into the cache: no one else may.
cache_state=$(stat -c '%u %a' "$cache_dir") || die 'cannot inspect the cache'
[ "${cache_state% *}" = 0 ] && [ $((0${cache_state#* } & 022)) -eq 0 ] ||
	die 'cache must be owned by root and not writable by group or others'
[ "$(id -u)" -eq 0 ] ||
	die "root privileges are required to $action Alpine inputs"
[ -z "$target" ] || validate_materialization_root

# shellcheck source=/dev/null
. "$script_dir/inputs.conf"
# shellcheck source=/dev/null
. "$script_dir/providers/digitalocean.conf"
ALPINE_BRANCH=${ALPINE_RELEASE%.*}
base_file=alpine-minirootfs-$ALPINE_RELEASE-$ALPINE_ARCH.tar.gz
lock_file=$script_dir/inputs.lock

require awk cat chmod chroot cp gpg grep mkdir mktemp mv rm sha256sum sort \
	stat tar
umask 077
work_dir=$(mktemp -d /tmp/ajo-inputs.XXXXXX) ||
	die 'cannot create inputs work directory'
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$action" = lock ]; then
	lock_inputs
	completed=locked
else
	cp "$lock_file" "$work_dir/inputs.lock" || die 'cannot read inputs.lock'
	lock_file=$work_dir/inputs.lock
	materialize_locked_root
	completed=verified
	[ "$action" = verify ] || completed=materialized
fi
lock_digest=$(sha256_file "$lock_file")
package_count=$(awk -F '\t' '$1 ~ /[.]apk$/ { count++ } END { print count + 0 }' \
	"$lock_file")
log "$completed inputs.lock $lock_digest ($package_count packages)"
