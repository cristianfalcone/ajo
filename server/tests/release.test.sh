#!/bin/sh
# release.sh signs a release directory with a throwaway key and verifies it
# against the pinned allowed_signers; changed data, a wrong namespace, an
# unpinned key, checksums that name another directory, a manifest that names
# another release, a release not later than the previous one and a directory
# directly under / are refused.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"

for required_command in awk cp mkdir printf sha256sum ssh-keygen; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

# release.sh finds allowed_signers beside it in the checkout; the fixture
# checkout pins the throwaway key instead of the release key.
fixture=$work/checkout
mkdir -p "$fixture/server/src" "$fixture/packages/ajo-kit-server"
cp "$root/src/release.sh" "$fixture/server/src/release.sh"
subject=$fixture/server/src/release.sh
pinned=$fixture/packages/ajo-kit-server/allowed_signers
key=$work/release-key
ssh-keygen -q -t ed25519 -N '' -C '' -f "$key" < /dev/null ||
	fail 'cannot create the throwaway signing key'
other_key=$work/other-key
ssh-keygen -q -t ed25519 -N '' -C '' -f "$other_key" < /dev/null ||
	fail 'cannot create the second throwaway key'
read -r key_type key_base64 _ < "$key.pub"
printf 'release@ajo.dev namespaces="ajo-release" %s %s\n' "$key_type" "$key_base64" \
	> "$pinned"

stdout_file=$work/stdout
stderr_file=$work/stderr
run_release() {
	set +e
	"$subject" "$@" > "$stdout_file" 2> "$stderr_file"
	release_status=$?
	set -e
}
expect_refusal() {
	[ "$release_status" -eq 1 ] || fail "$1 was not refused"
	grep -Fqx "[ajo] [error] $2" "$stderr_file" ||
		fail "$1 was refused for the wrong reason: $(cat "$stderr_file")"
}

# make_release <tag> [<manifest-tag> [<epoch>]]: a release directory as the
# build writes it, whose manifest names the tag unless another is given, and
# the source time 100 unless another is given.
make_release() {
	release=$work/out/$1
	mkdir -p "$release"
	printf 'image\n' > "$release/image.raw.bz2"
	printf 'admin\n' > "$release/admin.oci"
	printf 'release\t%s\nsource_date_epoch\t%s\n' "${2:-$1}" "${3:-100}" > "$release/manifest.tsv"
	printf 'lock\n' > "$release/inputs.lock"
	for asset in image.raw.bz2 admin.oci manifest.tsv inputs.lock; do
		sum=$(sha256sum "$release/$asset") || fail "cannot hash $asset"
		printf '%s  %s/%s\n' "${sum%% *}" "$1" "$asset"
	done > "$release/checksums.sha256"
}

tag=hostimage-0123456789abcdef
make_release "$tag"
run_release sign "$release" "$key" first
[ "$release_status" -eq 0 ] || fail "signing failed: $(cat "$stderr_file")"
[ -f "$release/checksums.sha256.sig" ] || fail 'signing wrote no signature'
grep -Fqx "[ajo] gh release create $tag image.raw.bz2 admin.oci manifest.tsv inputs.lock checksums.sha256 checksums.sha256.sig --repo cristianfalcone/ajo-releases --title $tag --notes 'HostImage $tag'" \
	"$stdout_file" || fail 'signing printed no publish command'
run_release verify "$release"
[ "$release_status" -eq 0 ] || fail "a signed release did not verify: $(cat "$stderr_file")"
grep -Fqx "[ajo] verified $tag" "$stdout_file" || fail 'verify did not report the tag'
run_release sign "$release" "$key" first
expect_refusal 'signing a signed release' \
	"the release is already signed: $release/checksums.sha256.sig"
log 'signed release verification passed'

# Changed data: an asset, then the signed file itself.
cp "$release/image.raw.bz2" "$work/image"
printf 'other image\n' > "$release/image.raw.bz2"
run_release verify "$release"
expect_refusal 'a changed image' 'a release asset does not match checksums.sha256'
cp "$release/checksums.sha256" "$work/checksums"
sum=$(sha256sum "$release/image.raw.bz2")
awk -v line="${sum%% *}  $tag/image.raw.bz2" 'NR == 1 { print line; next } { print }' \
	"$work/checksums" > "$release/checksums.sha256"
