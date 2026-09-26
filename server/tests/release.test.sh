#!/bin/sh
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/release.sh

[ -f "$subject" ] && [ ! -L "$subject" ] && [ -x "$subject" ] ||
	fail 'release.sh is not an executable regular file'
for required_command in awk chmod cp find grep mkdir mktemp rm sed sha256sum \
	ssh-keygen wc; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

stdout_file=$work/stdout
stderr_file=$work/stderr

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

key_dir=$work/keys
state_dir=$work/state
mkdir "$key_dir" "$state_dir"
chmod 0700 "$key_dir" "$state_dir"
high_water0=$work/high-water-0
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

roots_file=$work/release-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" > "$roots_file"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare.pub" >> "$roots_file"

trust1=$work/trust-1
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
	--signature "$work/trust-wrong-root.sig"

duplicate_roots=$work/duplicate-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" > "$duplicate_roots"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" >> "$duplicate_roots"
mkdir "$work/state-duplicate-roots"
expect_failure 'duplicate release roots' \
	'release roots must use distinct public keys' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$duplicate_roots" \
		--root-id primary \
		--state-dir "$work/state-duplicate-roots" \
		--high-water "$high_water0" \
		--next-high-water "$work/high-water-duplicate-roots" \
		--allowed-signers "$work/allowed-duplicate-roots" \
		--bootstrap

reused_roots=$work/reused-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/old.pub" > "$reused_roots"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare.pub" >> "$reused_roots"
cp "$trust1" "$work/trust-reused-root"
ssh-keygen -Y sign -f "$key_dir/old" -n ajo-hostimage-trust \
	"$work/trust-reused-root" >/dev/null 2>&1
mkdir "$work/state-reused-root"
expect_failure 'release root reused as signer' \
	'release root is reused as release signer: old' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$work/trust-reused-root.sig" \
	--roots "$reused_roots" \
		--root-id primary \
		--state-dir "$work/state-reused-root" \
		--high-water "$high_water0" \
		--next-high-water "$work/high-water-reused-root" \
		--allowed-signers "$work/allowed-reused-root" \
		--bootstrap

cp "$trust1" "$work/trust-wrong-namespace"
ssh-keygen -Y sign -f "$key_dir/root-primary" -n wrong-namespace \
	"$work/trust-wrong-namespace" >/dev/null 2>&1
mkdir "$work/state-wrong-namespace"
expect_failure 'wrong trust signature namespace' \
	'trust bundle signature is invalid' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$work/trust-wrong-namespace.sig" \
	--roots "$roots_file" \
		--root-id primary \
		--state-dir "$work/state-wrong-namespace" \
		--high-water "$high_water0" \
		--next-high-water "$work/high-water-wrong-namespace" \
		--allowed-signers "$work/allowed-wrong-namespace" \
		--bootstrap

sed 's/|active$/|active|/' "$trust1" > "$work/trust-trailing-field"
expect_failure 'non-canonical trust field' \
	'trust bundle is not canonical' \
	"$subject" trust-sign \
	--bundle "$work/trust-trailing-field" \
	--roots "$roots_file" \
	--identity "$key_dir/root-primary" \
	--root-id primary \
	--signature "$work/trust-trailing-field.sig"

mkdir "$work/state-conflict"
printf 'conflict\n' > "$work/allowed-conflict"
expect_failure 'trust state is committed last' \
	'release allowed signers output already exists with different content' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$roots_file" \
		--root-id primary \
		--state-dir "$work/state-conflict" \
		--high-water "$high_water0" \
		--next-high-water "$work/high-water-conflict" \
		--allowed-signers "$work/allowed-conflict" \
		--bootstrap
[ -z "$(find "$work/state-conflict" -type f)" ] ||
	fail 'failed trust acceptance committed state'

