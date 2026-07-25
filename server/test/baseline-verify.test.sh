#!/bin/sh
set -eu

export LC_ALL=C

log() {
	printf '[ajo] %s\n' "$*"
}

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	fail 'cannot resolve test directory'
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P) ||
	fail 'cannot resolve repository root'
contract=$script_dir/baseline-contract.tsv
verifier=$script_dir/baseline-verify.sh
release_tool=$repo_root/hostimage-release.sh
for required_file in "$contract" "$verifier" "$release_tool"; do
	[ -f "$required_file" ] && [ ! -L "$required_file" ] ||
		fail 'required baseline test input is unavailable'
done
for required_command in awk cmp cp find grep mkdir mktemp mv rm sh \
	sha256sum ssh-keygen stat
do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d "${TMPDIR:-/tmp}/ajo-baseline-verify.XXXXXX") ||
	fail 'cannot create test root'
case $test_root in
	*/ajo-baseline-verify.??????) ;;
	*) fail 'unexpected test root' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		*/ajo-baseline-verify.??????)
			rm -rf -- "$test_root" || cleanup_status=1
			;;
		*) cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

hash_file() {
	hash_line=$(sha256sum "$1") || return 1
	hash_value=${hash_line%% *}
	case $hash_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	[ "${#hash_value}" -eq 64 ] || return 1
	printf '%s\n' "$hash_value"
}

replace_value() {
	target=$1
	key=$2
	replacement=$3
	awk -F '\t' -v OFS='\t' -v key="$key" \
		-v replacement="$replacement" '
		$1 == key { $2 = replacement }
		{ print }
	' "$target" > "$target.tmp" ||
		fail 'cannot rewrite fixture value'
	mv "$target.tmp" "$target" ||
		fail 'cannot publish rewritten fixture value'
}

write_image_manifest() {
	target=$1
	artifact_hash=$2
	artifact_size=$3
	artifact_sha512=$4
	package_version=$5
	cat > "$target" <<EOF
format	ajo.hostimage.manifest/v1
profile	digitalocean
source_commit	aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
source_tree	bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
source_provenance	archive-declared
source_date_epoch	1
inputs_lock_sha256	$lock_hash
inputs_bundle	inputs.bundle
inputs_bundle_sha256	$bundle_hash
artifact	image.qcow2.bz2
artifact_size_bytes	$artifact_size
artifact_sha256	$artifact_hash
artifact_sha512	$artifact_sha512
rootfs_used_kib	100000
package_count	1
rootfs_tree_sha256	cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
builder_toolchain_sha256	eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
rootfs_tree_scope	gnu-tar-path-content-owner-mode-mtime-link-device-xattrs-acls
equivalence_basis	guest-visible-disk-bytes+rootfs_tree_sha256+extlinux_flags+manifest
nondeterministic_scope	qcow2-container+bzip2-representation
nondeterministic_field	artifact_size_bytes
nondeterministic_field	artifact_sha256
nondeterministic_field	artifact_sha512
extlinux_flags	----i---------
host_contract_ready	false
package	busybox-binsh	$package_version	x86_64
result	pass
EOF
}

write_metrics() {
	artifact_dir=$1
	cat > "$artifact_dir/metrics.tsv" <<'EOF'
schema	ajo.baseline.metrics.v2
metric	value	unit
artifact_source_bytes	15	bytes
artifact_qcow2_bytes	100000000	bytes
artifact_qcow2_allocated_bytes	90000000	bytes
artifact_qcow2_virtual_bytes	2147483648	bytes
artifact_b_source_bytes	15	bytes
artifact_b_qcow2_bytes	100000000	bytes
artifact_b_qcow2_allocated_bytes	90000000	bytes
artifact_b_qcow2_virtual_bytes	2147483648	bytes
filesystem_used_kib	100000	KiB
package_count	1	count
build_a_duration_ms	40000	ms
build_b_duration_ms	41000	ms
EOF
}