run_release verify "$release"
expect_refusal 'rewritten checksums' 'the signature does not verify against allowed_signers'
cp "$work/image" "$release/image.raw.bz2"
cp "$work/checksums" "$release/checksums.sha256"
run_release verify "$release"
[ "$release_status" -eq 0 ] || fail 'the restored release did not verify'
log 'changed data refusal passed'

# A signature by the pinned key in another namespace.
wrong=hostimage-00000000000000aa
make_release "$wrong"
ssh-keygen -Y sign -f "$key" -n other "$release/checksums.sha256" \
	> /dev/null 2>&1 < /dev/null || fail 'cannot sign in another namespace'
run_release verify "$release"
expect_refusal 'another namespace' 'the signature does not verify against allowed_signers'
log 'wrong namespace refusal passed'

# A key allowed_signers does not pin signs nothing.
unpinned=hostimage-00000000000000bb
make_release "$unpinned"
run_release sign "$release" "$other_key" first
expect_refusal 'an unpinned key' 'the signature does not verify against allowed_signers'
[ ! -e "$release/checksums.sha256.sig" ] || fail 'an unpinned signature was left behind'
log 'unpinned key refusal passed'

# Signing checks the checksums before it signs.
changed=hostimage-00000000000000dd
make_release "$changed"
printf 'other image\n' > "$release/image.raw.bz2"
run_release sign "$release" "$key" first
expect_refusal 'signing a changed image' 'a release asset does not match checksums.sha256'
[ ! -e "$release/checksums.sha256.sig" ] || fail 'a changed release was signed'
log 'sign checksum refusal passed'

# Signed checksums that name another directory's assets: sha256sum -c alone
# would check that directory and pass.
copy=$work/out/hostimage-00000000000000cc
cp -R "$work/out/$tag" "$copy"
printf 'other image\n' > "$copy/image.raw.bz2"
run_release verify "$copy"
expect_refusal 'checksums of another directory' \
	'checksums.sha256 does not name the assets of hostimage-00000000000000cc'
log 'release directory binding passed'

# A manifest that names another release, whose checksums match: hosts of the
# image would record a tag other than the one it is published under.
renamed=hostimage-00000000000000ee
make_release "$renamed" hostimage-ffffffffffffffff
run_release sign "$release" "$key" first
expect_refusal 'signing a manifest of another release' \
	"manifest.tsv does not name the release $renamed"
[ ! -e "$release/checksums.sha256.sig" ] || fail 'a renamed release was signed'
ssh-keygen -Y sign -f "$key" -n ajo-release "$release/checksums.sha256" \
	> /dev/null 2>&1 < /dev/null || fail 'cannot sign the renamed release'
run_release verify "$release"
expect_refusal 'verifying a manifest of another release' \
	"manifest.tsv does not name the release $renamed"
log 'manifest tag binding passed'

# Clients order releases by source time: sign needs the previous release's
# manifest, and refuses a release that is not strictly later.
previous=$work/out/$tag/manifest.tsv
for epoch in 99 100; do
	early=hostimage-000000000000010$epoch
	make_release "$early" "$early" "$epoch"
	run_release sign "$release" "$key" "$previous"
	expect_refusal "a release at source time $epoch" \
		"source_date_epoch $epoch is not later than the previous release's 100"
	[ ! -e "$release/checksums.sha256.sig" ] || fail 'a release not later than the previous one was signed'
done
run_release sign "$release" "$key"
[ "$release_status" -eq 2 ] || fail 'signing without the previous manifest was not refused'
run_release sign "$release" "$key" "$work/missing.tsv"
expect_refusal 'a missing previous manifest' "the previous manifest is missing: $work/missing.tsv"
later=hostimage-00000000000001ff
make_release "$later" "$later" 101
run_release sign "$release" "$key" "$previous"
[ "$release_status" -eq 0 ] || fail "a later release was not signed: $(cat "$stderr_file")"
log 'release order passed'

# A directory directly under / has an empty parent, so the checksums would be
# checked from the working directory; /tmp stands in for such a release.
run_release verify /tmp
expect_refusal 'a release directly under /' 'release directory is directly under /: /tmp'
run_release sign /tmp "$key" first
expect_refusal 'signing a release directly under /' \
	'release directory is directly under /: /tmp'
log 'root parent refusal passed'