mkdir "$work/state-alias"
expect_failure 'trust output alias' \
	'release allowed signers must be outside trust state directory' \
	"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$roots_file" \
		--root-id primary \
		--state-dir "$work/state-alias" \
		--high-water "$high_water0" \
		--next-high-water "$work/high-water-alias" \
		--allowed-signers "$work/state-alias/allowed" \
		--bootstrap

"$subject" trust-accept \
	--bundle "$trust1" \
	--signature "$trust1.sig" \
	--roots "$roots_file" \
	--root-id primary \
	--state-dir "$state_dir" \
	--high-water "$high_water0" \
	--next-high-water "$work/high-water-1" \
	--allowed-signers "$work/allowed-1" \
	--bootstrap
high_water1=$work/high-water-1
log 'genesis trust passed'

printf 'sealed lock\n' > "$work/inputs.lock"
printf 'image manifest\n' > "$work/manifest"
printf 'compressed image\n' > "$work/image.qcow2.bz2"

release1=$work/release-old
"$subject" release-create \
	--output "$release1" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2" \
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
	--signature "$work/release-alias" \
	--hash "$work/release-alias"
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
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"
cp "$work/image.qcow2.bz2" "$work/tampered-image.qcow2.bz2"
printf 'tampered\n' >> "$work/tampered-image.qcow2.bz2"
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
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/tampered-image.qcow2.bz2"
log 'generation 1 release passed'

trust1_hash=$(sha256sum "$trust1")
trust1_hash=${trust1_hash%% *}
expect_failure 'duplicate release key material' \
	'release key IDs must use distinct public keys' \
	"$subject" trust-create \
	--output "$work/trust-duplicate-release-key" \
	--sequence 2 \
	--previous-hash "$trust1_hash" \
	--root primary \
	--root spare \
	--release-key old "$key_dir/old.pub" 1 0 active \
	--release-key alias "$key_dir/old.pub" 2 0 active

changed_roots=$work/changed-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary-2.pub" > "$changed_roots"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare-2.pub" >> "$changed_roots"
trust2_root_change=$work/trust-2-root-change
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
	--next-high-water "$work/high-water-root-change" \
	--allowed-signers "$work/allowed-root-change" \
	--previous-bundle "$trust1"

trust2=$work/trust-2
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
	--next-high-water "$work/high-water-2" \
	--allowed-signers "$work/allowed-2" \
	--previous-bundle "$trust1"
high_water2=$work/high-water-2

release2=$work/release-new
"$subject" release-create \
	--output "$release2" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2" \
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
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"
log 'release signer rotation canary passed'

trust2_hash=$(sha256sum "$trust2")
trust2_hash=${trust2_hash%% *}
trust3=$work/trust-3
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

