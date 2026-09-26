#!/bin/sh
# Exercise the authenticated source snapshot independently of image assembly.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
[ -f "$root/src/source.sh" ] || fail 'source inventory module is missing'
# shellcheck source=../src/source.sh
. "$root/src/source.sh"
rows=$(source_inventory "$root") || fail 'cannot inventory source'
[ -n "$rows" ] || fail 'source inventory is empty'
printf '%s\n' "$rows" | grep -Fq 'src/guest/first-boot.sh' || fail 'first boot is not authenticated'
printf '[ajo] source inventory includes guest programs\n'

fixture=$work/repo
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
	work_dir=$work/$1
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
snapshot_rows=$(source_inventory "$work/valid/source")
[ "$(source_content "$snapshot_rows")" = "$(source_content "$rows")" ] || fail 'snapshot bytes differ'
[ ! -e "$work/valid/source/private.txt" ] || fail 'snapshot included undeclared state'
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
cp "$guest" "$work/first-boot.original"
printf '\n# changed after inventory\n' >> "$guest"
changed_rows=$(source_inventory "$fixture")
[ "$changed_rows" != "$rows" ] || fail 'guest mutation did not change source identity'
[ "$(identity_for "$changed_rows" git-verified)" != "$baseline_identity" ] || fail 'build identity ignored changed guest bytes'
if snapshot stale > "$work/failure" 2>&1; then fail 'snapshot accepted a changed input'; fi
grep -Fq 'source input changed before snapshotting' "$work/failure" || fail 'mutation failed for an unrelated reason'
rows=$changed_rows
if snapshot uncommitted > "$work/failure" 2>&1; then fail 'snapshot accepted bytes absent from the declared commit'; fi
grep -Fq 'source snapshot differs from the declared commit' "$work/failure" || fail 'Git mismatch failed for an unrelated reason'
cp "$work/first-boot.original" "$guest"
rows=$(source_inventory "$fixture")
printf '[ajo] source identity changes with guest bytes; stale and uncommitted snapshots are rejected\n'

rm "$guest"
if source_inventory "$fixture" > /dev/null; then fail 'missing guest input was accepted'; fi
ln -s "$work/first-boot.original" "$guest"
if source_inventory "$fixture" > /dev/null; then fail 'symlinked guest input was accepted'; fi
if snapshot late-symlink > "$work/failure" 2>&1; then fail 'snapshot followed a symlink introduced after inventory'; fi
grep -Fq 'source input identity changed' "$work/failure" || fail 'late symlink failed for an unrelated reason'
rm "$guest"
cp "$work/first-boot.original" "$guest"
rows=$(source_inventory "$fixture")
mv "$fixture/src/guest" "$fixture/guest-original"
ln -s "$fixture/guest-original" "$fixture/src/guest"
if source_inventory "$fixture" > /dev/null; then fail 'symlinked source directory was accepted'; fi
if snapshot late-parent > "$work/failure" 2>&1; then fail 'snapshot followed a parent symlink introduced after inventory'; fi
grep -Fq 'source input identity changed' "$work/failure" || fail 'late parent symlink failed for an unrelated reason'
rm "$fixture/src/guest"
mv "$fixture/guest-original" "$fixture/src/guest"
rows=$(source_inventory "$fixture")
cp "$guest" "$fixture/replacement"
mv "$fixture/replacement" "$guest"
if snapshot replaced > "$work/failure" 2>&1; then fail 'snapshot accepted a replaced source inode'; fi
grep -Fq 'source input identity changed' "$work/failure" || fail 'replaced source failed for an unrelated reason'
printf '[ajo] missing inputs and symlinked files/directories are rejected\n'

manifest=$fixture/src/providers/digitalocean.sources
cp "$manifest" "$work/manifest.original"
printf 'src/../private.txt\n' > "$manifest"
if source_inventory "$fixture" > /dev/null; then fail 'source traversal was accepted'; fi
cp "$work/manifest.original" "$manifest"
printf 'src/source.sh\n' >> "$manifest"
if source_inventory "$fixture" > /dev/null; then fail 'duplicate source entry was accepted'; fi
cp "$work/manifest.original" "$manifest"
printf '[ajo] source traversal and duplicate entries are rejected\n'

# Public dispatchers must reject indirect code outside the source tree before it runs.
cat > "$work/external.sh" <<EOF
#!/bin/sh
printf executed > "$work/executed"
exit 0
EOF
for pair in image.sh:providers/digitalocean.sh image.sh:source.sh \
	inputs.sh:inputs/common.sh inputs.sh:inputs/cache.sh \
	release.sh:release/files.sh release.sh:release/trust.sh; do
	entry=${pair%%:*}
	module=$fixture/src/${pair#*:}
	cp "$module" "$work/module.original"
	rm "$module"
	ln -s "$work/external.sh" "$module"
	case $entry in image.sh) set -- run "$work" ;; *) set -- --help ;; esac
	status=0
	sh "$fixture/src/$entry" "$@" > "$work/dispatch.log" 2>&1 || status=$?
	[ ! -e "$work/executed" ] || fail "$entry executed a symlinked module"
	[ "$status" -eq 1 ] || fail "$entry accepted a symlinked module"
	grep -Fq 'invalid source module' "$work/dispatch.log" || fail "$entry rejected for an unrelated reason"
	rm "$module"
	mv "$work/module.original" "$module"
done
printf '[ajo] dispatchers reject symlinked code before module execution\n'

for pair in image.sh:providers inputs.sh:inputs release.sh:release; do
	entry=${pair%%:*}
	directory=$fixture/src/${pair#*:}
	mv "$directory" "$fixture/modules.original"
	ln -s "$fixture/modules.original" "$directory"
	case $entry in image.sh) set -- run "$work" ;; *) set -- --help ;; esac
	status=0
	sh "$fixture/src/$entry" "$@" > "$work/dispatch.log" 2>&1 || status=$?
	[ "$status" -eq 1 ] || fail "$entry accepted a symlinked module directory"
	grep -Fq 'invalid source module' "$work/dispatch.log" || fail "$entry parent check failed for an unrelated reason"
	rm "$directory"
	mv "$fixture/modules.original" "$directory"
done
printf '[ajo] dispatchers reject symlinked module directories\n'
