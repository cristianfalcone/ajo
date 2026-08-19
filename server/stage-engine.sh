#!/bin/sh
# Stage a released engine pair into this repo: .oci/base/ajo-engine (the
# production image input) and ai/canary/bin (the local toolchain). Both are
# replaced only after the release's checksums verify and both binaries embed
# the release pin; a refused tarball changes nothing.
# Usage: ./stage-engine.sh <ajo-engine-<pin>.tar.gz>
set -eu
export LC_ALL=C

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

fail() {
	error "$*"
	exit 1
}

[ "$#" -eq 1 ] || fail 'usage: ./stage-engine.sh <release-tarball>'
tarball=$1
[ -f "$tarball" ] || fail "release tarball is unavailable: $tarball"

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
root=$(CDPATH='' cd -- "${AJO_STAGE_ROOT:-$script_dir}" && pwd -P) || fail 'cannot resolve stage root'
[ -f "$root/.oci/base/Containerfile" ] || fail "stage root has no .oci/base context: $root"

temp=$(mktemp -d) || fail 'cannot create staging directory'
trap 'rm -rf "$temp"' EXIT HUP INT TERM

tar -xzf "$tarball" -C "$temp" || fail 'cannot extract release tarball'
set -- "$temp"/ajo-engine-*
[ "$#" -eq 1 ] && [ -d "$1" ] || fail 'release must contain exactly one ajo-engine-<pin> directory'
release=$1

for name in ajo-engine ajo-engine-compiler PIN SHA256SUMS; do
	[ -f "$release/$name" ] || fail "release is missing $name"
done
(cd "$release" && sha256sum -c SHA256SUMS > /dev/null 2>&1) || fail 'release checksums do not verify'
pin=$(cat "$release/PIN")
[ -n "$pin" ] || fail 'release pin is empty'
grep -aq "$pin" "$release/ajo-engine" || fail "ajo-engine does not embed pin $pin"
grep -aq "$pin" "$release/ajo-engine-compiler" || fail "ajo-engine-compiler does not embed pin $pin"

mkdir -p "$root/ai/canary/bin"
for target in "$root/.oci/base/ajo-engine" "$root/ai/canary/bin/ajo-engine"; do
	cp "$release/ajo-engine" "$target.staging"
	chmod 755 "$target.staging"
	mv -f "$target.staging" "$target"
done
cp "$release/ajo-engine-compiler" "$root/ai/canary/bin/ajo-engine-compiler.staging"
chmod 755 "$root/ai/canary/bin/ajo-engine-compiler.staging"
mv -f "$root/ai/canary/bin/ajo-engine-compiler.staging" "$root/ai/canary/bin/ajo-engine-compiler"

printf '[ajo] staged engine pin %s\n' "$pin"
sed 's/^/[ajo] staged /' "$release/SHA256SUMS"
