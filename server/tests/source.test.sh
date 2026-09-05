#!/bin/sh
# Exercise the authenticated source snapshot independently of image assembly.
set -eu
export LC_ALL=C
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/.." && pwd -P)
fail() { printf '[ajo] [error] source: %s\n' "$*" >&2; exit 1; }
[ -f "$root/src/source.sh" ] || fail 'source inventory module is missing'
# shellcheck source=../src/source.sh
. "$root/src/source.sh"
rows=$(source_inventory "$root") || fail 'cannot inventory source'
[ -n "$rows" ] || fail 'source inventory is empty'
printf '%s\n' "$rows" | grep -Fq 'src/guest/first-boot.sh' || fail 'first boot is not authenticated'
printf '[ajo] source inventory includes guest programs\n'

test_root=$(mktemp -d /tmp/ajo-source-test.XXXXXX)
test_identity=$(stat -c '%d:%i' "$test_root")
cleanup() {
	[ ! -L "$test_root" ] && [ "$(stat -c '%d:%i' "$test_root")" = "$test_identity" ] || return 1
	rm -rf -- "$test_root"
}
trap cleanup EXIT
fixture=$test_root/repo
mkdir "$fixture"
cp -R "$root/src" "$fixture/src"
printf 'not a build input\n' > "$fixture/private.txt"
git -C "$fixture" init -q
git -C "$fixture" add -A
git -C "$fixture" -c user.name=test -c user.email=test@ajo commit -qm fixture
commit=$(git -C "$fixture" rev-parse HEAD)
tree=$(git -C "$fixture" rev-parse 'HEAD^{tree}')
rows=$(source_inventory "$fixture")

# Each probe intentionally isolates the builder's context in a subshell.
# shellcheck disable=SC2030,SC2031
snapshot() (
	# shellcheck source=../src/providers/digitalocean.sh
	. "$root/src/providers/digitalocean.sh"
	repo_root=$fixture
	work_dir=$test_root/$1
	mkdir "$work_dir"
	source_records=$rows
	source_inputs=$(source_content "$rows")
	lock_sha256=$(source_input_sha256 src/inputs.lock)
	source_commit=$commit
	source_tree=$tree
	source_provenance=git-verified
	copy_source_snapshot
)
snapshot valid || fail 'valid committed snapshot was rejected'
snapshot_rows=$(source_inventory "$test_root/valid/source")
[ "$(source_content "$snapshot_rows")" = "$(source_content "$rows")" ] || fail 'snapshot bytes differ'
[ ! -e "$test_root/valid/source/private.txt" ] || fail 'snapshot included undeclared state'
printf '[ajo] committed snapshot preserves every declared input and excludes private state\n'

# shellcheck disable=SC2030,SC2031
identity_for() (
	# shellcheck source=../src/providers/digitalocean.sh
	. "$root/src/providers/digitalocean.sh"
	source_commit=$commit
	source_tree=$tree
	source_date_epoch=1
	source_inputs_sha256=$(source_content "$1" | sha256sum)
	source_inputs_sha256=${source_inputs_sha256%% *}
	# The label is intentionally absent from the material identity.
	# shellcheck disable=SC2034
	source_provenance=$2
	builder_packages_sha256=$(printf '%064d' 0)
	builder_toolchain_sha256=$builder_packages_sha256
	builder_mke2fs_config_sha256=$builder_packages_sha256
	builder_kernel_release=fixture
	identify_build
	printf '%s\n' "$build_identity"
)
baseline_identity=$(identity_for "$rows" git-verified)
[ "$baseline_identity" = "$(identity_for "$rows" archive-declared)" ] || fail 'provenance label changed material identity'
[ "$baseline_identity" = "$(identity_for "$snapshot_rows" git-verified)" ] || fail 'filesystem identities changed material identity'

guest=$fixture/src/guest/first-boot.sh
cp "$guest" "$test_root/first-boot.original"
printf '\n# changed after inventory\n' >> "$guest"
changed_rows=$(source_inventory "$fixture")
[ "$changed_rows" != "$rows" ] || fail 'guest mutation did not change source identity'
[ "$(identity_for "$changed_rows" git-verified)" != "$baseline_identity" ] || fail 'build identity ignored changed guest bytes'
if snapshot stale > "$test_root/failure" 2>&1; then fail 'snapshot accepted a changed input'; fi
grep -Fq 'source input changed before snapshotting' "$test_root/failure" || fail 'mutation failed for an unrelated reason'
rows=$changed_rows
if snapshot uncommitted > "$test_root/failure" 2>&1; then fail 'snapshot accepted bytes absent from the declared commit'; fi
grep -Fq 'source snapshot differs from the declared commit' "$test_root/failure" || fail 'Git mismatch failed for an unrelated reason'
cp "$test_root/first-boot.original" "$guest"
rows=$(source_inventory "$fixture")
printf '[ajo] source identity changes with guest bytes; stale and uncommitted snapshots are rejected\n'

