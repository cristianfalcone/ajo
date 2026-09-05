#!/bin/sh
set -eu
export LC_ALL=C

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

log() {
	printf '[ajo] %s\n' "$*"
}

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	fail 'cannot resolve test directory'
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P) ||
	fail 'cannot resolve repository root'
subject=$repo_root/src/release.sh

[ -f "$subject" ] && [ ! -L "$subject" ] && [ -x "$subject" ] ||
	fail 'release.sh is not an executable regular file'
for required_command in awk chmod cp find grep mkdir mktemp rm sed sha256sum \
	ssh-keygen wc; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d /tmp/ajo-hostimage-release-test.XXXXXX) ||
	fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-hostimage-release-test.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		/tmp/ajo-hostimage-release-test.*)
			rm -rf -- "$test_root" || cleanup_status=1
			;;
		*)
			printf '%s\n' \
				'[ajo] [error] refusing to remove an unexpected test directory' >&2
			cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

stdout_file=$test_root/stdout
stderr_file=$test_root/stderr

for mode in release-create release-sign release-verify; do
	for option in --unknown --trust; do
		set +e
		"$subject" "$mode" "$option" > "$stdout_file" 2> "$stderr_file"
		status=$?
		set -e
		[ "$status" -eq 2 ] || fail "$mode accepted an unknown or incomplete option"
	done
done
for pair in 'release-create --identity' 'release-sign --lock' 'release-verify --output'; do
	set +e
	# The three literal pairs above contain exactly a command and an option.
	# shellcheck disable=SC2086
	"$subject" $pair unused > "$stdout_file" 2> "$stderr_file"
	status=$?
	set -e
	[ "$status" -eq 2 ] || fail 'release options crossed command modes'
done
log 'closed release option sets passed'

expect_failure() {
	failure_name=$1
	failure_pattern=$2
	shift 2
	: > "$stdout_file"
	: > "$stderr_file"
	set +e
	"$@" > "$stdout_file" 2> "$stderr_file"
	failure_status=$?
	set -e
	[ "$failure_status" -eq 1 ] ||
		fail "$failure_name: expected status 1, got $failure_status"
	[ ! -s "$stdout_file" ] ||
		fail "$failure_name: unexpected stdout"
	grep -F "$failure_pattern" "$stderr_file" >/dev/null ||
		fail "$failure_name: missing diagnostic: $failure_pattern"
	log "$failure_name passed"
}

key_dir=$test_root/keys
state_dir=$test_root/state
mkdir "$key_dir" "$state_dir"
chmod 0700 "$key_dir" "$state_dir"
high_water0=$test_root/high-water-0
printf '%s\n' \
	'schema=HostImageReleaseTrustHighWater/v1' \
	'sequence=0' \
	'trust_sha256=none' \
	'state_sha256=none' > "$high_water0"
for key_name in root-primary root-spare root-primary-2 root-spare-2 \
	old new unknown; do
	ssh-keygen -q -t ed25519 -N '' -C 'ajo-server-test-only' \
		-f "$key_dir/$key_name"
done

roots_file=$test_root/release-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" > "$roots_file"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare.pub" >> "$roots_file"

trust1=$test_root/trust-1
"$subject" trust-create \
	--output "$trust1" \
	--sequence 1 \
	--previous-hash none \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 0 active
"$subject" trust-sign \
	--bundle "$trust1" \
	--roots "$roots_file" \
	--identity "$key_dir/root-primary" \
	--root-id primary \
	--signature "$trust1.sig"
expect_failure 'release-root signing identity mismatch' \
	'signing identity does not match release root ID' \
	"$subject" trust-sign \
	--bundle "$trust1" \
	--roots "$roots_file" \
	--identity "$key_dir/root-spare" \
	--root-id primary \
	--signature "$test_root/trust-wrong-root.sig"

duplicate_roots=$test_root/duplicate-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" > "$duplicate_roots"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" >> "$duplicate_roots"
mkdir "$test_root/state-duplicate-roots"
expect_failure 'duplicate release roots' \
	'release roots must use distinct public keys' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$duplicate_roots" \
		--root-id primary \
		--state-dir "$test_root/state-duplicate-roots" \
		--high-water "$high_water0" \
		--next-high-water "$test_root/high-water-duplicate-roots" \
		--allowed-signers "$test_root/allowed-duplicate-roots" \
		--bootstrap

