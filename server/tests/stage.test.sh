#!/bin/sh
# Contract test for stage-engine.sh: every refusal names its reason and
# changes nothing, and a verified release replaces the OCI base engine and
# the canary toolchain with the released bytes.
set -eu
export LC_ALL=C

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P)
subject=$script_dir/../stage-engine.sh

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

fail() {
	error "$*"
	exit 1
}

[ -f "$subject" ] || fail 'stage-engine.sh is unavailable'

temp=$(mktemp -d) || fail 'cannot create test directory'
trap 'rm -rf "$temp"' EXIT HUP INT TERM

pin=quickjs-ng-0.0.0-test-only
world=$temp/world
mkdir -p "$world/.oci/base" "$world/ai/canary/bin"
printf 'FROM scratch\n' > "$world/.oci/base/Containerfile"
printf 'old engine\n' > "$world/.oci/base/ajo-engine"
printf 'old engine\n' > "$world/ai/canary/bin/ajo-engine"
printf 'old compiler\n' > "$world/ai/canary/bin/ajo-engine-compiler"

release_dir=$temp/release/ajo-engine-$pin
mkdir -p "$release_dir"
printf 'fake engine embedding %s\n' "$pin" > "$release_dir/ajo-engine"
printf 'fake compiler embedding %s\n' "$pin" > "$release_dir/ajo-engine-compiler"
printf '%s\n' "$pin" > "$release_dir/PIN"
(cd "$release_dir" && sha256sum ajo-engine ajo-engine-compiler PIN > SHA256SUMS)
(cd "$temp/release" && tar -czf "$temp/good.tar.gz" "ajo-engine-$pin")

world_unchanged() {
	label=$1
	printf 'old engine\n' | cmp -s - "$world/.oci/base/ajo-engine" || fail "$label replaced the OCI engine"
	printf 'old engine\n' | cmp -s - "$world/ai/canary/bin/ajo-engine" || fail "$label replaced the canary engine"
	printf 'old compiler\n' | cmp -s - "$world/ai/canary/bin/ajo-engine-compiler" || fail "$label replaced the canary compiler"
}

expect_refusal() {
	label=$1
	expected=$2
	shift 2
	if AJO_STAGE_ROOT=$world sh "$subject" "$@" > "$temp/stdout" 2> "$temp/stderr"; then
		fail "$label was accepted"
	else
		status=$?
	fi
	[ "$status" -eq 1 ] || fail "$label exited $status instead of 1"
	[ -s "$temp/stderr" ] || fail "$label had no error message"
	grep -F "$expected" "$temp/stderr" > /dev/null || {
		cat "$temp/stderr" >&2
		fail "$label refused for the wrong reason"
	}
	world_unchanged "$label"
}

expect_refusal 'missing tarball' 'release tarball is unavailable' "$temp/absent.tar.gz"

tampered_dir=$temp/tampered/ajo-engine-$pin
mkdir -p "$tampered_dir"
cp "$release_dir/ajo-engine-compiler" "$tampered_dir/ajo-engine-compiler"
cp "$release_dir/PIN" "$tampered_dir/PIN"
cp "$release_dir/SHA256SUMS" "$tampered_dir/SHA256SUMS"
printf 'tampered engine embedding %s\n' "$pin" > "$tampered_dir/ajo-engine"
(cd "$temp/tampered" && tar -czf "$temp/tampered.tar.gz" "ajo-engine-$pin")
expect_refusal 'tampered engine' 'release checksums do not verify' "$temp/tampered.tar.gz"

unpinned_dir=$temp/unpinned/ajo-engine-$pin
mkdir -p "$unpinned_dir"
printf 'fake engine embedding nothing\n' > "$unpinned_dir/ajo-engine"
cp "$release_dir/ajo-engine-compiler" "$unpinned_dir/ajo-engine-compiler"
cp "$release_dir/PIN" "$unpinned_dir/PIN"
(cd "$unpinned_dir" && sha256sum ajo-engine ajo-engine-compiler PIN > SHA256SUMS)
(cd "$temp/unpinned" && tar -czf "$temp/unpinned.tar.gz" "ajo-engine-$pin")
expect_refusal 'unpinned engine' 'ajo-engine does not embed pin' "$temp/unpinned.tar.gz"

if ! AJO_STAGE_ROOT=$world sh "$subject" "$temp/good.tar.gz" > "$temp/stdout" 2> "$temp/stderr"; then
	cat "$temp/stderr" >&2
	fail 'verified release was refused'
fi
grep -F "staged engine pin $pin" "$temp/stdout" > /dev/null || fail 'staging did not report the pin'
[ -s "$release_dir/ajo-engine" ] && [ -s "$world/.oci/base/ajo-engine" ] || fail 'staged engine files are empty'
cmp -s "$release_dir/ajo-engine" "$world/.oci/base/ajo-engine" || fail 'OCI engine is not the released bytes'
cmp -s "$release_dir/ajo-engine" "$world/ai/canary/bin/ajo-engine" || fail 'canary engine is not the released bytes'
cmp -s "$release_dir/ajo-engine-compiler" "$world/ai/canary/bin/ajo-engine-compiler" || fail 'canary compiler is not the released bytes'

printf '[ajo] %s\n' 'stage-engine contract tests passed'