rm "$guest"
if source_inventory "$fixture" > /dev/null; then fail 'missing guest input was accepted'; fi
ln -s "$test_root/first-boot.original" "$guest"
if source_inventory "$fixture" > /dev/null; then fail 'symlinked guest input was accepted'; fi
if snapshot late-symlink > "$test_root/failure" 2>&1; then fail 'snapshot followed a symlink introduced after inventory'; fi
grep -Fq 'source input identity changed' "$test_root/failure" || fail 'late symlink failed for an unrelated reason'
rm "$guest"
cp "$test_root/first-boot.original" "$guest"
rows=$(source_inventory "$fixture")
mv "$fixture/src/guest" "$fixture/guest-original"
ln -s "$fixture/guest-original" "$fixture/src/guest"
if source_inventory "$fixture" > /dev/null; then fail 'symlinked source directory was accepted'; fi
if snapshot late-parent > "$test_root/failure" 2>&1; then fail 'snapshot followed a parent symlink introduced after inventory'; fi
grep -Fq 'source input identity changed' "$test_root/failure" || fail 'late parent symlink failed for an unrelated reason'
rm "$fixture/src/guest"
mv "$fixture/guest-original" "$fixture/src/guest"
rows=$(source_inventory "$fixture")
cp "$guest" "$fixture/replacement"
mv "$fixture/replacement" "$guest"
if snapshot replaced > "$test_root/failure" 2>&1; then fail 'snapshot accepted a replaced source inode'; fi
grep -Fq 'source input identity changed' "$test_root/failure" || fail 'replaced source failed for an unrelated reason'
printf '[ajo] missing inputs and symlinked files/directories are rejected\n'

manifest=$fixture/src/providers/digitalocean.sources
cp "$manifest" "$test_root/manifest.original"
printf 'src/../private.txt\n' > "$manifest"
if source_inventory "$fixture" > /dev/null; then fail 'source traversal was accepted'; fi
cp "$test_root/manifest.original" "$manifest"
printf 'src/source.sh\n' >> "$manifest"
if source_inventory "$fixture" > /dev/null; then fail 'duplicate source entry was accepted'; fi
cp "$test_root/manifest.original" "$manifest"
printf '[ajo] source traversal and duplicate entries are rejected\n'

# Public dispatchers must reject indirect code outside the source tree before it runs.
cat > "$test_root/external.sh" <<EOF
#!/bin/sh
printf executed > "$test_root/executed"
exit 0
EOF
for pair in image.sh:providers/digitalocean.sh image.sh:source.sh \
	inputs.sh:inputs/common.sh inputs.sh:inputs/cache.sh \
	release.sh:release/files.sh release.sh:release/trust.sh; do
	entry=${pair%%:*}
	module=$fixture/src/${pair#*:}
	cp "$module" "$test_root/module.original"
	rm "$module"
	ln -s "$test_root/external.sh" "$module"
	case $entry in image.sh) set -- run "$test_root" ;; *) set -- --help ;; esac
	status=0
	sh "$fixture/src/$entry" "$@" > "$test_root/dispatch.log" 2>&1 || status=$?
	[ ! -e "$test_root/executed" ] || fail "$entry executed a symlinked module"
	[ "$status" -eq 1 ] || fail "$entry accepted a symlinked module"
	grep -Fq 'invalid source module' "$test_root/dispatch.log" || fail "$entry rejected for an unrelated reason"
	rm "$module"
	mv "$test_root/module.original" "$module"
done
printf '[ajo] dispatchers reject symlinked code before module execution\n'

for pair in image.sh:providers inputs.sh:inputs release.sh:release; do
	entry=${pair%%:*}
	directory=$fixture/src/${pair#*:}
	mv "$directory" "$fixture/modules.original"
	ln -s "$fixture/modules.original" "$directory"
	case $entry in image.sh) set -- run "$test_root" ;; *) set -- --help ;; esac
	status=0
	sh "$fixture/src/$entry" "$@" > "$test_root/dispatch.log" 2>&1 || status=$?
	[ "$status" -eq 1 ] || fail "$entry accepted a symlinked module directory"
	grep -Fq 'invalid source module' "$test_root/dispatch.log" || fail "$entry parent check failed for an unrelated reason"
	rm "$directory"
	mv "$fixture/modules.original" "$directory"
done
printf '[ajo] dispatchers reject symlinked module directories\n'
