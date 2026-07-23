#!/bin/sh
set -eu

export LC_ALL=C

fail() {
	printf 'not ok - %s\n' "$1" >&2
	exit 1
}

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	fail 'resolves the test directory'
contract=$script_dir/baseline-contract.tsv
verifier=$script_dir/baseline-verify.sh

fixture_root=$(mktemp -d "${TMPDIR:-/tmp}/ajo-baseline-verify.XXXXXX") ||
	fail 'creates the fixture root'
trap 'rm -rf "$fixture_root"' EXIT HUP INT TERM

passed=0

hash_file() {
	hash_output=$(sha256sum "$1") || return 1
	hash_value=${hash_output%% *}
	case $hash_value in
		*[!0-9a-f]*) return 1 ;;
	esac
	[ "${#hash_value}" -eq 64 ] || return 1
	printf '%s\n' "$hash_value"
}

write_manifest() {
	artifact_dir=$1
	contract_sha256=$(hash_file "$contract") ||
		fail 'hashes the fixture contract'
	cat >"$artifact_dir/manifest.tsv" <<EOF
schema	ajo.baseline.digitalocean.v3
contract_sha256	$contract_sha256
source_commit	aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
source_tree	bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
provider	digitalocean
profile	ajo.baseline.digitalocean.phase2.v1
memory_mib	512
cpu_count	1
qemu_machine	q35
qemu_acceleration	kvm
artifact_source_sha256	cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
artifact_qcow2_sha256	dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
repository_status	pass
build_status	pass
boot_status	pass
first_boot_status	pass
guest_metrics_status	pass
workload_status	pass
nginx_status	pass
cleanup_status	pass
budget_status	pass
result	pass
EOF
}

write_metrics() {
	artifact_dir=$1
	cat >"$artifact_dir/metrics.tsv" <<'EOF'
schema	ajo.baseline.metrics.v1
metric	value	unit
artifact_source_bytes	90000000	bytes
artifact_qcow2_bytes	190000000	bytes
artifact_qcow2_allocated_bytes	180000000	bytes
artifact_qcow2_virtual_bytes	2147483648	bytes
filesystem_used_kib	180000	KiB
filesystem_reserved_kib	65536	KiB
package_count	100	count
package_installed_bytes	170000000	bytes
process_rss_sum_kib	65000	KiB
openrc_runlevel_link_count	15	count
openrc_enabled_service_count	13	count
openrc_started_service_count	11	count
build_duration_ms	40000	ms
ssh_ready_duration_ms	9000	ms
bootstrap_ready_duration_ms	9000	ms
podman_pull_duration_ms	25000	ms
podman_start_duration_ms	900	ms
nginx_total_ms	400	ms
nginx_mean_us	4000	us
nginx_requests_per_second	250	requests_per_second
EOF
}

write_budgets() {
	artifact_dir=$1
	awk -F '\t' -v contract="$contract" '
		FILENAME == contract {
			if ($1 == "meta" && $2 == "budgets_schema")
				schema = $3
			if ($1 == "metric") {
				count++
				name[count] = $2
				enforcement[$2] = $5
				comparator[$2] = $6
				limit[$2] = $7
			}
			next
		}
		FNR > 2 {
			actual[$1] = $2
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
				print key "\t" enforcement[key] "\t" comparator[key] \
					"\t" limit[key] "\t" actual[key] "\t" result
			}
			print "result\tpass"
		}
	' "$contract" "$artifact_dir/metrics.tsv" >"$artifact_dir/budgets.tsv" ||
		fail 'writes fixture budgets'
}