reused_roots=$test_root/reused-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/old.pub" > "$reused_roots"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare.pub" >> "$reused_roots"
cp "$trust1" "$test_root/trust-reused-root"
ssh-keygen -Y sign -f "$key_dir/old" -n ajo-hostimage-trust \
	"$test_root/trust-reused-root" >/dev/null 2>&1
mkdir "$test_root/state-reused-root"
expect_failure 'release root reused as signer' \
	'release root is reused as release signer: old' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$test_root/trust-reused-root.sig" \
	--roots "$reused_roots" \
		--root-id primary \
		--state-dir "$test_root/state-reused-root" \
		--high-water "$high_water0" \
		--next-high-water "$test_root/high-water-reused-root" \
		--allowed-signers "$test_root/allowed-reused-root" \
		--bootstrap

cp "$trust1" "$test_root/trust-wrong-namespace"
ssh-keygen -Y sign -f "$key_dir/root-primary" -n wrong-namespace \
	"$test_root/trust-wrong-namespace" >/dev/null 2>&1
mkdir "$test_root/state-wrong-namespace"
expect_failure 'wrong trust signature namespace' \
	'trust bundle signature is invalid' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$test_root/trust-wrong-namespace.sig" \
	--roots "$roots_file" \
		--root-id primary \
		--state-dir "$test_root/state-wrong-namespace" \
		--high-water "$high_water0" \
		--next-high-water "$test_root/high-water-wrong-namespace" \
		--allowed-signers "$test_root/allowed-wrong-namespace" \
		--bootstrap

sed 's/|active$/|active|/' "$trust1" > "$test_root/trust-trailing-field"
expect_failure 'non-canonical trust field' \
	'trust bundle is not canonical' \
	"$subject" trust-sign \
	--bundle "$test_root/trust-trailing-field" \
	--roots "$roots_file" \
	--identity "$key_dir/root-primary" \
	--root-id primary \
	--signature "$test_root/trust-trailing-field.sig"

mkdir "$test_root/state-conflict"
printf 'conflict\n' > "$test_root/allowed-conflict"
expect_failure 'trust state is committed last' \
	'release allowed signers output already exists with different content' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$roots_file" \
		--root-id primary \
		--state-dir "$test_root/state-conflict" \
		--high-water "$high_water0" \
		--next-high-water "$test_root/high-water-conflict" \
		--allowed-signers "$test_root/allowed-conflict" \
		--bootstrap
[ -z "$(find "$test_root/state-conflict" -type f)" ] ||
	fail 'failed trust acceptance committed state'

mkdir "$test_root/state-alias"
expect_failure 'trust output alias' \
	'release allowed signers must be outside trust state directory' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$roots_file" \
		--root-id primary \
		--state-dir "$test_root/state-alias" \
		--high-water "$high_water0" \
		--next-high-water "$test_root/high-water-alias" \
		--allowed-signers "$test_root/state-alias/allowed" \
		--bootstrap

"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$roots_file" \
	--root-id primary \
	--state-dir "$state_dir" \
	--high-water "$high_water0" \
	--next-high-water "$test_root/high-water-1" \
	--allowed-signers "$test_root/allowed-1" \
	--bootstrap
high_water1=$test_root/high-water-1
log 'genesis trust passed'

printf 'sealed lock\n' > "$test_root/inputs.lock"
printf 'image manifest\n' > "$test_root/manifest"
printf 'compressed image\n' > "$test_root/image.qcow2.bz2"

release1=$test_root/release-old
"$subject" release-create \
	--output "$release1" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2" \
	--key-id old \
	--trust "$trust1" \
	--trust-signature "$trust1.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water1"
expect_failure 'release output alias' \
	'HostImage release signature and hash paths must be different' \
	"$subject" release-sign \
	--release "$release1" \
	--trust "$trust1" \
	--trust-signature "$trust1.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water1" \
	--identity "$key_dir/old" \
	--signature "$test_root/release-alias" \
	--hash "$test_root/release-alias"
