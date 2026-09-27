#!/bin/sh
# Resolve, verify or materialize reviewed Alpine inputs.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	{ printf '[ajo] [error] cannot resolve inputs command directory\n' >&2; exit 1; }
inputs_modules=$script_dir/inputs
for source_module in "$script_dir/lib.sh" "$inputs_modules"/common.sh \
	"$inputs_modules"/cache.sh "$inputs_modules"/format.sh \
	"$inputs_modules"/root.sh "$inputs_modules"/lock.sh
do
	if [ ! -f "$source_module" ] || [ -L "$source_module" ] ||
		[ "$(readlink -f "$source_module")" != "$source_module" ]; then
		printf '[ajo] [error] invalid source module: %s\n' "$source_module" >&2
		exit 1
	fi
done
# shellcheck source=inputs/common.sh
. "$inputs_modules/common.sh"
config_file=$script_dir/inputs.conf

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
		*) usage_error ;;
	esac
done

[ -f "$config_file" ] && [ ! -L "$config_file" ] ||
	die 'inputs configuration is unavailable'
# shellcheck source=/dev/null
. "$config_file"

# DigitalOcean is the one image profile; the lock records it as its target.
# shellcheck disable=SC2034
input_target=digitalocean
profile_config=$script_dir/providers/digitalocean.conf
[ -f "$profile_config" ] && [ ! -L "$profile_config" ] ||
	die 'provider input configuration is unavailable: src/providers/digitalocean.conf'
# shellcheck source=/dev/null
. "$profile_config"

[ -n "$cache_dir" ] || usage_error
case $action in
	materialize)
		[ -n "$materialization_root" ] || usage_error
		validate_materialization_root_path
		;;
	*)
		[ -z "$materialization_root" ] || usage_error
		;;
esac

require awk cat chmod chroot cmp cp gpg grep id mkdir mktemp mv rm \
	sha256sum sha512sum sort stat tar wc
validate_cache_dir
[ "$action" != materialize ] || validate_materialization_root
validate_config
prepare_work_dir
prepare_expected_roots

case $action in
	verify|materialize)
		snapshot_lock
		validate_lock
		lock_digest=$(sha256_file "$lock_file")
		verify_cached_blobs
		verify_release_artifacts
		if [ "$action" = verify ]; then
			materialize_locked_root
			operation=verification
			completed=verified
		else
			materialize_locked_root "$materialization_root"
			operation=materialization
			completed=materialized
		fi
		if [ ! -f "$canonical_lock_file" ] ||
			[ -L "$canonical_lock_file" ] ||
			! cmp -s "$lock_file" "$canonical_lock_file"
		then
			die "inputs lock changed during $operation"
		fi
		;;
	lock)
		require wget
		wget --version 2>/dev/null |
			grep -Fq 'GNU Wget' ||
			die 'GNU Wget is required to lock Alpine inputs'
		lock_inputs
		completed=locked
		;;
esac
package_count=$(wc -l < "$work_dir/state/packages.tsv" | awk '{ print $1 }')
log "$completed inputs.lock $lock_digest ($package_count packages)"