write_evidence() {
	artifact_dir=$1
	printf 'repository check fixture\n' \
		>"$artifact_dir/repository-check.log" || return 1
	printf 'build fixture\n' >"$artifact_dir/build.log" || return 1
	printf 'qemu fixture\n' >"$artifact_dir/qemu.log" || return 1
	printf 'schema=ajo.metrics.host.v2\nfixture\n' \
		>"$artifact_dir/builder-metrics.txt" || return 1
	cat >"$artifact_dir/guest-metrics.tsv" <<'EOF' || return 1
schema	ajo.metrics.guest.v1
memory_total_kib	500000
filesystem_total_kib	2000000
filesystem_used_kib	180000
filesystem_available_kib	1754464
filesystem_reserved_kib	65536
package_count	100
package_installed_bytes	170000000
process_sampled_count	20
process_skipped_count	0
process_rss_sum_kib	65000
process_excluded_count	2
openrc_runlevel_link_count	15
openrc_enabled_service_count	13
openrc_started_service_count	11
EOF
	cat >"$artifact_dir/workload.tsv" <<'EOF' || return 1
schema	ajo.baseline.workload.v1
reference	docker.io/library/alpine@sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528
expected_digest	sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528
resolved_digest	sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528
pull_timeout_seconds	600
pull_status	pass
pull_duration_ms	25000
start_timeout_seconds	120
start_status	pass
start_duration_ms	900
EOF
	printf 'fixture\n' >"$artifact_dir/apk-installed.txt" || return 1
	printf 'fixture\n' >"$artifact_dir/processes.txt" || return 1
	printf 'fixture\n' >"$artifact_dir/services.txt" || return 1
	printf 'fixture\n' >"$artifact_dir/world.txt" || return 1
}