"$subject" release-sign \
	--release "$release1" \
	--trust "$trust1" \
	--trust-signature "$trust1.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water1" \
	--identity "$key_dir/old" \
	--signature "$release1.sig" \
	--hash "$release1.sha256"
"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust1" \
	--trust-signature "$trust1.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water1" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"
cp "$test_root/image.qcow2.bz2" "$test_root/tampered-image.qcow2.bz2"
printf 'tampered\n' >> "$test_root/tampered-image.qcow2.bz2"
expect_failure 'release artifact binding' \
	'HostImage artifact does not match HostImage release' \
	"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust1" \
	--trust-signature "$trust1.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water1" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/tampered-image.qcow2.bz2"
log 'generation 1 release passed'

trust1_hash=$(sha256sum "$trust1")
trust1_hash=${trust1_hash%% *}
expect_failure 'duplicate release key material' \
	'release key IDs must use distinct public keys' \
	"$subject" trust-create \
	--output "$test_root/trust-duplicate-release-key" \
	--sequence 2 \
	--previous-hash "$trust1_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 0 active \
	--release-key alias "$key_dir/old.pub" 2 0 active

changed_roots=$test_root/changed-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary-2.pub" > "$changed_roots"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare-2.pub" >> "$changed_roots"
trust2_root_change=$test_root/trust-2-root-change
"$subject" trust-create \
	--output "$trust2_root_change" \
	--sequence 2 \
	--previous-hash "$trust1_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 0 active \
	--release-key new "$key_dir/new.pub" 2 0 active
"$subject" trust-sign \
	--bundle "$trust2_root_change" \
	--roots "$changed_roots" \
	--identity "$key_dir/root-primary-2" \
	--root-id primary \
	--signature "$trust2_root_change.sig"
expect_failure 'silent release-root rotation' \
	'release roots changed without a re-bootstrap ceremony' \
	"$subject" trust-accept \
	--bundle "$trust2_root_change" \
	--signature "$trust2_root_change.sig" \
	--roots "$changed_roots" \
	--root-id primary \
	--state-dir "$state_dir" \
	--high-water "$high_water1" \
	--next-high-water "$test_root/high-water-root-change" \
	--allowed-signers "$test_root/allowed-root-change" \
	--previous-bundle "$trust1"

trust2=$test_root/trust-2
"$subject" trust-create \
	--output "$trust2" \
	--sequence 2 \
	--previous-hash "$trust1_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 0 active \
	--release-key new "$key_dir/new.pub" 2 0 active
"$subject" trust-sign \
	--bundle "$trust2" \
	--roots "$roots_file" \
	--identity "$key_dir/root-spare" \
	--root-id spare \
	--signature "$trust2.sig"
"$subject" trust-accept \
	--bundle "$trust2" \
	--signature "$trust2.sig" \
	--roots "$roots_file" \
	--root-id spare \
	--state-dir "$state_dir" \
	--high-water "$high_water1" \
	--next-high-water "$test_root/high-water-2" \
	--allowed-signers "$test_root/allowed-2" \
	--previous-bundle "$trust1"
high_water2=$test_root/high-water-2

release2=$test_root/release-new
"$subject" release-create \
	--output "$release2" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2" \
	--key-id new \
	--trust "$trust2" \
	--trust-signature "$trust2.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water2"
"$subject" release-sign \
	--release "$release2" \
	--trust "$trust2" \
	--trust-signature "$trust2.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water2" \
	--identity "$key_dir/new" \
	--signature "$release2.sig" \
	--hash "$release2.sha256"
"$subject" release-verify \
	--release "$release2" \
	--signature "$release2.sig" \
	--hash "$release2.sha256" \
	--trust "$trust2" \
	--trust-signature "$trust2.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water2" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"
log 'release signer rotation canary passed'

trust2_hash=$(sha256sum "$trust2")
trust2_hash=${trust2_hash%% *}
trust3=$test_root/trust-3
"$subject" trust-create \
	--output "$trust3" \
	--sequence 3 \
	--previous-hash "$trust2_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 3 retiring \
	--release-key new "$key_dir/new.pub" 2 0 active
