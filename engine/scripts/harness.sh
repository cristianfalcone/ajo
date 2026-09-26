# Shared suite setup, sourced by scripts/*.test.sh inside the prepared builder:
# the built pair, a private TEMP removed on exit with every background child,
# and the assertions the suites share.
set -eu
LC_ALL=C
# shellcheck disable=SC2034 # read by the sourcing suites
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
COMPILER="$WORK/bin/ajo-engine-compiler"
ENGINE="$WORK/bin/ajo-engine"
fail() { echo "[ajo] [error] $1" >&2; exit 1; }
for TOOL in "$COMPILER" "$ENGINE"; do
	[ -x "$TOOL" ] || fail "$TOOL missing; run scripts/build.sh all"
done
TEMP=$(mktemp -d "/tmp/ajo-$(basename "$0" .test.sh).XXXXXX")
cleanup() {
	for CHILD in $(jobs -p); do
		if kill "$CHILD" 2>/dev/null; then if wait "$CHILD" 2>/dev/null; then :; fi; fi
	done
	rm -rf "$TEMP"
}
trap cleanup EXIT HUP INT TERM

# equal ACTUAL EXPECTED MESSAGE: both non-empty and identical.
equal() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" = "$2" ] || fail "$3"; }

# expect_output EXPECTED OUT ERR LABEL: stdout equals the EXPECTED file exactly
# and is not empty; stderr is empty.
expect_output() {
	[ -s "$1" ] && [ -s "$2" ] || fail "$4 output was empty"
	cmp -s "$1" "$2" || fail "$4 stdout mismatch"
	[ ! -s "$3" ] || fail "$4 wrote stderr"
}

# descriptor ENTRY ROOTS PIPES DATA_REQUIRED [CLIENT]: print a one-module
# descriptor; ROOTS and PIPES are space-separated absolute paths.
descriptor() {
	printf '{\n  "schema": 1,\n  "entry": "%s",\n  "modules": ["%s"],\n' "$1" "$1"
	if [ -n "${5:-}" ]; then printf '  "client": "%s",\n' "$5"; fi
	printf '  "migrations": [],\n  "env": {"required": [], "optional": []},\n'
	printf '  "data": {"required": %s},\n' "$4"
	printf '  "fs": {"roots": [%s]},\n' "$(json_strings "$2")"
	printf '  "ipc": {"pipes": [%s]},\n' "$(json_strings "$3")"
	printf '  "capabilities": []\n}\n'
}
json_strings() {
	LIST=
	for ITEM in $1; do LIST="$LIST${LIST:+, }\"$ITEM\""; done
	printf '%s' "$LIST"
}

# wait_line FILE LINE PID LABEL: wait up to 5 s for LINE in FILE while PID runs.
wait_line() {
	for _ in $(seq 1 50); do
		if grep -qx "$2" "$1" 2>/dev/null; then return; fi
		kill -0 "$3" 2>/dev/null || fail "$4 exited before '$2'"
		sleep 0.1
	done
	fail "$4 did not print '$2'"
}
