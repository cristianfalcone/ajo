#!/bin/sh
# Print the manifest pin only when the test262 checkout has that clean identity.
set -eu
LC_ALL=C
export LC_ALL
# Explicit checkout paths must not inherit another repository's Git state.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
	GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE GIT_GRAFT_FILE \
	GIT_REPLACE_REF_BASE GIT_NO_REPLACE_OBJECTS GIT_IMPLICIT_WORK_TREE GIT_PREFIX

fail() { printf '[ajo] [error] test262: %s\n' "$1" >&2; exit 1; }
[ "$#" -eq 2 ] || fail 'usage: test262.sh <checkout> <manifest>'
TEST262=$1
MANIFEST=$2
[ -f "$MANIFEST" ] || fail 'SHOULD-pass manifest is missing'
[ -d "$TEST262/test" ] && [ -d "$TEST262/harness" ] ||
	fail 'pinned test262 checkout is missing'

PIN=$(awk -F '\t' '
	NR == 1 {
		if (NF != 8 || $1 != "ajo-test262-should-pass/v1" || $2 != "path" ||
			$3 != "mode" || $4 != "phase" || $5 != "type" || $6 != "features" ||
			$7 != "includes" || $8 != "source_pin") exit 1
		next
	}
	NR == 2 { pin = $8 }
	NF != 8 || $1 != "ajo-test262-should-pass/v1" || $8 != pin { exit 1 }
	END { if (NR < 2 || length(pin) != 40 || pin ~ /[^0-9a-f]/) exit 1; print pin }
' "$MANIFEST") || fail 'manifest source pin is invalid'
ACTUAL_PIN=$(GIT_OPTIONAL_LOCKS=0 git -C "$TEST262" --work-tree=. rev-parse HEAD 2>/dev/null) ||
	fail 'test262 checkout has no readable Git identity'
[ "$ACTUAL_PIN" = "$PIN" ] || fail "test262 pin mismatch: expected $PIN, got $ACTUAL_PIN"
DIRTY=$(GIT_OPTIONAL_LOCKS=0 git -C "$TEST262" --work-tree=. status --porcelain --untracked-files=all 2>/dev/null) ||
	fail 'cannot inspect test262 checkout state'
[ -z "$DIRTY" ] || fail 'test262 checkout is dirty'
printf '%s\n' "$PIN"