"$subject" trust-sign \
	--bundle "$trust3" \
	--roots "$roots_file" \
	--identity "$key_dir/root-primary" \
	--root-id primary \
	--signature "$trust3.sig"

accept_trust3() {
	accept_state_dir=$1
	accept_next_high_water=$2
	accept_allowed_signers=$3
	"$subject" trust-accept \
		--bundle "$trust3" \
		--signature "$trust3.sig" \
		--roots "$roots_file" \
		--root-id primary \
		--state-dir "$accept_state_dir" \
		--high-water "$high_water2" \
		--next-high-water "$accept_next_high_water" \
		--allowed-signers "$accept_allowed_signers" \
		--previous-bundle "$trust2"
}

retry_seed_state=$test_root/state-retry-seed
retry_state=$test_root/state-retry
mkdir "$retry_seed_state" "$retry_state"
cp "$state_dir"/*.state "$retry_seed_state"
accept_trust3 "$retry_seed_state" \
	"$test_root/high-water-retry-seed" "$test_root/allowed-retry-seed"
cp "$state_dir"/*.state "$retry_state"
cp "$test_root/high-water-retry-seed" "$test_root/high-water-retry"
accept_trust3 "$retry_state" \
	"$test_root/high-water-retry" "$test_root/allowed-retry"
accept_trust3 "$retry_state" \
	"$test_root/high-water-retry" "$test_root/allowed-retry"
[ "$(find "$retry_state" -type f | wc -l)" -eq 3 ] ||
	fail 'trust retry did not converge on one append-only state'
log 'partial trust publication retry passed'

accept_trust3 "$state_dir" \
	"$test_root/high-water-3" "$test_root/allowed-3"
high_water3=$test_root/high-water-3

"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"
expect_failure 'lost signer cannot create a new release' \
	'retiring HostImage release signer cannot sign new releases' \
	"$subject" release-create \
	--output "$test_root/release-after-loss" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2" \
	--key-id old \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3"
log 'lost signer preserves only historical releases'

expect_failure 'stale trust' \
	'trust bundle is stale' \
	"$subject" trust-accept \
	--bundle "$trust2" \
	--signature "$trust2.sig" \
	--roots "$roots_file" \
	--root-id spare \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--next-high-water "$test_root/high-water-stale" \
	--allowed-signers "$test_root/allowed-stale"

trust4_fork=$test_root/trust-4-fork
"$subject" trust-create \
	--output "$trust4_fork" \
	--sequence 4 \
	--previous-hash "$trust2_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 3 retiring \
	--release-key new "$key_dir/new.pub" 2 0 active
"$subject" trust-sign \
	--bundle "$trust4_fork" \
	--roots "$roots_file" \
	--identity "$key_dir/root-primary" \
	--root-id primary \
	--signature "$trust4_fork.sig"
expect_failure 'forked trust' \
	'trust bundle previous hash is unknown' \
	"$subject" trust-accept \
	--bundle "$trust4_fork" \
	--signature "$trust4_fork.sig" \
	--roots "$roots_file" \
	--root-id primary \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--next-high-water "$test_root/high-water-fork" \
	--allowed-signers "$test_root/allowed-fork" \
	--previous-bundle "$trust3"

cp "$release1" "$test_root/wrong-namespace"
ssh-keygen -Y sign -f "$key_dir/old" -n wrong-namespace \
	"$test_root/wrong-namespace" >/dev/null 2>&1
expect_failure 'wrong signature namespace' \
	'HostImage release signature is invalid' \
	"$subject" release-verify \
	--release "$release1" \
	--signature "$test_root/wrong-namespace.sig" \
	--hash "$release1.sha256" \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"

sed 's/^key_id=old$/key_id=unknown/' "$release1" \
	> "$test_root/release-unknown"
unknown_hash=$(sha256sum "$test_root/release-unknown")
unknown_hash=${unknown_hash%% *}
printf '%s\n' \
	'schema=HostImageReleaseHash/v1' \
	"sha256=$unknown_hash" > "$test_root/release-unknown.sha256"
ssh-keygen -Y sign -f "$key_dir/unknown" -n ajo-hostimage \
	"$test_root/release-unknown" >/dev/null 2>&1
expect_failure 'unknown release signer' \
	'HostImage release signer is unknown' \
	"$subject" release-verify \
	--release "$test_root/release-unknown" \
	--signature "$test_root/release-unknown.sig" \
	--hash "$test_root/release-unknown.sha256" \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"

trust3_hash=$(sha256sum "$trust3")
trust3_hash=${trust3_hash%% *}
trust4=$test_root/trust-4
"$subject" trust-create \
	--output "$trust4" \
	--sequence 4 \
	--previous-hash "$trust3_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 3 retiring \
	--release-key new "$key_dir/new.pub" 2 0 revoked
"$subject" trust-sign \
	--bundle "$trust4" \
	--roots "$roots_file" \
	--identity "$key_dir/root-spare" \
	--root-id spare \
	--signature "$trust4.sig"
"$subject" trust-accept \
	--bundle "$trust4" \
	--signature "$trust4.sig" \
	--roots "$roots_file" \
	--root-id spare \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--next-high-water "$test_root/high-water-4" \
	--allowed-signers "$test_root/allowed-4" \
	--previous-bundle "$trust3"
high_water4=$test_root/high-water-4

expect_failure 'compromised signer quarantine' \
	'HostImage release signer is revoked' \
	"$subject" release-verify \
	--release "$release2" \
	--signature "$release2.sig" \
	--hash "$release2.sha256" \
	--trust "$trust4" \
	--trust-signature "$trust4.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water4" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"
"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust4" \
	--trust-signature "$trust4.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water4" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"

rewritten_state_dir=$test_root/state-rewritten
mkdir "$rewritten_state_dir"
chmod 0700 "$rewritten_state_dir"
cp "$state_dir"/*.state "$rewritten_state_dir"
rewritten_trust_hash=$(printf '%064d' 1)
sed "s/^trust_sha256=.*/trust_sha256=$rewritten_trust_hash/" \
	"$rewritten_state_dir/00000000000000000003.state" \
	> "$test_root/state-3-rewritten"