write_budgets() {
	artifact_dir=$1
	awk -F '\t' -v metrics="$artifact_dir/metrics.tsv" '
		FILENAME == metrics {
			if (FNR > 2)
				actual[$1] = $2
			next
		}
		$1 == "meta" && $2 == "budgets_schema" { schema = $3 }
		$1 == "metric" {
			count++
			name[count] = $2
			enforcement[$2] = $5
			comparator[$2] = $6
			limit[$2] = $7
		}
		END {
			print "schema\t" schema
			print "metric\tenforcement\tcomparator\tlimit\tactual\tresult"
			for (row = 1; row <= count; row++) {
				key = name[row]
				if (comparator[key] == "le")
					result = actual[key] <= limit[key] ? "pass" : "fail"
				else
					result = actual[key] >= limit[key] ? "pass" : "fail"
				if (enforcement[key] == "hard" && result == "fail")
					hard_failed = 1
				print key "\t" enforcement[key] "\t" comparator[key] \
					"\t" limit[key] "\t" actual[key] "\t" result
			}
			print "result\t" (hard_failed ? "fail" : "pass")
		}
	' "$artifact_dir/metrics.tsv" "$contract" \
		> "$artifact_dir/budgets.tsv" ||
		fail 'cannot write fixture budgets'
}

write_manifest() {
	artifact_dir=$1
	equivalence_status=$2
	artifact_a_hash=$3
	artifact_b_hash=$4
	contract_hash=$(hash_file "$contract") ||
		fail 'cannot hash baseline contract'
	cat > "$artifact_dir/manifest.tsv" <<EOF
schema	ajo.baseline.digitalocean.v4
contract_sha256	$contract_hash
source_commit	aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
source_tree	bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
provider	digitalocean
profile	ajo.baseline.digitalocean.phase5.v1
build_count	2
network_status	isolated
inputs_bundle_status	pass
release_status	pass
equivalence_status	$equivalence_status
guest_disk_status	byte-identical
artifact_a_sha256	$artifact_a_hash
artifact_b_sha256	$artifact_b_hash
inputs_bundle_sha256	$bundle_hash
inputs_lock_sha256	$lock_hash
rootfs_tree_sha256	cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
builder_toolchain_sha256	eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
rootfs_tree_scope	gnu-tar-path-content-owner-mode-mtime-link-device-xattrs-acls
repository_status	pass
build_status	pass
inspection_status	pass
cleanup_status	pass
budget_status	pass
result	pass
EOF
}

write_equivalence() {
	artifact_dir=$1
	artifact_comparison=$2
	manifest_comparison=$3
	cat > "$artifact_dir/equivalence.tsv" <<EOF
schema	ajo.baseline.equivalence.v1
release_leaf	ajo-digitalocean-fixture
inputs_lock	byte-identical
inputs_bundle	byte-identical
artifact	$artifact_comparison
manifest	$manifest_comparison
guest_disk	byte-identical
qemu_format	qcow2
qemu_virtual_size_bytes	2147483648
qemu_cluster_size_bytes	65536
allowed_difference	artifact_size_bytes
allowed_difference	artifact_sha256
allowed_difference	artifact_sha512
result	pass
EOF
}

