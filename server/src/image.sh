#!/bin/sh
# Private image phases, run only from the source build.sh captured into the
# workspace. run checks the invocation and enters private mount and network
# namespaces; snapshot builds there.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
repo_root=${script_dir%/*}
# shellcheck source=lib.sh
. "$script_dir/lib.sh"
# shellcheck source=providers/digitalocean.sh
. "$script_dir/providers/digitalocean.sh"

[ "$#" -eq 2 ] || die 'invalid private image invocation'
output_parent=$2
input_cache=${AJO_INPUT_CACHE:-}
source_commit=${AJO_SOURCE_COMMIT:-}
source_tree=${AJO_SOURCE_TREE:-}
source_date_epoch=${SOURCE_DATE_EPOCH:-}
admin_sha256=${AJO_ADMIN_SHA256:-}

case $1 in
	run)
		open_workspace
		trap_cleanup
		check_invocation
		AJO_WORK_IDENTITY=$work_identity
		export AJO_WORK_IDENTITY
		exec unshare -m -n --propagation private -- \
			"$script_dir/image.sh" snapshot "$output_parent"
		;;
	snapshot) run_snapshot ;;
	*) die 'invalid private image phase' ;;
esac
