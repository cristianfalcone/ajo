#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
# shellcheck source=../packages/admin/tests/engine/world.sh
. "$here/../packages/admin/tests/engine/world.sh"
work=$(mktemp -d /tmp/ajo-native-world.XXXXXX)
identity=$(stat -c '%d:%i' "$work")
cleanup() {
	[ ! -L "$work" ] && [ "$(stat -c '%d:%i' "$work")" = "$identity" ] || return 1
	rm -rf -- "$work"
}
trap cleanup EXIT
fail() { printf '[ajo] [error] %s\n' "$*" >&2; exit 1; }

claim_world "$work/owned"
printf 'fixture\n' > "$work/owned/data"
release_world
[ ! -e "$work/owned" ] || fail 'owned world was not released'

mkdir "$work/existing"
printf 'preserve\n' > "$work/existing/data"
if claim_world "$work/existing" 2>"$work/error"; then fail 'existing world was claimed'; fi
grep -Fq 'already exists' "$work/error" || fail 'wrong refusal for existing world'
[ "$(cat "$work/existing/data")" = preserve ] || fail 'existing data changed'

claim_world "$work/replaced"
mv "$work/replaced" "$work/original"
mkdir "$work/replaced"
if release_world 2>"$work/error"; then fail 'replacement world was removed'; fi
grep -Fq 'identity changed' "$work/error" || fail 'wrong refusal for replacement'
[ -d "$work/replaced" ] || fail 'replacement was not preserved'

rmdir "$work/replaced"
ln -s "$work/existing" "$work/replaced"
if release_world 2>"$work/error"; then fail 'symlink world was removed'; fi
[ "$(cat "$work/existing/data")" = preserve ] || fail 'symlink target was changed'
printf '[ajo] native test-world ownership passed (4 cases)\n'
