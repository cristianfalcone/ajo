#!/bin/sh
# Print the manifest's test262 pin; with a checkout, only when the checkout has
# that clean identity.
set -eu
LC_ALL=C
export LC_ALL
# Explicit checkout paths must not inherit another repository's Git state.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
	GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE GIT_GRAFT_FILE \
	GIT_REPLACE_REF_BASE GIT_NO_REPLACE_OBJECTS GIT_IMPLICIT_WORK_TREE GIT_PREFIX

fail() { printf '[ajo] [error] test262: %s\n' "$1" >&2; exit 1; }
[ "$#" -eq 1 ] || [ "$#" -eq 2 ] || fail 'usage: test262.sh <manifest> [<checkout>]'
MANIFEST=$1
[ -f "$MANIFEST" ] || fail 'SHOULD-pass manifest is missing'
PIN=$(sed -n '1s/^#ajo-test262-should-pass\/v1 pin=//p' "$MANIFEST")
[ "${#PIN}" -eq 40 ] || fail 'manifest source pin is invalid'
case "$PIN" in *[!0-9a-f]*) fail 'manifest source pin is invalid' ;; esac
if [ "$#" -eq 1 ]; then printf '%s\n' "$PIN"; exit 0; fi
TEST262=$2
[ -d "$TEST262/test" ] && [ -d "$TEST262/harness" ] ||
	fail 'pinned test262 checkout is missing'
ACTUAL_PIN=$(GIT_OPTIONAL_LOCKS=0 git -C "$TEST262" --work-tree=. rev-parse HEAD 2>/dev/null) ||
	fail 'test262 checkout has no readable Git identity'
[ "$ACTUAL_PIN" = "$PIN" ] || fail "test262 pin mismatch: expected $PIN, got $ACTUAL_PIN"
DIRTY=$(GIT_OPTIONAL_LOCKS=0 git -C "$TEST262" --work-tree=. status --porcelain --untracked-files=all 2>/dev/null) ||
	fail 'cannot inspect test262 checkout state'
[ -z "$DIRTY" ] || fail 'test262 checkout is dirty'
printf '%s\n' "$PIN"
