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
for module in common cache format root lock; do
	source_module=$inputs_modules/$module.sh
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
input_target=
case $action in
	lock)
		[ "$#" -ge 1 ] && [ "$1" = digitalocean ] || usage_error
		input_target=$1
		shift
		;;
	verify) ;;
	materialize)
		[ "$#" -ge 1 ] && [ "$1" = digitalocean ] || usage_error
		input_target=$1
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
		*) usage_error ;;
	esac
done

[ -f "$config_file" ] && [ ! -L "$config_file" ] ||
	die 'inputs configuration is unavailable'
# shellcheck source=/dev/null
. "$config_file"

# `verify` takes no target argument: the lock declares whose pins these are,
# and the provider configuration it names must exist next to its module.
if [ -z "$input_target" ]; then
	input_target=$(awk -F '\t' '
		NR == 2 {
			if ($1 != "target" || NF != 6 ||
			    $2 !~ /^[a-z][a-z0-9-]*$/)
				exit 1
			print $2
			found = 1
			exit
		}
		END { exit found ? 0 : 1 }
	' "$lock_file") ||
		die 'inputs lock does not declare a target'
fi
profile_config=$script_dir/providers/$input_target.conf
[ -f "$profile_config" ] && [ ! -L "$profile_config" ] ||
	die "provider input configuration is unavailable: src/providers/$input_target.conf"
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

require_command id
require_command pwd
require_command stat
require_command awk
validate_cache_dir
[ "$action" != materialize ] || validate_materialization_root

require_command cat
require_command chmod
require_command chroot
require_command cmp
require_command cp
require_command gpg
require_command grep
require_command mktemp
require_command mkdir
require_command mv
require_command rm
require_command sha256sum
require_command sha512sum
require_command sort
require_command tar
require_command wc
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
		require_command wget
		wget --version 2>/dev/null |
			grep -Fq 'GNU Wget' ||
			die 'GNU Wget is required to lock Alpine inputs'
		lock_inputs
		completed=locked
		;;
esac
package_count=$(wc -l < "$work_dir/state/packages.tsv" | awk '{ print $1 }')
log "$completed inputs.lock $lock_digest ($package_count packages)"
