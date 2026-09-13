#!/bin/sh
# Exercise the test262 identity boundary with a real disposable Git checkout.
set -eu
LC_ALL=C
export LC_ALL
# Explicit checkout paths must not inherit another repository's Git state.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
	GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE GIT_GRAFT_FILE \
	GIT_REPLACE_REF_BASE GIT_NO_REPLACE_OBJECTS GIT_IMPLICIT_WORK_TREE GIT_PREFIX
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
CHECK=$REPO/scripts/test262.sh
TEMP=$(mktemp -d /tmp/ajo-test262-check.XXXXXX)
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
fail() { printf '[ajo] [error] test262 identity test: %s\n' "$1" >&2; exit 1; }

ROOT=$TEMP/checkout
MANIFEST=$TEMP/manifest.tsv
mkdir -p "$ROOT/test" "$ROOT/harness"
printf 'fixture\n' > "$ROOT/test/fixture.js"
printf 'fixture\n' > "$ROOT/harness/assert.js"
git -C "$ROOT" init -q
git -C "$ROOT" add test harness
git -C "$ROOT" -c user.name=ajo-test-only -c user.email=ajo-test-only@example.invalid \
	-c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm 'test262 identity fixture'
PIN=$(git -C "$ROOT" rev-parse HEAD)
[ -n "$PIN" ] || fail 'fixture pin is empty'
printf 'ajo-test262-should-pass/v1\tpath\tmode\tphase\ttype\tfeatures\tincludes\tsource_pin\n' > "$MANIFEST"
printf 'ajo-test262-should-pass/v1\ttest/fixture.js\tstrict\tpositive\t-\t-\tassert.js\t%s\n' "$PIN" >> "$MANIFEST"
ACTUAL=$(sh "$CHECK" "$ROOT" "$MANIFEST")
[ -n "$ACTUAL" ] && [ "$ACTUAL" = "$PIN" ] || fail 'clean checkout did not return the pin'

# Repository-selection variables from a caller must not redirect the identity check.
OUTSIDE=$TEMP/unrelated
mkdir "$OUTSIDE"
printf 'committed unrelated bytes\n' > "$OUTSIDE/keep"
git -C "$OUTSIDE" init -q
git -C "$OUTSIDE" add keep
git -C "$OUTSIDE" -c user.name=ajo-test-only -c user.email=ajo-test-only@example.invalid \
	-c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm 'unrelated fixture'
printf 'staged unrelated bytes\n' > "$OUTSIDE/keep"
git -C "$OUTSIDE" add keep
printf 'unstaged unrelated bytes\n' > "$OUTSIDE/keep"
OUTSIDE_PIN=$(git -C "$OUTSIDE" rev-parse HEAD)
[ -n "$OUTSIDE_PIN" ] && [ "$OUTSIDE_PIN" != "$PIN" ] || fail 'unrelated fixture has no distinct identity'
cp "$OUTSIDE/keep" "$TEMP/keep.before"
cp "$OUTSIDE/.git/index" "$TEMP/index.before"
# A stored worktree override must not change the explicit checkout being checked.
git -C "$ROOT" config core.worktree "$OUTSIDE"
ACTUAL=$(GIT_DIR="$OUTSIDE/.git" GIT_WORK_TREE="$OUTSIDE" \
	GIT_INDEX_FILE="$OUTSIDE/.git/index" GIT_COMMON_DIR="$OUTSIDE/.git" \
	GIT_OBJECT_DIRECTORY="$OUTSIDE/.git/objects" \
	GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$ROOT" \
	GIT_CONFIG_KEY_1=core.worktree GIT_CONFIG_VALUE_1="$OUTSIDE" \
	sh "$CHECK" "$ROOT" "$MANIFEST") || fail 'Git environment redirected the identity check'
[ -n "$ACTUAL" ] && [ "$ACTUAL" = "$PIN" ] || fail 'Git environment redirected the identity check'
git -C "$ROOT" --work-tree=. config --unset core.worktree
AFTER_PIN=$(git -C "$OUTSIDE" rev-parse HEAD)
[ -n "$AFTER_PIN" ] && [ "$AFTER_PIN" = "$OUTSIDE_PIN" ] || fail 'unrelated fixture identity changed'
cmp "$TEMP/keep.before" "$OUTSIDE/keep" || fail 'unrelated worktree bytes changed'
cmp "$TEMP/index.before" "$OUTSIDE/.git/index" || fail 'unrelated index changed'

reject() {
	expected=$1
	shift
	if sh "$CHECK" "$@" > "$TEMP/out" 2> "$TEMP/err"; then
		fail "accepted $expected"
	else
		status=$?
	fi
	[ "$status" -eq 1 ] || fail "wrong rejection status $status: $expected"
	[ ! -s "$TEMP/out" ] || fail "rejection wrote a pin: $expected"
	grep -Fqx "[ajo] [error] test262: $expected" "$TEMP/err" ||
		fail "wrong rejection: $expected"
}

reject 'usage: test262.sh <checkout> <manifest>'
printf 'changed\n' >> "$ROOT/test/fixture.js"
reject 'test262 checkout is dirty' "$ROOT" "$MANIFEST"
printf 'fixture\n' > "$ROOT/test/fixture.js"
printf 'untracked\n' > "$ROOT/test/untracked.js"
reject 'test262 checkout is dirty' "$ROOT" "$MANIFEST"
rm "$ROOT/test/untracked.js"

git -C "$ROOT" -c user.name=ajo-test-only -c user.email=ajo-test-only@example.invalid \
	-c commit.gpgsign=false -c core.hooksPath=/dev/null commit --allow-empty -qm 'different identity'
CHANGED_PIN=$(git -C "$ROOT" rev-parse HEAD)
[ -n "$CHANGED_PIN" ] && [ "$CHANGED_PIN" != "$PIN" ] || fail 'identity did not change'
reject "test262 pin mismatch: expected $PIN, got $CHANGED_PIN" "$ROOT" "$MANIFEST"
git -C "$ROOT" checkout -q --detach "$PIN"

sed '1s/source_pin/unknown/' "$MANIFEST" > "$TEMP/invalid.tsv"
reject 'manifest source pin is invalid' "$ROOT" "$TEMP/invalid.tsv"
head -n 1 "$MANIFEST" > "$TEMP/empty.tsv"
reject 'manifest source pin is invalid' "$ROOT" "$TEMP/empty.tsv"
sed "s/$PIN/not-a-pin/" "$MANIFEST" > "$TEMP/invalid-pin.tsv"
reject 'manifest source pin is invalid' "$ROOT" "$TEMP/invalid-pin.tsv"
cp "$MANIFEST" "$TEMP/mixed.tsv"
sed -n "2s/$PIN/$CHANGED_PIN/p" "$MANIFEST" >> "$TEMP/mixed.tsv"
reject 'manifest source pin is invalid' "$ROOT" "$TEMP/mixed.tsv"
cp "$MANIFEST" "$TEMP/truncated.tsv"
printf 'ajo-test262-should-pass/v1\ttruncated\n' >> "$TEMP/truncated.tsv"
reject 'manifest source pin is invalid' "$ROOT" "$TEMP/truncated.tsv"
reject 'SHOULD-pass manifest is missing' "$ROOT" "$TEMP/missing.tsv"
reject 'pinned test262 checkout is missing' "$TEMP/missing" "$MANIFEST"
mv "$ROOT/.git" "$TEMP/git"
reject 'test262 checkout has no readable Git identity' "$ROOT" "$MANIFEST"

printf '[ajo] test262 identity tests passed\n'