retry_seed_state=$work/state-retry-seed
retry_state=$work/state-retry
mkdir "$retry_seed_state" "$retry_state"
cp "$state_dir"/*.state "$retry_seed_state"
accept_trust3 "$retry_seed_state" \
	"$work/high-water-retry-seed" "$work/allowed-retry-seed"
cp "$state_dir"/*.state "$retry_state"
cp "$work/high-water-retry-seed" "$work/high-water-retry"
accept_trust3 "$retry_state" \
	"$work/high-water-retry" "$work/allowed-retry"
accept_trust3 "$retry_state" \
	"$work/high-water-retry" "$work/allowed-retry"
[ "$(find "$retry_state" -type f | wc -l)" -eq 3 ] ||
	fail 'trust retry did not converge on one append-only state'
log 'partial trust publication retry passed'

accept_trust3 "$state_dir" \
	"$work/high-water-3" "$work/allowed-3"
high_water3=$work/high-water-3

"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"
expect_failure 'lost signer cannot create a new release' \
	'retiring HostImage release signer cannot sign new releases' \
	"$subject" release-create \
	--output "$work/release-after-loss" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2" \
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
	--next-high-water "$work/high-water-stale" \
	--allowed-signers "$work/allowed-stale"

trust4_fork=$work/trust-4-fork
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
	--next-high-water "$work/high-water-fork" \
	--allowed-signers "$work/allowed-fork" \
	--previous-bundle "$trust3"

cp "$release1" "$work/wrong-namespace"
ssh-keygen -Y sign -f "$key_dir/old" -n wrong-namespace \
	"$work/wrong-namespace" >/dev/null 2>&1
expect_failure 'wrong signature namespace' \
	'HostImage release signature is invalid' \
	"$subject" release-verify \
	--release "$release1" \
	--signature "$work/wrong-namespace.sig" \
	--hash "$release1.sha256" \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"

sed 's/^key_id=old$/key_id=unknown/' "$release1" \
	> "$work/release-unknown"
unknown_hash=$(sha256sum "$work/release-unknown")
unknown_hash=${unknown_hash%% *}
printf '%s\n' \
	'schema=HostImageReleaseHash/v1' \
	"sha256=$unknown_hash" > "$work/release-unknown.sha256"
ssh-keygen -Y sign -f "$key_dir/unknown" -n ajo-hostimage \
	"$work/release-unknown" >/dev/null 2>&1
expect_failure 'unknown release signer' \
	'HostImage release signer is unknown' \
	"$subject" release-verify \
	--release "$work/release-unknown" \
	--signature "$work/release-unknown.sig" \
	--hash "$work/release-unknown.sha256" \
	--trust "$trust3" \
	--trust-signature "$trust3.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water3" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"

trust3_hash=$(sha256sum "$trust3")
trust3_hash=${trust3_hash%% *}
trust4=$work/trust-4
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
	--next-high-water "$work/high-water-4" \
	--allowed-signers "$work/allowed-4" \
	--previous-bundle "$trust3"
high_water4=$work/high-water-4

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
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"
"$subject" release-verify \
	--release "$release1" \
	--signature "$release1.sig" \
	--hash "$release1.sha256" \
	--trust "$trust4" \
	--trust-signature "$trust4.sig" \
	--roots "$roots_file" \
	--state-dir "$state_dir" \
	--high-water "$high_water4" \
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"

rewritten_state_dir=$work/state-rewritten
mkdir "$rewritten_state_dir"
chmod 0700 "$rewritten_state_dir"
cp "$state_dir"/*.state "$rewritten_state_dir"
rewritten_trust_hash=$(printf '%064d' 1)
sed "s/^trust_sha256=.*/trust_sha256=$rewritten_trust_hash/" \
	"$rewritten_state_dir/00000000000000000003.state" \
	> "$work/state-3-rewritten"
cp "$work/state-3-rewritten" \
	"$rewritten_state_dir/00000000000000000003.state"
rewritten_state_hash=$(sha256sum \
	"$rewritten_state_dir/00000000000000000003.state")
rewritten_state_hash=${rewritten_state_hash%% *}
sed \
	-e "s/^previous_hash=.*/previous_hash=$rewritten_trust_hash/" \
	-e "s/^previous_state_sha256=.*/previous_state_sha256=$rewritten_state_hash/" \
	"$rewritten_state_dir/00000000000000000004.state" \
	> "$work/state-4-rewritten"
cp "$work/state-4-rewritten" \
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
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"

truncated_state_dir=$work/state-truncated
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
	--lock "$work/inputs.lock" \
	--manifest "$work/manifest" \
	--image "$work/image.qcow2.bz2"

[ "$(find "$state_dir" -type f | wc -l)" -eq 4 ] ||
	fail 'trust state history is not append-only'
grep -F 'old namespaces="ajo-hostimage"' "$work/allowed-4" >/dev/null ||
	fail 'retiring signer is missing from operational allowed signers'
if grep -F 'new namespaces="ajo-hostimage"' "$work/allowed-4" >/dev/null; then
	fail 'revoked signer remains in operational allowed signers'
fi
log 'rotation, loss, compromise, namespace and anti-rollback passed'