seal_artifact() {
	artifact_dir=$1
	(
		CDPATH='' cd -- "$artifact_dir" || exit 1
		checksum_files=$(awk -F '\t' '
			$1 == "file" && $2 == "required" &&
			    $3 != "checksums.sha256" {
				print $3
			}
		' "$contract") || exit 1
		: >checksums.sha256 || exit 1
		while IFS= read -r artifact_file; do
			[ -n "$artifact_file" ] || continue
			sha256sum "$artifact_file" >>checksums.sha256 || exit 1
		done <<EOF
$checksum_files
EOF
		checksums_sha256=$(hash_file checksums.sha256) || exit 1
		printf 'schema\tajo.baseline.commit.v1\n' >commit.tsv || exit 1
		printf 'result\tpass\n' >>commit.tsv || exit 1
		printf 'checksums_sha256\t%s\n' "$checksums_sha256" \
			>>commit.tsv || exit 1
	) || fail 'seals the fixture artifact'
}

create_artifact() {
	artifact_dir=$1
	mkdir "$artifact_dir" || fail 'creates a fixture artifact'
	write_manifest "$artifact_dir" || fail 'writes the fixture manifest'
	write_metrics "$artifact_dir" || fail 'writes fixture metrics'
	write_budgets "$artifact_dir" || fail 'writes fixture budgets'
	write_evidence "$artifact_dir" || fail 'writes fixture evidence'
	seal_artifact "$artifact_dir" || fail 'seals the fixture artifact'
}

replace_value() {
	artifact_file=$1
	key=$2
	replacement=$3
	awk -F '\t' -v OFS='\t' -v key="$key" -v replacement="$replacement" '
		$1 == key { $2 = replacement }
		{ print }
	' "$artifact_file" >"$artifact_file.tmp" ||
		fail 'rewrites a fixture value'
	mv "$artifact_file.tmp" "$artifact_file" ||
		fail 'installs a rewritten fixture value'
}

replace_key() {
	artifact_file=$1
	key=$2
	replacement=$3
	awk -F '\t' -v OFS='\t' -v key="$key" -v replacement="$replacement" '
		$1 == key { $1 = replacement }
		{ print }
	' "$artifact_file" >"$artifact_file.tmp" ||
		fail 'rewrites a fixture key'
	mv "$artifact_file.tmp" "$artifact_file" ||
		fail 'installs a rewritten fixture key'
}

snapshot_artifact() {
	artifact_dir=$1
	(
		CDPATH='' cd -- "$artifact_dir" || exit 1
		for artifact_file in ./* ./.[!.]* ./..?*; do
			[ -e "$artifact_file" ] || [ -L "$artifact_file" ] || continue
			if [ -L "$artifact_file" ]; then
				printf 'symlink\t%s\t' "$artifact_file" || exit 1
				sha256sum "$artifact_file" || exit 1
			elif [ -f "$artifact_file" ]; then
				printf 'file\t' || exit 1
				sha256sum "$artifact_file" || exit 1
			elif [ -d "$artifact_file" ]; then
				printf 'directory\t%s\n' "$artifact_file" || exit 1
			else
				printf 'other\t%s\n' "$artifact_file" || exit 1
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
		fail "$description (found an unprefixed diagnostic)"
	fi
}

expect_accept() {
	description=$1
	artifact_dir=$2
	before=$(snapshot_artifact "$artifact_dir") ||
		fail "$description (cannot snapshot artifact)"
	if ! output=$(sh "$verifier" "$artifact_dir" 2>&1); then
		printf '%s\n' "$output" >&2
		fail "$description"
	fi
	expect_prefixed_output "$description" "$output"
	after=$(snapshot_artifact "$artifact_dir") ||
		fail "$description (cannot resnapshot artifact)"
	[ "$before" = "$after" ] || fail "$description (artifact was modified)"
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$description"
}

expect_reject() {
	description=$1
	artifact_dir=$2
	before=$(snapshot_artifact "$artifact_dir") ||
		fail "$description (cannot snapshot artifact)"
	if output=$(sh "$verifier" "$artifact_dir" 2>&1); then
		printf '%s\n' "$output" >&2
		fail "$description"
	fi
	expect_prefixed_output "$description" "$output"
	after=$(snapshot_artifact "$artifact_dir") ||
		fail "$description (cannot resnapshot artifact)"
	[ "$before" = "$after" ] || fail "$description (artifact was modified)"
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$description"
}

valid_artifact=$fixture_root/valid
create_artifact "$valid_artifact"
expect_accept 'accepts a complete v3 artifact without modifying it' "$valid_artifact"

newline_artifact="$fixture_root/newline
artifact"
cp -R "$valid_artifact" "$newline_artifact"
expect_reject 'rejects an artifact path that could forge log lines' \
	"$newline_artifact"

contract_mismatch=$fixture_root/contract-mismatch
cp -R "$valid_artifact" "$contract_mismatch"
replace_value "$contract_mismatch/manifest.tsv" contract_sha256 \
	eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
seal_artifact "$contract_mismatch"
expect_reject 'rejects an artifact produced from another contract' \
	"$contract_mismatch"

extra_file=$fixture_root/extra-file
cp -R "$valid_artifact" "$extra_file"
printf 'not part of the contract\n' >"$extra_file/unexpected.txt"
expect_reject 'rejects files outside the exact artifact contract' "$extra_file"

invalid_metric=$fixture_root/invalid-metric
cp -R "$valid_artifact" "$invalid_metric"
replace_value "$invalid_metric/metrics.tsv" package_count not-a-number
seal_artifact "$invalid_metric"
expect_reject 'rejects a metric value with the wrong public type' \
	"$invalid_metric"

hard_budget=$fixture_root/hard-budget
cp -R "$valid_artifact" "$hard_budget"
replace_value "$hard_budget/metrics.tsv" package_count 113
write_budgets "$hard_budget"
seal_artifact "$hard_budget"
expect_reject 'rejects a sealed artifact that exceeds a hard budget' \
	"$hard_budget"

monitor_budget=$fixture_root/monitor-budget
cp -R "$valid_artifact" "$monitor_budget"
replace_value "$monitor_budget/metrics.tsv" build_duration_ms 45001
write_budgets "$monitor_budget"
seal_artifact "$monitor_budget"
expect_accept 'accepts an honest monitor-only budget regression' \
	"$monitor_budget"

wrong_evidence_schema=$fixture_root/wrong-evidence-schema
cp -R "$valid_artifact" "$wrong_evidence_schema"
replace_value "$wrong_evidence_schema/guest-metrics.tsv" schema \
	ajo.baseline.guest-metrics.v1
seal_artifact "$wrong_evidence_schema"
expect_reject 'rejects evidence with a schema outside the v3 contract' \
	"$wrong_evidence_schema"

extra_guest_field=$fixture_root/extra-guest-field
cp -R "$valid_artifact" "$extra_guest_field"
printf 'unexpected_guest_metric\t1\n' \
	>>"$extra_guest_field/guest-metrics.tsv"
seal_artifact "$extra_guest_field"
expect_reject 'rejects a guest metrics field outside the contract' \
	"$extra_guest_field"

truncated_guest=$fixture_root/truncated-guest
cp -R "$valid_artifact" "$truncated_guest"
awk -F '\t' '$1 != "openrc_started_service_count" { print }' \
	"$truncated_guest/guest-metrics.tsv" \
	>"$truncated_guest/guest-metrics.tsv.tmp"
mv "$truncated_guest/guest-metrics.tsv.tmp" \
	"$truncated_guest/guest-metrics.tsv"
seal_artifact "$truncated_guest"
expect_reject 'rejects a truncated guest metrics snapshot' "$truncated_guest"

unknown_guest_field=$fixture_root/unknown-guest-field
cp -R "$valid_artifact" "$unknown_guest_field"
replace_key "$unknown_guest_field/guest-metrics.tsv" \
	filesystem_total_kib filesystem_total_bytes
seal_artifact "$unknown_guest_field"
expect_reject 'rejects an unknown guest metrics field name' \
	"$unknown_guest_field"

unordered_guest=$fixture_root/unordered-guest
cp -R "$valid_artifact" "$unordered_guest"
awk '
	NR == 2 { first = $0; next }
	NR == 3 { print; print first; next }
	{ print }
' "$unordered_guest/guest-metrics.tsv" \
	>"$unordered_guest/guest-metrics.tsv.tmp" ||
	fail 'reorders guest metrics fixture rows'
mv "$unordered_guest/guest-metrics.tsv.tmp" \
	"$unordered_guest/guest-metrics.tsv" ||
	fail 'installs reordered guest metrics fixture rows'
seal_artifact "$unordered_guest"
expect_reject 'rejects guest metrics fields outside contract order' \
	"$unordered_guest"

invalid_guest_type=$fixture_root/invalid-guest-type
cp -R "$valid_artifact" "$invalid_guest_type"
replace_value "$invalid_guest_type/guest-metrics.tsv" \
	memory_total_kib not-a-number
seal_artifact "$invalid_guest_type"
expect_reject 'rejects a guest metrics value outside its uint type' \
	"$invalid_guest_type"

guest_metric_mismatch=$fixture_root/guest-metric-mismatch
cp -R "$valid_artifact" "$guest_metric_mismatch"
replace_value "$guest_metric_mismatch/guest-metrics.tsv" package_count 99
seal_artifact "$guest_metric_mismatch"
expect_reject 'rejects guest metrics that diverge from canonical metrics' \
	"$guest_metric_mismatch"

wrong_guest_memory=$fixture_root/wrong-guest-memory
cp -R "$valid_artifact" "$wrong_guest_memory"
replace_value "$wrong_guest_memory/guest-metrics.tsv" memory_total_kib 400000
seal_artifact "$wrong_guest_memory"
expect_reject 'rejects guest memory outside the 512 MiB profile' \
	"$wrong_guest_memory"

skipped_guest_process=$fixture_root/skipped-guest-process
cp -R "$valid_artifact" "$skipped_guest_process"
replace_value "$skipped_guest_process/guest-metrics.tsv" \
	process_skipped_count 1
seal_artifact "$skipped_guest_process"
expect_reject 'rejects a guest snapshot with skipped processes' \
	"$skipped_guest_process"

inconsistent_guest_filesystem=$fixture_root/inconsistent-guest-filesystem
cp -R "$valid_artifact" "$inconsistent_guest_filesystem"
replace_value "$inconsistent_guest_filesystem/guest-metrics.tsv" \
	filesystem_available_kib 192511
seal_artifact "$inconsistent_guest_filesystem"
expect_reject 'rejects inconsistent guest filesystem arithmetic' \
	"$inconsistent_guest_filesystem"

truncated_workload=$fixture_root/truncated-workload
cp -R "$valid_artifact" "$truncated_workload"
awk -F '\t' '$1 != "start_duration_ms" { print }' \
	"$truncated_workload/workload.tsv" \
	>"$truncated_workload/workload.tsv.tmp" ||
	fail 'truncates workload fixture'
mv "$truncated_workload/workload.tsv.tmp" \
	"$truncated_workload/workload.tsv" ||
	fail 'installs truncated workload fixture'
seal_artifact "$truncated_workload"
expect_reject 'rejects a truncated workload receipt' "$truncated_workload"

divergent_workload_digest=$fixture_root/divergent-workload-digest
cp -R "$valid_artifact" "$divergent_workload_digest"
replace_value "$divergent_workload_digest/workload.tsv" resolved_digest \
	sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
seal_artifact "$divergent_workload_digest"
expect_reject 'rejects a divergent resolved workload digest' \
	"$divergent_workload_digest"

inconsistent_workload_duration=$fixture_root/inconsistent-workload-duration
cp -R "$valid_artifact" "$inconsistent_workload_duration"
replace_value "$inconsistent_workload_duration/workload.tsv" \
	pull_duration_ms 24999
seal_artifact "$inconsistent_workload_duration"
expect_reject 'rejects workload durations inconsistent with metrics' \
	"$inconsistent_workload_duration"

missing_file=$fixture_root/missing-file
cp -R "$valid_artifact" "$missing_file"
rm "$missing_file/qemu.log"
expect_reject 'rejects a missing required evidence file' "$missing_file"

empty_evidence=$fixture_root/empty-evidence
cp -R "$valid_artifact" "$empty_evidence"
: >"$empty_evidence/build.log"
seal_artifact "$empty_evidence"
expect_reject 'rejects an empty required evidence file' "$empty_evidence"

symlink_file=$fixture_root/symlink-file
cp -R "$valid_artifact" "$symlink_file"
rm "$symlink_file/qemu.log"
if ln -s build.log "$symlink_file/qemu.log" 2>/dev/null &&
	[ -L "$symlink_file/qemu.log" ]; then
	seal_artifact "$symlink_file"
	expect_reject 'rejects a symlink in place of required evidence' \
		"$symlink_file"
else
	passed=$((passed + 1))
	printf 'ok %s - rejects a symlink in place of required evidence # SKIP filesystem has no symlinks\n' \
		"$passed"
fi

tampered_file=$fixture_root/tampered-file
cp -R "$valid_artifact" "$tampered_file"
printf 'tampered after sealing\n' >>"$tampered_file/build.log"
expect_reject 'rejects evidence changed after checksums were sealed' "$tampered_file"

stale_commit=$fixture_root/stale-commit
cp -R "$valid_artifact" "$stale_commit"
replace_value "$stale_commit/commit.tsv" checksums_sha256 \
	eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
expect_reject 'rejects a stale final commit marker' "$stale_commit"

failed_result=$fixture_root/failed-result
cp -R "$valid_artifact" "$failed_result"
replace_value "$failed_result/manifest.tsv" result fail
seal_artifact "$failed_result"
expect_reject 'rejects a manifest whose final result is not pass' "$failed_result"

wrong_shape=$fixture_root/wrong-shape
cp -R "$valid_artifact" "$wrong_shape"
replace_value "$wrong_shape/manifest.tsv" memory_mib 1024
seal_artifact "$wrong_shape"
expect_reject 'rejects a baseline outside the 512 MiB host shape' "$wrong_shape"

wrong_profile=$fixture_root/wrong-profile
cp -R "$valid_artifact" "$wrong_profile"
replace_value "$wrong_profile/manifest.tsv" profile \
	ajo.baseline.digitalocean.phase3.v1
seal_artifact "$wrong_profile"
expect_reject 'rejects a baseline outside the phase 2 budget profile' \
	"$wrong_profile"

extra_manifest_field=$fixture_root/extra-manifest-field
cp -R "$valid_artifact" "$extra_manifest_field"
printf 'unexpected_status\tpass\n' >>"$extra_manifest_field/manifest.tsv"
seal_artifact "$extra_manifest_field"
expect_reject 'rejects fields outside the exact manifest contract' \
	"$extra_manifest_field"

failed_commit=$fixture_root/failed-commit
cp -R "$valid_artifact" "$failed_commit"
replace_value "$failed_commit/commit.tsv" result fail
expect_reject 'rejects a final commit marker that is not pass' "$failed_commit"

incomplete_checksums=$fixture_root/incomplete-checksums
cp -R "$valid_artifact" "$incomplete_checksums"
awk '$2 !~ /qemu[.]log$/ { print }' \
	"$incomplete_checksums/checksums.sha256" \
	>"$incomplete_checksums/checksums.sha256.tmp"
mv "$incomplete_checksums/checksums.sha256.tmp" \
	"$incomplete_checksums/checksums.sha256"
checksums_sha256=$(hash_file "$incomplete_checksums/checksums.sha256") ||
	fail 'hashes the incomplete checksum fixture'
replace_value "$incomplete_checksums/commit.tsv" checksums_sha256 \
	"$checksums_sha256"
expect_reject 'rejects a checksum index that omits required evidence' \
	"$incomplete_checksums"

printf '1..%s\n' "$passed"