seal_artifact() {
	artifact_dir=$1
	checksum_files=$(awk -F '\t' '
		$1 == "file" && $2 == "required" &&
		    $3 != "checksums.sha256" { print $3 }
	' "$contract") || fail 'cannot read fixture evidence set'
	: > "$artifact_dir/checksums.sha256"
	while IFS= read -r artifact_file || [ -n "$artifact_file" ]; do
		[ -n "$artifact_file" ] || continue
		(
			CDPATH='' cd -- "$artifact_dir"
			sha256sum "$artifact_file"
		) >> "$artifact_dir/checksums.sha256" ||
			fail 'cannot seal fixture evidence'
	done <<EOF
$checksum_files
EOF
	checksums_hash=$(hash_file "$artifact_dir/checksums.sha256") ||
		fail 'cannot hash fixture checksum index'
	cat > "$artifact_dir/commit.tsv" <<EOF
schema	ajo.baseline.commit.v1
result	pass
checksums_sha256	$checksums_hash
EOF
}

create_release() {
	artifact_dir=$1
	label=$2
	material_dir=$3
	sh "$release_tool" release-create \
		--output "$artifact_dir/release-$label" \
		--lock "$artifact_dir/inputs.lock" \
		--inputs-bundle "$material_dir/inputs.bundle" \
		--manifest "$artifact_dir/manifest-$label.tsv" \
		--image "$material_dir/image-$label.qcow2.bz2" \
		--key-id baseline \
		--trust "$trust_bundle" \
		--trust-signature "$trust_bundle.sig" \
		--roots "$roots_file" \
		--state-dir "$state_dir" \
		--high-water "$high_water" >/dev/null ||
		fail 'cannot create fixture release'
	sh "$release_tool" release-sign \
		--release "$artifact_dir/release-$label" \
		--trust "$trust_bundle" \
		--trust-signature "$trust_bundle.sig" \
		--roots "$roots_file" \
		--state-dir "$state_dir" \
		--high-water "$high_water" \
		--identity "$key_dir/release" \
		--signature "$artifact_dir/release-$label.sig" \
		--hash "$artifact_dir/release-$label.sha256" >/dev/null ||
		fail 'cannot sign fixture release'
}

fixture_counter=0
create_artifact() {
	artifact_dir=$1
	mode=$2
	package_version=${3:-1.37.0-r31}
	fixture_counter=$((fixture_counter + 1))
	material_dir=$test_root/material-$fixture_counter
	mkdir "$artifact_dir" "$material_dir" ||
		fail 'cannot initialize fixture artifact'
	cat > "$artifact_dir/inputs.lock" <<'EOF'
format	ajo.inputs.lock/v1
package	main	busybox-binsh	1.37.0-r31	noarch	busybox-binsh-1.37.0-r31.apk	https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/busybox-binsh-1.37.0-r31.apk	93f803ae5db6b729c0f66f4afba6e907ccc17d7d5f8b8c3d25bdb4636de2c48a	1571	sha256
EOF
	printf 'fixture bundle\n' > "$material_dir/inputs.bundle"
	lock_hash=$(hash_file "$artifact_dir/inputs.lock") ||
		fail 'cannot hash fixture lock'
	bundle_hash=$(hash_file "$material_dir/inputs.bundle") ||
		fail 'cannot hash fixture bundle'
	printf 'fixture image\n' > "$material_dir/image-a.qcow2.bz2"
	case $mode in
		byte)
			cp "$material_dir/image-a.qcow2.bz2" \
				"$material_dir/image-b.qcow2.bz2"
			artifact_comparison=byte-identical
			manifest_comparison=byte-identical
			equivalence_status=byte-identical
			;;
		structural)
			printf 'fixture image b\n' > "$material_dir/image-b.qcow2.bz2"
			artifact_comparison=not-byte-identical
			manifest_comparison=declared-differences-only
			equivalence_status='structural-equivalent'
			;;
		*) fail 'invalid fixture mode' ;;
	esac
	artifact_a_hash=$(hash_file "$material_dir/image-a.qcow2.bz2") ||
		fail 'cannot hash fixture image A'
	artifact_b_hash=$(hash_file "$material_dir/image-b.qcow2.bz2") ||
		fail 'cannot hash fixture image B'
	artifact_a_size=$(stat -c '%s' "$material_dir/image-a.qcow2.bz2") ||
		fail 'cannot size fixture image A'
	artifact_b_size=$(stat -c '%s' "$material_dir/image-b.qcow2.bz2") ||
		fail 'cannot size fixture image B'
	write_image_manifest "$artifact_dir/manifest-a.tsv" \
		"$artifact_a_hash" "$artifact_a_size" \
		aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
		"$package_version"
	write_image_manifest "$artifact_dir/manifest-b.tsv" \
		"$artifact_b_hash" "$artifact_b_size" \
		bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb \
		"$package_version"
	if [ "$mode" = byte ]; then
		cp "$artifact_dir/manifest-a.tsv" "$artifact_dir/manifest-b.tsv"
	fi
	write_manifest "$artifact_dir" "$equivalence_status" \
		"$artifact_a_hash" "$artifact_b_hash"
	write_metrics "$artifact_dir"
	replace_value "$artifact_dir/metrics.tsv" artifact_source_bytes \
		"$artifact_a_size"
	replace_value "$artifact_dir/metrics.tsv" artifact_b_source_bytes \
		"$artifact_b_size"
	write_budgets "$artifact_dir"
	write_equivalence "$artifact_dir" "$artifact_comparison" \
		"$manifest_comparison"
	for log_name in repository-check build-a build-b verify-a verify-b \
		qemu-img-a qemu-img-b qemu-img-compare
	do
		printf '[ajo] fixture %s\n' "$log_name" \
			> "$artifact_dir/$log_name.log"
	done
	cp "$roots_file" "$artifact_dir/release-roots"
	cp "$trust_bundle" "$artifact_dir/release-trust"
	cp "$trust_bundle.sig" "$artifact_dir/release-trust.sig"
	cp "$high_water" "$artifact_dir/release-high-water"
	create_release "$artifact_dir" a "$material_dir"
	create_release "$artifact_dir" b "$material_dir"
	seal_artifact "$artifact_dir"
}

