#!/bin/sh
# Private namespace dispatcher; build.sh is the public entry point.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P)
for source_module in "$script_dir/providers/digitalocean.sh" "$script_dir/source.sh"; do
	if [ ! -f "$source_module" ] || [ -L "$source_module" ] ||
		[ "$(readlink -f "$source_module")" != "$source_module" ]; then
		printf '[ajo] [error] invalid source module: %s\n' "$source_module" >&2
		exit 1
	fi
done
# shellcheck source=providers/digitalocean.sh
. "$script_dir/providers/digitalocean.sh"
# shellcheck source=source.sh
. "$script_dir/source.sh"

[ "$#" -eq 2 ] || die 'invalid private DigitalOcean image invocation'
mode=$1
output_parent=$2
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
			"$repo_root/src/image.sh" worker "$output_parent"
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
