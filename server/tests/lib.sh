# Sourced first by every tests/*.test.sh: strict mode, messages, the repository
# root and one private work directory that is removed on exit. A test that
# starts background processes redefines teardown() to stop them; it runs before
# the removal. Cleanup keeps its own copies because tests source production
# code into their shell.
# shellcheck shell=dash
# root and work are for the sourcing test.
# shellcheck disable=SC2034
set -eu
export LC_ALL=C
umask 077

log() { printf '[ajo] %s\n' "$*"; }
fail() { printf '[ajo] [error] %s\n' "$*" >&2; exit 1; }
teardown() { :; }

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
work=$(mktemp -d /tmp/ajo-test.XXXXXX)
lib_work=$work
lib_identity=$(stat -c '%d:%i' "$lib_work")
lib_path=$PATH

# Invoked by the EXIT trap; tests may have replaced PATH with stubs.
# shellcheck disable=SC2329
lib_cleanup() {
	status=$?
	trap - EXIT HUP INT TERM
	PATH=$lib_path
	teardown || status=1
	if [ "$(stat -c '%d:%i' "$lib_work")" = "$lib_identity" ]; then
		chmod -R u+rwX -- "$lib_work" && rm -rf -- "$lib_work" || status=1
	else
		printf '[ajo] [error] work directory identity changed: %s\n' "$lib_work" >&2
		status=1
	fi
	exit "$status"
}
trap lib_cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