snapshot_artifact() {
	artifact_dir=$1
	(
		CDPATH='' cd -- "$artifact_dir"
		for artifact_file in ./* ./.[!.]* ./..?*; do
			[ -e "$artifact_file" ] || [ -L "$artifact_file" ] || continue
			if [ -L "$artifact_file" ]; then
				printf 'link\t%s\n' "$artifact_file"
			elif [ -f "$artifact_file" ]; then
				sha256sum "$artifact_file"
			else
				printf 'other\t%s\n' "$artifact_file"
			fi
		done
	)
}

expect_prefixed_output() {
	description=$1
	output=$2
	if printf '%s\n' "$output" |
		grep -Ev '^\[ajo\]( |$)' >/dev/null
	then
		fail "$description emitted an unprefixed diagnostic"
	fi
}

passed=0
expect_accept() {
	description=$1
	artifact_dir=$2
	before=$(snapshot_artifact "$artifact_dir") ||
		fail "$description cannot snapshot fixture"
	if ! output=$(sh "$verifier" "$artifact_dir" 2>&1); then
		printf '%s\n' "$output" >&2
		fail "$description"
	fi
	expect_prefixed_output "$description" "$output"
	after=$(snapshot_artifact "$artifact_dir") ||
		fail "$description cannot resnapshot fixture"
	[ "$before" = "$after" ] ||
		fail "$description modified the artifact"
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$description"
}

expect_reject() {
	description=$1
	artifact_dir=$2
	before=$(snapshot_artifact "$artifact_dir") ||
		fail "$description cannot snapshot fixture"
	if output=$(sh "$verifier" "$artifact_dir" 2>&1); then
		printf '%s\n' "$output" >&2
		fail "$description"
	fi
	expect_prefixed_output "$description" "$output"
	after=$(snapshot_artifact "$artifact_dir") ||
		fail "$description cannot resnapshot fixture"
	[ "$before" = "$after" ] ||
		fail "$description modified the artifact"
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$description"
}

key_dir=$test_root/keys
state_dir=$test_root/state
mkdir "$key_dir" "$state_dir"
high_water_initial=$test_root/high-water-initial
printf '%s\n' \
	'schema=HostImageReleaseTrustHighWater/v1' \
	'sequence=0' \
	'trust_sha256=none' \
	'state_sha256=none' > "$high_water_initial"
for key_name in root-primary root-spare release; do
	ssh-keygen -q -t ed25519 -N '' -C ajo-baseline-test-only \
		-f "$key_dir/$key_name" ||
		fail 'cannot create fixture signing key'
done
roots_file=$test_root/release-roots
awk '{ print "primary namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-primary.pub" > "$roots_file"
awk '{ print "spare namespaces=\"ajo-hostimage-trust\" " $1 " " $2 }' \
	"$key_dir/root-spare.pub" >> "$roots_file"
trust_bundle=$test_root/release-trust
sh "$release_tool" trust-create \
	--output "$trust_bundle" \
	--sequence 1 \
	--previous-hash none \
	--root primary \
	--root spare \
	--release-key baseline "$key_dir/release.pub" 1 0 active >/dev/null ||
	fail 'cannot create fixture trust'
sh "$release_tool" trust-sign \
	--bundle "$trust_bundle" \
	--roots "$roots_file" \
	--identity "$key_dir/root-primary" \
	--root-id primary \
	--signature "$trust_bundle.sig" >/dev/null ||
	fail 'cannot sign fixture trust'
sh "$release_tool" trust-accept \
	--bundle "$trust_bundle" \
	--signature "$trust_bundle.sig" \
	--roots "$roots_file" \
	--root-id primary \
	--state-dir "$state_dir" \
	--high-water "$high_water_initial" \
	--next-high-water "$test_root/release-high-water" \
	--allowed-signers "$test_root/release-allowed" \
	--bootstrap >/dev/null ||
	fail 'cannot accept fixture trust'
high_water=$test_root/release-high-water

valid=$test_root/valid
create_artifact "$valid" byte
expect_accept 'accepts a complete byte-identical Phase 5 receipt' "$valid"

structural=$test_root/structural
create_artifact "$structural" structural
expect_accept 'accepts only the three declared manifest differences' \
	"$structural"

tampered=$test_root/tampered
cp -R "$valid" "$tampered"
printf 'tampered\n' >> "$tampered/build-a.log"
expect_reject 'rejects evidence changed after sealing' "$tampered"

extra=$test_root/extra
cp -R "$valid" "$extra"
printf 'unexpected\n' > "$extra/unexpected"
expect_reject 'rejects evidence outside the exact contract' "$extra"

hard_budget=$test_root/hard-budget
cp -R "$valid" "$hard_budget"
replace_value "$hard_budget/metrics.tsv" package_count 113
write_budgets "$hard_budget"
seal_artifact "$hard_budget"
expect_reject 'rejects an exceeded hard package budget' "$hard_budget"

monitor_budget=$test_root/monitor-budget
cp -R "$valid" "$monitor_budget"
replace_value "$monitor_budget/metrics.tsv" build_a_duration_ms 45001
write_budgets "$monitor_budget"
seal_artifact "$monitor_budget"
expect_accept 'accepts an honest monitor-only duration regression' \
	"$monitor_budget"

unexplained=$test_root/unexplained
cp -R "$structural" "$unexplained"
replace_value "$unexplained/manifest-b.tsv" package busybox-other
seal_artifact "$unexplained"
expect_reject 'rejects an unexplained structural difference' "$unexplained"

bad_signature=$test_root/bad-signature
cp -R "$valid" "$bad_signature"
printf 'invalid signature\n' > "$bad_signature/release-a.sig"
seal_artifact "$bad_signature"
expect_reject 'rejects a forged release signature' "$bad_signature"

bad_binding=$test_root/bad-binding
cp -R "$valid" "$bad_binding"
replace_value "$bad_binding/manifest.tsv" artifact_a_sha256 \
	dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
seal_artifact "$bad_binding"
expect_reject 'rejects a release artifact binding mismatch' "$bad_binding"

package_mismatch=$test_root/package-mismatch
create_artifact "$package_mismatch" byte 1.37.0-r32
expect_reject 'rejects a signed package inventory outside inputs.lock' \
	"$package_mismatch"

printf '1..%s\n' "$passed"