cp "$test_root/state-3-rewritten" \
	"$rewritten_state_dir/00000000000000000003.state"
rewritten_state_hash=$(sha256sum \
	"$rewritten_state_dir/00000000000000000003.state")
rewritten_state_hash=${rewritten_state_hash%% *}
sed \
	-e "s/^previous_hash=.*/previous_hash=$rewritten_trust_hash/" \
	-e "s/^previous_state_sha256=.*/previous_state_sha256=$rewritten_state_hash/" \
	"$rewritten_state_dir/00000000000000000004.state" \
	> "$test_root/state-4-rewritten"
cp "$test_root/state-4-rewritten" \
	"$rewritten_state_dir/00000000000000000004.state"
expect_failure 'durable high-water detects coherently rewritten trust history' \
	'durable trust high-water state hash does not match trust state history' \
	"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust4" \
	--trust-signature "$trust4.sig" \
	--roots "$roots_file" \
	--state-dir "$rewritten_state_dir" \
	--high-water "$high_water4" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"

truncated_state_dir=$test_root/state-truncated
mkdir "$truncated_state_dir"
chmod 0700 "$truncated_state_dir"
cp "$state_dir"/*.state "$truncated_state_dir"
rm "$truncated_state_dir/00000000000000000004.state"
expect_failure 'durable high-water detects truncated trust history' \
	'trust state history is truncated below durable high-water' \
	"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust4" \
	--trust-signature "$trust4.sig" \
	--roots "$roots_file" \
	--state-dir "$truncated_state_dir" \
	--high-water "$high_water4" \
	--lock "$test_root/inputs.lock" \
	--manifest "$test_root/manifest" \
	--image "$test_root/image.qcow2.bz2"

[ "$(find "$state_dir" -type f | wc -l)" -eq 4 ] ||
	fail 'trust state history is not append-only'
grep -F 'old namespaces="ajo-hostimage"' "$test_root/allowed-4" >/dev/null ||
	fail 'retiring signer is missing from operational allowed signers'
if grep -F 'new namespaces="ajo-hostimage"' "$test_root/allowed-4" >/dev/null; then
	fail 'revoked signer remains in operational allowed signers'
fi
log 'rotation, loss, compromise, namespace and anti-rollback passed'
