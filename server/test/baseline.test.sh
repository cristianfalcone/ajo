#!/bin/sh
set -eu
export LC_ALL=C

fail() {
	printf '[ajo] [error] baseline artifact test: %s\n' "$*" >&2
	exit 1
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

case $0 in
	*/*) test_dir=${0%/*} ;;
	*) test_dir=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_dir" && pwd -P) || fail 'cannot resolve test directory'

# shellcheck disable=SC1091
. "$test_dir/baseline.sh"

if [ -n "${AJO_BASELINE_CREATION_HARNESS_ACTION:-}" ]; then
	# Installed as the harness EXIT trap below.
	# shellcheck disable=SC2329
	creation_harness_cleanup() {
		creation_harness_status=$?
		trap - EXIT HUP INT TERM
		set +e
		abandon_baseline_artifact >/dev/null 2>&1 || \
			[ "$creation_harness_status" -ne 0 ] || creation_harness_status=1
		exit "$creation_harness_status"
	}
	if [ "$AJO_BASELINE_CREATION_HARNESS_ACTION" = restore ]; then
		# start_baseline_artifact calls this through the sourced module.
		# shellcheck disable=SC2329
		install_test_run_traps() {
			trap creation_harness_cleanup EXIT
			trap 'exit 77' HUP
			trap 'exit 78' INT
			trap 'exit 79' TERM
		}
	fi
	trap creation_harness_cleanup EXIT
	case $AJO_BASELINE_CREATION_HARNESS_ACTION in
		start)
			start_baseline_artifact "$AJO_BASELINE_CREATION_HARNESS_OUTPUT"
			;;
		restore)
			start_baseline_artifact "$AJO_BASELINE_CREATION_HARNESS_OUTPUT" || exit 92
			kill -HUP $$
			exit 94
			;;
		reserve)
			start_baseline_artifact "$AJO_BASELINE_CREATION_HARNESS_OUTPUT" || exit 92
			baseline_artifact_reserve_output
			;;
		*) exit 93 ;;
	esac
	exit 99
fi

for required_command in apk awk cat chmod cp grep id ln mv rm sed setsid sha256sum stat; do
	command -v "$required_command" >/dev/null 2>&1 || \
		fail "required command not found: $required_command"
done
real_setsid=$(command -v setsid) || fail 'cannot locate setsid'
test_shell=${TEST_SHELL:-$(command -v sh)}
[ -n "$test_shell" ] || fail 'cannot locate test shell'

test_root=
test_root_identity=

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	if ! abandon_baseline_artifact >/dev/null 2>&1; then
		printf '[ajo] [error] baseline artifact test cleanup failed\n' >&2
		[ "$cleanup_status" -ne 0 ] || cleanup_status=1
	fi
	case ${test_root:-} in
		/tmp/ajo-server-baseline-test.*)
			test_suffix=${test_root#/tmp/ajo-server-baseline-test.}
			case $test_suffix in
				''|*/*)
					printf '[ajo] [error] refusing unexpected test cleanup path\n' >&2
					[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					;;
				*)
					test_root_current_identity=$(baseline_artifact_directory_identity \
						"$test_root" 2>/dev/null) || test_root_current_identity=
					if [ -n "$test_root_identity" ] && \
						[ "$test_root_current_identity" = "$test_root_identity" ] && \
						baseline_artifact_directory_is_private "$test_root" && \
						rm -rf -- "$test_root"; then
						:
					else
						printf '[ajo] [error] cannot remove baseline test directory\n' >&2
						[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					fi
					;;
			esac
			;;
		*)
			printf '[ajo] [error] refusing unexpected test cleanup path\n' >&2
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

case $$ in ''|*[!0-9]*|0|1) fail 'invalid baseline test process identity' ;; esac
test_root=/tmp/ajo-server-baseline-test.$$
baseline_begin_creation_section
if baseline_create_private_directory "$test_root"; then
	# Set by baseline_create_private_directory in the sourced artifact module.
	# shellcheck disable=SC2154
	test_root_identity=$baseline_created_directory_identity
	test_root_create_status=0
else
	test_root_create_status=$?
fi
if baseline_finish_creation_section "$test_root_create_status"; then
	test_root_finish_status=0
else
	test_root_finish_status=$?
fi
[ "$test_root_create_status" -eq 0 ] && \
	[ "$test_root_finish_status" -eq 0 ] || fail 'cannot create owned baseline test directory'

mode_contract_supported=true
mode_probe=$test_root/mode-probe
mkdir "$mode_probe"
chmod 0700 "$mode_probe"
if [ "$(stat -c %a "$mode_probe")" != 700 ]; then
	mode_contract_supported=false
	printf '[ajo] [warning] baseline artifact test: mode assertions skipped; filesystem lacks Unix modes\n'
	baseline_artifact_directory_is_private() {
		[ -d "$1" ] && [ ! -L "$1" ]
	}
fi
rmdir "$mode_probe"

write_host_fixture() {
	host_fixture_file=$1
	host_fixture_kernel=$2
	host_fixture_alpine_status=$3
	host_fixture_alpine=$4
	host_fixture_packages=$5
	host_fixture_links=$6
	{
		printf '%s\n' 'schema=ajo.metrics.host.v2'
		printf '%s\n' 'captured_at_unix=100'
		printf 'kernel_release=%s\n' "$host_fixture_kernel"
		printf 'alpine_release_file_status=%s\n' "$host_fixture_alpine_status"
		printf 'alpine_release=%s\n' "$host_fixture_alpine"
		printf '%s\n' 'uptime_seconds=20'
		printf '%s\n' 'cpu_logical_count=1'
		printf '%s\n' 'memory_total_kib=500000'
		printf '%s\n' 'memory_available_kib=400000'
		printf '%s\n' 'processes_sampled=2'
		printf '%s\n' 'processes_skipped=0'
		printf '%s\n' 'process_rss_sum_kib=20'
		printf '%s\n' 'root_total_kib=1000'
		printf '%s\n' 'root_used_kib=100'
		printf '%s\n' 'root_available_kib=850'
		printf 'apk_installed_packages=%s\n' "$host_fixture_packages"
		printf 'openrc_runlevel_links=%s\n' "$host_fixture_links"
	} > "$host_fixture_file"
}

write_complete_evidence() {
	printf '%s\n' '[ajo] repository gate passed' > \
		"$baseline_artifact_work_dir/repository-check.log"
	printf '%s\n' 'build output' > "$baseline_artifact_work_dir/build.log"
	printf '%s\n' 'metadata output' > "$baseline_artifact_work_dir/metadata.log"
	printf '%s\n' 'qemu output' > "$baseline_artifact_work_dir/qemu.log"
	printf '%s\n' 'real 0.012' 'user 0.001' 'sys 0.001' > \
		"$baseline_artifact_work_dir/nginx-time.txt"
	printf '%s\n' nginx > "$baseline_artifact_work_dir/world.txt"
	{
		printf 'schema\tajo.baseline.build-resources.v2\n'
		printf 'kind\tidentifier\tvalue\n'
		printf 'mount\t42:/tmp/make.A1b2C3/boot\t8:1\n'
	} > "$baseline_artifact_work_dir/build-resources-before.tsv"
	cp "$baseline_artifact_work_dir/build-resources-before.tsv" \
		"$baseline_artifact_work_dir/build-resources-after.tsv"
	write_host_fixture "$baseline_artifact_work_dir/builder-host.txt" \
		6.12.1 present 3.22.0 10 2
	write_host_fixture "$baseline_artifact_work_dir/host.txt" \
		6.12.1 absent '' 2 1
	{
		printf 'schema\tajo.baseline.artifact.v1\n'
		printf 'source_encoding\tbzip2\n'
		printf 'source_bytes\t100\n'
		printf 'source_sha256\t%s\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
		printf 'qcow2_file_bytes\t200\n'
		printf 'qcow2_allocated_bytes\t150\n'
		printf 'qcow2_virtual_bytes\t1000\n'
		printf 'qcow2_sha256\t%s\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
	} > "$baseline_artifact_work_dir/artifact.tsv"
	{
		printf 'schema\tajo.baseline.builder.v1\n'
		printf 'kernel_release\t6.12.1\n'
		printf 'alpine_release\t3.22.0\n'
		printf 'qemu_version\tQEMU emulator version 9.2.0\n'
		printf 'apk_version\tapk-tools 2.14.4\n'
		printf 'qemu_machine\tq35\n'
		printf 'qemu_acceleration\tkvm\n'
	} > "$baseline_artifact_work_dir/builder.tsv"
	{
		printf 'schema\tajo.baseline.filesystem.v1\n'
		printf 'total_kib\t1000\n'
		printf 'used_kib\t100\n'
		printf 'available_kib\t850\n'
		printf 'reserved_kib\t50\n'
	} > "$baseline_artifact_work_dir/filesystem.tsv"
	{
		printf 'schema\tajo.baseline.packages.v1\n'
		printf 'name\tversion\tinstalled_bytes\tdirect_dependencies\tprovided_capabilities\n'
		printf 'musl\t9.0-r0\t77\t\tso:libc.musl-x86_64.so.1=1.2.5\n'
		printf 'nginx\t1.28.0-r0\t123\tmusl>=9 so:libc.musl-x86_64.so.1>=1.2\tcmd:nginx=1.28.0-r0\n'
	} > "$baseline_artifact_work_dir/packages.tsv"
	{
		printf 'schema\tajo.baseline.package-closures.v1\n'
		printf 'name\tversion\tinstalled_bytes\tresolved_dependencies\tdependency_closure_count\tdependency_closure_installed_bytes\n'
		printf 'musl\t9.0-r0\t77\t\t0\t0\n'
		printf 'nginx\t1.28.0-r0\t123\tmusl\t1\t77\n'
	} > "$baseline_artifact_work_dir/package-closures.tsv"
	{
		printf 'schema\tajo.baseline.processes.v2\n'
		printf 'pid\tppid\tname\trss_kib\tdisposition\treason\n'
		printf '1\t0\tinit\t20\tsampled\tidle\n'
		printf '2\t1\tash\t5\texcluded\tcollector\n'
		printf '3\t1\tkworker/0:0\t0\tsampled\tkernel_thread\n'
		printf 'sampled_count\t2\n'
		printf 'skipped_count\t0\n'
		printf 'rss_sum_kib\t20\n'
		printf 'excluded_count\t1\n'
		printf 'excluded_rss_sum_kib\t5\n'
	} > "$baseline_artifact_work_dir/processes.tsv"
	{
		printf 'schema\tajo.baseline.services.v1\n'
		printf 'runlevel\tservice\tenabled\tstarted\n'
		printf 'default\tnginx\ttrue\ttrue\n'
		printf 'runlevel_link_count\t1\n'
		printf 'enabled_service_count\t1\n'
		printf 'started_service_count\t1\n'
	} > "$baseline_artifact_work_dir/services.tsv"
	{
		printf 'schema\tajo.baseline.workload.v1\n'
		printf 'reference\t%s\n' docker.io/library/alpine@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
		printf 'expected_digest\t%s\n' sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
		printf 'resolved_digest\t%s\n' sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
		printf 'pull_timeout_seconds\t600\n'
		printf 'pull_status\tpass\n'
		printf 'pull_duration_ms\t1\n'
		printf 'start_timeout_seconds\t120\n'
		printf 'start_status\tpass\n'
		printf 'start_duration_ms\t1\n'
	} > "$baseline_artifact_work_dir/workload.tsv"
	{
		printf 'schema\tajo.baseline.nginx.v1\n'
		printf 'measurement_point\tpost_workload\n'
		printf 'client\tbusybox-wget\n'
		printf 'protocol\thttp/1.1\n'
		printf 'concurrency\t1\n'
		printf 'timeout_seconds\t60\n'
		printf 'active\ttrue\n'
		printf 'probe_status\tpass\n'
		printf 'requests\t100\n'
		printf 'total_ms\t12\n'
		printf 'mean_us\t120\n'
		printf 'requests_per_second\t8333\n'
	} > "$baseline_artifact_work_dir/nginx.tsv"
	baseline_load_budget_inputs || fail 'cannot load complete budget fixture'
	baseline_write_budget_report > "$baseline_artifact_work_dir/budgets.tsv" || \
		fail 'cannot write complete budget fixture'
}

write_complete_checksums() {
	(
		cd "$baseline_artifact_work_dir"
		for checksum_file in *; do
			case $checksum_file in
				checksums.sha256) continue ;;
			esac
			sha256sum "$checksum_file"
		done
	) > "$baseline_artifact_work_dir/checksums.sha256"
}

published_artifact_fingerprint() {
	published_fingerprint_dir=$1
	baseline_artifact_directory_identity "$published_fingerprint_dir" || return 1
	for published_fingerprint_path in "$published_fingerprint_dir"/*; do
		[ -e "$published_fingerprint_path" ] || \
			[ -L "$published_fingerprint_path" ] || continue
		published_fingerprint_name=${published_fingerprint_path##*/}
		published_fingerprint_identity=$(baseline_artifact_file_identity \
			"$published_fingerprint_path") || return 1
		published_fingerprint_digest=$(sha256sum "$published_fingerprint_path" | \
			awk 'NR == 1 && NF == 2 { print $1 }') || return 1
		printf '%s\t%s\t%s\n' "$published_fingerprint_name" \
			"$published_fingerprint_identity" "$published_fingerprint_digest"
	done
}

copy_published_artifact() {
	published_copy_source=$1
	published_copy_destination=$2
	mkdir "$published_copy_destination"
	chmod 0700 "$published_copy_destination"
	cp "$published_copy_source"/* "$published_copy_destination"/
}

reseal_published_artifact() {
	published_reseal_dir=$1
	published_reseal_result=$2
	published_reseal_checksums=$test_root/reseal-checksums.$$
	published_reseal_commit=$test_root/reseal-commit.$$
	(
		CDPATH='' cd -- "$published_reseal_dir"
		for published_reseal_file in *; do
			case $published_reseal_file in
				checksums.sha256|commit.tsv) continue ;;
			esac
			sha256sum "$published_reseal_file"
		done
	) > "$published_reseal_checksums"
	mv "$published_reseal_checksums" "$published_reseal_dir/checksums.sha256"
	published_reseal_sha256=$(baseline_artifact_sha256 \
		"$published_reseal_dir/checksums.sha256") || return 1
	{
		printf 'schema\tajo.baseline.commit.v1\n'
		printf 'result\t%s\n' "$published_reseal_result"
		printf 'checksums_sha256\t%s\n' "$published_reseal_sha256"
	} > "$published_reseal_commit"
	mv "$published_reseal_commit" "$published_reseal_dir/commit.tsv"
}

expect_published_rejection() {
	published_rejection_dir=$1
	published_rejection_result=$2
	published_rejection_message=$3
	if verify_published_baseline_artifact "$published_rejection_dir" \
		"$published_rejection_result" >/dev/null 2>&1; then
		fail "$published_rejection_message"
	fi
}

start_failure_artifact() {
	start_baseline_artifact "$1"
	append_baseline_field schema ajo.baseline.digitalocean.v2
	append_baseline_field result fail
	write_complete_checksums
}

expect_semantic_rejection() {
	semantic_rejection_message=$1
	write_complete_checksums
	if publish_baseline_artifact pass; then
		fail "$semantic_rejection_message"
	fi
	write_complete_evidence
}

printf '%s\n' evidence > "$test_root/source.txt"
start_baseline_artifact "$test_root/result"
[ -d "$baseline_artifact_work_dir" ] || fail 'staging directory was not created'
[ ! -e "$test_root/result" ] || fail 'result became visible before publication'
if [ "$mode_contract_supported" = true ]; then
	[ "$(stat -c %a "$baseline_artifact_work_dir")" = 700 ] || \
		fail 'staging directory is not private'
	[ "$(stat -c %u "$baseline_artifact_work_dir")" = "$(id -u)" ] || \
		fail 'staging directory has the wrong owner'
fi
staging_dir=$baseline_artifact_work_dir
original_umask=$(umask)

append_baseline_field schema ajo.baseline.digitalocean.v2
append_baseline_field memory_mib 512
append_baseline_field x one-character-key
if append_baseline_field schema duplicate; then
	fail 'duplicate manifest key was accepted'
fi
copy_baseline_file "$test_root/source.txt" evidence.txt
if ln -s "$test_root/source.txt" "$test_root/source-link.txt" 2>/dev/null && \
	[ -L "$test_root/source-link.txt" ]; then
	if copy_baseline_file "$test_root/source-link.txt" linked-evidence.txt \
		>/dev/null 2>&1; then
		fail 'symlink evidence source was accepted'
	fi
fi
append_baseline_field result fail
write_complete_checksums
staged_manifest_identity=$(stat -c '%d:%i' -- \
	"$baseline_artifact_work_dir/manifest.tsv")
staged_evidence_identity=$(stat -c '%d:%i' -- \
	"$baseline_artifact_work_dir/evidence.txt")
publish_baseline_artifact fail

[ -d "$test_root/result" ] || fail 'published artifact is missing'
[ ! -e "$staging_dir" ] || fail 'published staging directory remains'
[ "$(umask)" = "$original_umask" ] || fail 'artifact creation changed the caller umask'
if [ "$mode_contract_supported" = true ]; then
	[ "$(stat -c %a "$test_root/result")" = 700 ] || \
		fail 'published artifact is not private'
	[ "$(stat -c %u "$test_root/result")" = "$(id -u)" ] || \
		fail 'published artifact has the wrong owner'
fi
expected_manifest='schema	ajo.baseline.digitalocean.v2
memory_mib	512
x	one-character-key
result	fail'
actual_manifest=$(cat "$test_root/result/manifest.tsv")
[ "$actual_manifest" = "$expected_manifest" ] || fail 'manifest fields are incomplete or unordered'
[ "$(cat "$test_root/result/evidence.txt")" = evidence ] || fail 'evidence file was not copied'
[ "$(stat -c '%d:%i' -- "$test_root/result/manifest.tsv")" = \
	"$staged_manifest_identity" ] || fail 'published manifest was not hard-linked'
[ "$(stat -c '%d:%i' -- "$test_root/result/evidence.txt")" = \
	"$staged_evidence_identity" ] || fail 'published evidence was not hard-linked'
commit_checksum=$(sha256sum "$test_root/result/checksums.sha256" | \
	awk 'NR == 1 && NF == 2 { print $1 }')
expected_commit=$(printf 'schema\tajo.baseline.commit.v1\nresult\tfail\nchecksums_sha256\t%s\n' \
	"$commit_checksum")
[ "$(cat "$test_root/result/commit.tsv")" = "$expected_commit" ] || \
	fail 'published artifact has no valid commit marker'
[ ! -e "$test_root/result/.commit.tsv.tmp" ] || \
	fail 'published artifact retained its temporary commit marker'

published_failure_before=$(published_artifact_fingerprint "$test_root/result") || \
	fail 'cannot fingerprint published failure artifact before verification'
verify_published_baseline_artifact "$test_root/result" fail || \
	fail 'valid published failure artifact was rejected'
published_failure_after=$(published_artifact_fingerprint "$test_root/result") || \
	fail 'cannot fingerprint published failure artifact after verification'
[ "$published_failure_after" = "$published_failure_before" ] || \
	fail 'published failure verification modified the artifact'
if verify_published_baseline_artifact "$test_root/result" pass >/dev/null 2>&1; then
	fail 'published failure artifact satisfied an expected passing result'
fi
if verify_published_baseline_artifact "$test_root/result" >/dev/null 2>&1; then
	fail 'published verifier accepted a missing expected result'
fi
if verify_published_baseline_artifact "$test_root/result" unknown >/dev/null 2>&1; then
	fail 'published verifier accepted an invalid expected result'
fi
if verify_published_baseline_artifact \
	"$test_root/result" fail extra >/dev/null 2>&1; then
	fail 'published verifier accepted extra arguments'
fi

baseline_artifact_work_dir=caller-work-sentinel
baseline_artifact_work_identity=caller-work-identity
baseline_artifact_output_dir=caller-output-sentinel
baseline_artifact_result=caller-result-sentinel
verify_published_baseline_artifact "$test_root/result/" fail || \
	fail 'published verifier depended on producer artifact state'
[ "$baseline_artifact_work_dir" = caller-work-sentinel ] && \
	[ "$baseline_artifact_work_identity" = caller-work-identity ] && \
	[ "$baseline_artifact_output_dir" = caller-output-sentinel ] && \
	[ "$baseline_artifact_result" = caller-result-sentinel ] || \
	fail 'published verifier changed producer artifact state'
reset_baseline_artifact_state

published_newline_dir="$test_root/result
suffix"
expect_published_rejection "$published_newline_dir" fail \
	'published verifier accepted a newline in its directory argument'

bad_commit_schema=$test_root/bad-commit-schema
copy_published_artifact "$test_root/result" "$bad_commit_schema"
sed 's/ajo[.]baseline[.]commit[.]v1/ajo.baseline.commit.v0/' \
	"$bad_commit_schema/commit.tsv" > "$test_root/bad-commit-schema.tsv"
mv "$test_root/bad-commit-schema.tsv" "$bad_commit_schema/commit.tsv"
expect_published_rejection "$bad_commit_schema" fail \
	'published verifier accepted an unexpected commit schema'

bad_commit_rows=$test_root/bad-commit-rows
copy_published_artifact "$test_root/result" "$bad_commit_rows"
printf 'extra\trow\n' >> "$bad_commit_rows/commit.tsv"
expect_published_rejection "$bad_commit_rows" fail \
	'published verifier accepted an extra commit row'

bad_commit_digest=$test_root/bad-commit-digest
copy_published_artifact "$test_root/result" "$bad_commit_digest"
{
	printf 'schema\tajo.baseline.commit.v1\n'
	printf 'result\tfail\n'
	printf 'checksums_sha256\t%s\n' \
		0000000000000000000000000000000000000000000000000000000000000000
} > "$bad_commit_digest/commit.tsv"
expect_published_rejection "$bad_commit_digest" fail \
	'published verifier accepted a stale checksum-index digest'

bad_manifest_schema=$test_root/bad-published-manifest
copy_published_artifact "$test_root/result" "$bad_manifest_schema"
sed 's/ajo[.]baseline[.]digitalocean[.]v2/ajo.baseline.digitalocean.v1/' \
	"$bad_manifest_schema/manifest.tsv" > "$test_root/bad-published-manifest.tsv"
mv "$test_root/bad-published-manifest.tsv" "$bad_manifest_schema/manifest.tsv"
reseal_published_artifact "$bad_manifest_schema" fail
expect_published_rejection "$bad_manifest_schema" fail \
	'published verifier accepted a checksum-consistent legacy manifest'

temporary_entry=$test_root/published-temporary-entry
copy_published_artifact "$test_root/result" "$temporary_entry"
cp "$temporary_entry/evidence.txt" "$temporary_entry/evidence.txt.tmp"
reseal_published_artifact "$temporary_entry" fail
expect_published_rejection "$temporary_entry" fail \
	'published verifier accepted a checksum-consistent temporary entry'

hidden_entry=$test_root/published-hidden-entry
copy_published_artifact "$test_root/result" "$hidden_entry"
cp "$hidden_entry/evidence.txt" "$hidden_entry/.hidden-evidence"
expect_published_rejection "$hidden_entry" fail \
	'published verifier accepted a hidden entry'

extra_entry=$test_root/published-extra-entry
copy_published_artifact "$test_root/result" "$extra_entry"
cp "$extra_entry/evidence.txt" "$extra_entry/unindexed.txt"
expect_published_rejection "$extra_entry" fail \
	'published verifier accepted an unindexed extra entry'

missing_entry=$test_root/published-missing-entry
copy_published_artifact "$test_root/result" "$missing_entry"
rm "$missing_entry/evidence.txt"
expect_published_rejection "$missing_entry" fail \
	'published verifier accepted missing indexed evidence'

symlink_entry=$test_root/published-symlink-entry
copy_published_artifact "$test_root/result" "$symlink_entry"
rm "$symlink_entry/evidence.txt"
if ln -s "$test_root/source.txt" "$symlink_entry/evidence.txt" 2>/dev/null && \
	[ -L "$symlink_entry/evidence.txt" ]; then
	expect_published_rejection "$symlink_entry" fail \
		'published verifier accepted symlink evidence'
else
	printf '[ajo] [warning] baseline artifact test: published symlink assertion skipped; filesystem lacks symlinks\n'
fi

identity_drift_dir=$test_root/published-identity-drift
copy_published_artifact "$test_root/result" "$identity_drift_dir"
identity_drift_bin=$test_root/published-identity-drift-bin
identity_drift_marker=$test_root/published-identity-drift.marker
published_real_stat=$(command -v stat)
mkdir "$identity_drift_bin"
cat > "$identity_drift_bin/stat" <<EOF
#!/bin/sh
for identity_drift_argument do identity_drift_target=\$identity_drift_argument; done
if [ "\$2" = '%d:%i' ] && [ "\$identity_drift_target" = '$identity_drift_dir' ]; then
	if [ -e '$identity_drift_marker' ]; then
		printf '%s\n' '999999:999999'
		exit 0
	fi
	: > '$identity_drift_marker'
fi
exec '$published_real_stat' "\$@"
EOF
chmod +x "$identity_drift_bin/stat"
original_path=$PATH
PATH=$identity_drift_bin:$PATH
export PATH
expect_published_rejection "$identity_drift_dir" fail \
	'published verifier accepted directory identity drift'
PATH=$original_path
export PATH

if start_baseline_artifact "$test_root/result"; then
	fail 'existing output directory was accepted'
fi
[ "$(cat "$test_root/result/evidence.txt")" = evidence ] || fail 'existing artifact was modified'

invalid_fail_output=$test_root/invalid-fail-checksums
start_failure_artifact "$invalid_fail_output"
printf '%s\n' invalid > "$baseline_artifact_work_dir/checksums.sha256"
if publish_baseline_artifact fail; then
	fail 'failure artifact with invalid checksums was published'
fi
[ ! -e "$invalid_fail_output" ] || \
	fail 'invalid failure artifact reserved its output directory'
[ -d "$baseline_artifact_work_dir" ] || \
	fail 'invalid failure artifact lost its staging directory'
abandon_baseline_artifact

dangling_output=$test_root/dangling-output
if ln -s "$test_root/missing-output-target" "$dangling_output" 2>/dev/null && \
	[ -L "$dangling_output" ]; then
	if start_baseline_artifact "$dangling_output"; then
		fail 'dangling output symlink was accepted'
	fi
	[ -z "$baseline_artifact_work_dir" ] || \
		fail 'dangling output symlink created staging state'
	[ -L "$dangling_output" ] || fail 'dangling output symlink was modified'
	for dangling_staging in "$test_root"/.dangling-output.tmp.*; do
		if [ -e "$dangling_staging" ] || [ -L "$dangling_staging" ]; then
			fail 'dangling output symlink created a staging directory'
		fi
	done
else
	printf '[ajo] [warning] baseline artifact test: dangling symlink assertion skipped; filesystem lacks symlinks\n'
fi

newline_output="$test_root/control
name"
if start_baseline_artifact "$newline_output"; then
	fail 'newline output name was accepted'
fi
escape=$(printf '\033')
if start_baseline_artifact "$test_root/control${escape}name"; then
	fail 'escape control in output name was accepted'
fi

start_baseline_artifact "$test_root/raced-result"
raced_staging=$baseline_artifact_work_dir
append_baseline_field result fail
write_complete_checksums
mkdir "$test_root/raced-result"
printf '%s\n' foreign > "$test_root/raced-result/foreign"
if publish_baseline_artifact fail; then
	fail 'artifact publication accepted a destination created after start'
fi
[ -d "$raced_staging" ] || fail 'failed raced publication lost owned staging state'
[ "$(cat "$test_root/raced-result/foreign")" = foreign ] || \
	fail 'raced publication modified the foreign destination'
abandon_baseline_artifact

unknown_identity_output=$test_root/unknown-output-identity
start_failure_artifact "$unknown_identity_output"
unknown_identity_staging=$baseline_artifact_work_dir
real_stat=$(command -v stat)
unknown_identity_bin=$test_root/unknown-identity-bin
mkdir "$unknown_identity_bin"
cat > "$unknown_identity_bin/stat" <<EOF
#!/bin/sh
stat_last_argument=
for stat_argument do
	stat_last_argument=\$stat_argument
done
if [ "\$stat_last_argument" = '$unknown_identity_output' ]; then
	exit 1
fi
exec '$real_stat' "\$@"
EOF
chmod +x "$unknown_identity_bin/stat"
original_path=$PATH
PATH=$unknown_identity_bin:$PATH
export PATH
if publish_baseline_artifact fail; then
	fail 'unidentified reserved output was published'
fi
PATH=$original_path
export PATH
[ -d "$unknown_identity_staging" ] || \
	fail 'output identity failure lost staging evidence'
[ -d "$unknown_identity_output" ] || \
	fail 'output identity failure lost the uncertain reserved path'
[ ! -e "$unknown_identity_output/commit.tsv" ] || \
	fail 'output identity failure created a commit marker'
abandon_baseline_artifact
[ ! -e "$unknown_identity_staging" ] || \
	fail 'output identity failure cleanup retained staging'
[ -d "$unknown_identity_output" ] || \
	fail 'cleanup removed an output with unknown identity'

ambiguous_link_output=$test_root/ambiguous-hardlink
start_failure_artifact "$ambiguous_link_output"
ambiguous_link_staging=$baseline_artifact_work_dir
real_ln=$(command -v ln)
ambiguous_link_bin=$test_root/ambiguous-link-bin
mkdir "$ambiguous_link_bin"
cat > "$ambiguous_link_bin/ln" <<EOF
#!/bin/sh
[ "\$1" = -T ] || exit 2
shift
'$real_ln' "\$@" || exit \$?
exit 1
EOF
chmod +x "$ambiguous_link_bin/ln"
original_path=$PATH
PATH=$ambiguous_link_bin:$PATH
export PATH
if ! publish_baseline_artifact fail; then
	fail 'nonzero hard-link return after success was not reconciled'
fi
PATH=$original_path
export PATH
[ ! -e "$ambiguous_link_staging" ] || \
	fail 'reconciled hard-link publication retained staging'
[ -f "$ambiguous_link_output/commit.tsv" ] || \
	fail 'reconciled hard-link publication was not committed'

failed_link_output=$test_root/failed-hardlink
start_failure_artifact "$failed_link_output"
failed_link_staging=$baseline_artifact_work_dir
failed_link_bin=$test_root/failed-link-bin
mkdir "$failed_link_bin"
cat > "$failed_link_bin/ln" <<'EOF'
#!/bin/sh
[ "$1" = -T ] || exit 2
exit 1
EOF
chmod +x "$failed_link_bin/ln"
original_path=$PATH
PATH=$failed_link_bin:$PATH
export PATH
if publish_baseline_artifact fail; then
	fail 'hard-link failure published an artifact'
fi
PATH=$original_path
export PATH
[ -d "$failed_link_staging" ] || fail 'hard-link failure lost staging evidence'
[ -d "$failed_link_output" ] || fail 'hard-link failure lost its incomplete output'
[ ! -e "$failed_link_output/commit.tsv" ] || \
	fail 'hard-link failure created a commit marker'
abandon_baseline_artifact
[ ! -e "$failed_link_staging" ] || fail 'hard-link failure cleanup retained staging'
[ ! -e "$failed_link_output" ] || fail 'hard-link failure cleanup retained output'

ambiguous_marker_output=$test_root/ambiguous-marker
start_failure_artifact "$ambiguous_marker_output"
ambiguous_marker_staging=$baseline_artifact_work_dir
ambiguous_marker_bin=$test_root/ambiguous-marker-bin
mkdir "$ambiguous_marker_bin"
cat > "$ambiguous_marker_bin/ln" <<EOF
#!/bin/sh
[ "\$1" = -T ] || exit 2
[ "\$2" = -- ] || exit 2
if [ "\$3" = '$ambiguous_marker_output/.commit.tsv.tmp' ]; then
	'$real_ln' "\$@" || exit \$?
	exit 1
fi
exec '$real_ln' "\$@"
EOF
chmod +x "$ambiguous_marker_bin/ln"
original_path=$PATH
PATH=$ambiguous_marker_bin:$PATH
export PATH
if ! publish_baseline_artifact fail; then
	fail 'nonzero marker rename return after commit was not reconciled'
fi
PATH=$original_path
export PATH
[ ! -e "$ambiguous_marker_staging" ] || \
	fail 'reconciled marker publication retained staging'
[ -f "$ambiguous_marker_output/commit.tsv" ] || \
	fail 'reconciled marker publication lost its commit marker'
[ ! -e "$ambiguous_marker_output/.commit.tsv.tmp" ] || \
	fail 'reconciled marker publication retained its temporary marker'
abandon_baseline_artifact
[ -f "$ambiguous_marker_output/commit.tsv" ] || \
	fail 'cleanup removed a committed artifact'

failed_marker_output=$test_root/failed-marker
start_failure_artifact "$failed_marker_output"
failed_marker_staging=$baseline_artifact_work_dir
failed_marker_bin=$test_root/failed-marker-bin
mkdir "$failed_marker_bin"
cat > "$failed_marker_bin/ln" <<EOF
#!/bin/sh
[ "\$1" = -T ] || exit 2
[ "\$2" = -- ] || exit 2
[ "\$3" != '$failed_marker_output/.commit.tsv.tmp' ] || exit 1
exec '$real_ln' "\$@"
EOF
chmod +x "$failed_marker_bin/ln"
original_path=$PATH
PATH=$failed_marker_bin:$PATH
export PATH
if publish_baseline_artifact fail; then
	fail 'failed marker rename published an artifact'
fi
PATH=$original_path
export PATH
[ ! -e "$failed_marker_staging" ] || \
	fail 'failed marker rename retained staging'
[ -d "$failed_marker_output" ] || \
	fail 'failed marker rename lost its incomplete output'
[ ! -e "$failed_marker_output/commit.tsv" ] || \
	fail 'failed marker rename created a final commit marker'
abandon_baseline_artifact
[ ! -e "$failed_marker_output" ] || \
	fail 'failed marker cleanup retained its incomplete output'

concurrent_marker_output=$test_root/concurrent-marker
start_failure_artifact "$concurrent_marker_output"
concurrent_marker_bin=$test_root/concurrent-marker-bin
mkdir "$concurrent_marker_bin"
cat > "$concurrent_marker_bin/ln" <<EOF
#!/bin/sh
[ "\$1" = -T ] || exit 2
[ "\$2" = -- ] || exit 2
if [ "\$3" = '$concurrent_marker_output/.commit.tsv.tmp' ]; then
	printf '%s\n' foreign > "\$4" || exit 3
	exit 1
fi
exec '$real_ln' "\$@"
EOF
chmod +x "$concurrent_marker_bin/ln"
original_path=$PATH
PATH=$concurrent_marker_bin:$PATH
export PATH
if publish_baseline_artifact fail; then
	fail 'concurrent commit marker was accepted as publisher-owned'
fi
PATH=$original_path
export PATH
[ "$(cat "$concurrent_marker_output/commit.tsv")" = foreign ] || \
	fail 'concurrent commit marker was replaced'
abandon_baseline_artifact
[ "$(cat "$concurrent_marker_output/commit.tsv")" = foreign ] || \
	fail 'cleanup removed a concurrent commit marker'

start_baseline_artifact "$test_root/replaced-output"
replaced_output_staging=$baseline_artifact_work_dir
append_baseline_field result fail
write_complete_checksums
real_mv=$(command -v mv)
replace_bin=$test_root/replace-bin
mkdir "$replace_bin"
cat > "$replace_bin/ln" <<EOF
#!/bin/sh
[ "\$1" = -T ] || exit 2
[ "\$2" = -- ] || exit 2
if [ "\$3" = '$test_root/replaced-output/.commit.tsv.tmp' ]; then
	'$real_ln' "\$@" || exit \$?
	'$real_mv' -- '$test_root/replaced-output' '$test_root/displaced-artifact' || exit \$?
	mkdir -m 0700 -- '$test_root/replaced-output' || exit \$?
	printf '%s\n' foreign > '$test_root/replaced-output/foreign'
	exit 0
fi
exec '$real_ln' "\$@"
EOF
chmod +x "$replace_bin/ln"
original_path=$PATH
PATH=$replace_bin:$PATH
export PATH
if publish_baseline_artifact fail; then
	fail 'artifact publication accepted a replaced output directory'
fi
PATH=$original_path
export PATH
if abandon_baseline_artifact; then
	fail 'cleanup accepted a replaced committed output directory'
fi
[ -z "$baseline_artifact_work_dir" ] || \
	fail 'replaced publication cleanup retained stale staging ownership'
[ "$(cat "$test_root/replaced-output/foreign")" = foreign ] || \
	fail 'replaced publication modified the foreign output'
[ -f "$test_root/displaced-artifact/manifest.tsv" ] || \
	fail 'replaced publication lost the original artifact'
[ -f "$test_root/displaced-artifact/commit.tsv" ] || \
	fail 'replaced publication lost the committed marker'
[ ! -e "$replaced_output_staging" ] || \
	fail 'replaced publication recreated the original staging path'

(
	cd "$test_root"
	start_baseline_artifact relative-result
	append_baseline_field schema ajo.baseline.digitalocean.v2
	append_baseline_field result fail
	write_complete_checksums
	publish_baseline_artifact fail
)
[ -f "$test_root/relative-result/manifest.tsv" ] || fail 'relative output was not published'
[ -f "$test_root/relative-result/commit.tsv" ] || fail 'relative output was not committed'

space_output="$test_root/result with space"
start_failure_artifact "$space_output"
publish_baseline_artifact fail
[ -f "$space_output/commit.tsv" ] || \
	fail 'artifact output path containing a space was not published'

start_baseline_artifact "$test_root/replaced-before-append"
replaced_append_staging=$baseline_artifact_work_dir
replaced_append_original=$test_root/replaced-before-append.original
mv -- "$replaced_append_staging" "$replaced_append_original"
mkdir -m 0700 -- "$replaced_append_staging"
printf '%s\n' foreign > "$replaced_append_staging/manifest.tsv"
if append_baseline_field result fail; then
	fail 'append mutated a replaced baseline staging directory'
fi
[ "$(cat "$replaced_append_staging/manifest.tsv")" = foreign ] || \
	fail 'append changed a foreign manifest'
if abandon_baseline_artifact; then
	fail 'cleanup accepted a staging replacement after append rejection'
fi
rm -rf -- "$replaced_append_staging" "$replaced_append_original"

start_baseline_artifact "$test_root/replaced-before-copy"
replaced_copy_staging=$baseline_artifact_work_dir
replaced_copy_original=$test_root/replaced-before-copy.original
mv -- "$replaced_copy_staging" "$replaced_copy_original"
mkdir -m 0700 -- "$replaced_copy_staging"
printf '%s\n' foreign > "$replaced_copy_staging/evidence.txt"
if copy_baseline_file "$test_root/source.txt" evidence.txt; then
	fail 'copy mutated a replaced baseline staging directory'
fi
[ "$(cat "$replaced_copy_staging/evidence.txt")" = foreign ] || \
	fail 'copy changed foreign evidence'
if abandon_baseline_artifact; then
	fail 'cleanup accepted a staging replacement after copy rejection'
fi
rm -rf -- "$replaced_copy_staging" "$replaced_copy_original"

if [ "$mode_contract_supported" = true ]; then
	start_baseline_artifact "$test_root/mode-drift"
	mode_drift_staging=$baseline_artifact_work_dir
	chmod 0755 "$mode_drift_staging"
	if append_baseline_field result fail; then
		fail 'append accepted baseline staging mode drift'
	fi
	if copy_baseline_file "$test_root/source.txt" evidence.txt; then
		fail 'copy accepted baseline staging mode drift'
	fi
	[ ! -e "$mode_drift_staging/evidence.txt" ] || \
		fail 'copy wrote after baseline staging mode drift'
	if abandon_baseline_artifact; then
		fail 'cleanup accepted baseline staging mode drift'
	fi
	chmod 0700 "$mode_drift_staging"
	rm -rf -- "$mode_drift_staging"

	start_baseline_artifact "$test_root/owner-drift"
	owner_drift_staging=$baseline_artifact_work_dir
	owner_drift_bin=$test_root/owner-drift-bin
	mkdir "$owner_drift_bin"
	cat > "$owner_drift_bin/stat" <<EOF
#!/bin/sh
for owner_stat_argument do owner_stat_target=\$owner_stat_argument; done
if [ "\$2" = '%u:%a:%F' ] && [ "\$owner_stat_target" = '$owner_drift_staging' ]; then
	printf '%s\n' '999999:700:directory'
	exit 0
fi
exec '$real_stat' "\$@"
EOF
	chmod +x "$owner_drift_bin/stat"
	original_path=$PATH
	PATH=$owner_drift_bin:$PATH
	export PATH
	if append_baseline_field result fail; then
		fail 'append accepted baseline staging owner drift'
	fi
	PATH=$original_path
	export PATH
	abandon_baseline_artifact
	[ ! -e "$owner_drift_staging" ] || \
		fail 'owned staging remained after simulated owner drift ended'
fi

start_baseline_artifact "$test_root/capture-collision-output"
capture_collision_staging=$baseline_artifact_work_dir
printf '%s\n' foreign > "$capture_collision_staging/collision.txt"
if baseline_artifact_write_file collision.txt printf '%s\n' replacement; then
	fail 'runner writer replaced an existing evidence destination'
fi
[ "$(cat "$capture_collision_staging/collision.txt")" = foreign ] || \
	fail 'runner writer truncated an existing evidence destination'
if abandon_baseline_artifact; then
	fail 'cleanup accepted ambiguous runner writer state'
fi
[ "$(cat "$capture_collision_staging/collision.txt")" = foreign ] || \
	fail 'cleanup removed ambiguous runner writer state'
rm -rf -- "$capture_collision_staging"

start_baseline_artifact "$test_root/incomplete-pass"
append_baseline_field schema ajo.baseline.digitalocean.v2
append_baseline_field result pass
if publish_baseline_artifact pass; then
	fail 'incomplete passing artifact was accepted'
fi
abandon_baseline_artifact

start_baseline_artifact "$test_root/complete-pass"
complete_keys='
captured_at_unix source_commit source_tree source_snapshot_status source_tree_status
source_cleanup_status provider memory_mib cpu_count qemu_machine
qemu_acceleration builder_metrics_status builder_kernel_release
builder_alpine_release builder_qemu_version builder_apk_version
repository_gate_status builder_tools_status build_status build_duration_ms
build_output_discovery_status
artifact_status artifact_source_encoding artifact_source_bytes
artifact_source_sha256 artifact_qcow2_bytes artifact_qcow2_allocated_bytes
artifact_qcow2_virtual_bytes artifact_qcow2_sha256 artifact_evidence_status
build_output_publication_status build_output_integrity_status
metadata_status test_image_status qemu_start_status ssh_status
ssh_ready_duration_ms bootstrap_status bootstrap_ready_duration_ms bootstrap_semantics
guest_inventory_status guest_measurement_point guest_quiescence_seconds guest_memory_total_kib
filesystem_total_kib
filesystem_used_kib filesystem_available_kib filesystem_reserved_kib
package_count package_installed_bytes process_sampled_count process_skipped_count
process_rss_sum_kib process_excluded_count process_excluded_rss_sum_kib
openrc_runlevel_link_count openrc_enabled_service_count
openrc_started_service_count podman_pull_status
podman_pull_timeout_seconds podman_pull_duration_ms podman_start_status
podman_start_timeout_seconds podman_start_duration_ms
container_reference container_digest container_resolved_digest nginx_active
nginx_probe_status nginx_requests nginx_timeout_seconds nginx_total_ms nginx_mean_us
nginx_requests_per_second nginx_evidence_status evidence_validation_status qemu_stop_status
budget_profile budget_status metadata_stop_status metadata_network_cleanup_status
test_session_cleanup_status'
append_baseline_field schema ajo.baseline.digitalocean.v2
for complete_key in $complete_keys; do
	case $complete_key in
		provider) complete_value=digitalocean ;;
		memory_mib) complete_value=512 ;;
		cpu_count) complete_value=1 ;;
		qemu_machine) complete_value=q35 ;;
		qemu_acceleration) complete_value=kvm ;;
		artifact_source_encoding) complete_value=bzip2 ;;
		bootstrap_semantics) complete_value=first_post_ssh_observation_of_marker ;;
		guest_measurement_point) complete_value=idle_pre_workload_after_quiescence ;;
		guest_quiescence_seconds) complete_value=5 ;;
		guest_memory_total_kib) complete_value=500000 ;;
		source_commit) complete_value=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ;;
		source_tree) complete_value=dddddddddddddddddddddddddddddddddddddddd ;;
		builder_kernel_release) complete_value=6.12.1 ;;
		builder_alpine_release) complete_value=3.22.0 ;;
		builder_qemu_version) complete_value='QEMU emulator version 9.2.0' ;;
		builder_apk_version) complete_value='apk-tools 2.14.4' ;;
		artifact_source_bytes) complete_value=100 ;;
		artifact_qcow2_bytes) complete_value=200 ;;
		artifact_qcow2_allocated_bytes) complete_value=150 ;;
		artifact_qcow2_virtual_bytes) complete_value=1000 ;;
		filesystem_total_kib) complete_value=1000 ;;
		filesystem_used_kib) complete_value=100 ;;
		filesystem_available_kib) complete_value=850 ;;
		filesystem_reserved_kib) complete_value=50 ;;
		package_count) complete_value=2 ;;
		package_installed_bytes) complete_value=200 ;;
		process_sampled_count) complete_value=2 ;;
		process_skipped_count) complete_value=0 ;;
		process_rss_sum_kib) complete_value=20 ;;
		process_excluded_count) complete_value=1 ;;
		process_excluded_rss_sum_kib) complete_value=5 ;;
		openrc_runlevel_link_count|openrc_enabled_service_count|openrc_started_service_count)
			complete_value=1
			;;
		artifact_source_sha256|artifact_qcow2_sha256)
			complete_value=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
			;;
		container_digest|container_resolved_digest)
			complete_value=sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
			;;
		container_reference)
			complete_value=docker.io/library/alpine@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
			;;
		nginx_active) complete_value=true ;;
		nginx_requests) complete_value=100 ;;
		nginx_timeout_seconds) complete_value=60 ;;
		nginx_total_ms) complete_value=12 ;;
		nginx_mean_us) complete_value=120 ;;
		nginx_requests_per_second) complete_value=8333 ;;
		budget_profile) complete_value=ajo.baseline.digitalocean.phase2.v1 ;;
		podman_pull_timeout_seconds) complete_value=600 ;;
		podman_start_timeout_seconds) complete_value=120 ;;
		*_status) complete_value=pass ;;
		captured_at_unix|build_duration_ms|ssh_ready_duration_ms|bootstrap_ready_duration_ms|podman_pull_duration_ms|podman_start_duration_ms)
			complete_value=1
			;;
		*) complete_value=value ;;
	esac
	append_baseline_field "$complete_key" "$complete_value"
done
append_baseline_field failure_stage none
append_baseline_field failed_checks ''
append_baseline_field result pass
write_complete_evidence
cp "$baseline_artifact_work_dir/manifest.tsv" "$test_root/service-manifest.tsv"
awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "openrc_runlevel_link_count" { $2 = 2 }
	{ print }
' "$baseline_artifact_work_dir/manifest.tsv" > \
	"$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" \
	"$baseline_artifact_work_dir/manifest.tsv"
write_host_fixture "$baseline_artifact_work_dir/host.txt" \
	6.12.1 absent '' 2 2
awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "runlevel_link_count" {
		print "boot", "nginx", "false", "false"
		$2 = 2
	}
	{ print }
' "$baseline_artifact_work_dir/services.tsv" > \
	"$baseline_artifact_work_dir/services.changed"
mv "$baseline_artifact_work_dir/services.changed" \
	"$baseline_artifact_work_dir/services.tsv"
baseline_validate_services_evidence || \
	fail 'unresolved OpenRC runlevel link was rejected by its evidence schema'
awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "boot" && $2 == "nginx" { $4 = "true" }
	{ print }
' "$baseline_artifact_work_dir/services.tsv" > \
	"$baseline_artifact_work_dir/services.changed"
mv "$baseline_artifact_work_dir/services.changed" \
	"$baseline_artifact_work_dir/services.tsv"
if baseline_validate_services_evidence; then
	fail 'unresolved OpenRC service was accepted as started'
fi
cp "$test_root/service-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_evidence
baseline_validate_processes_evidence || \
	fail 'audited kernel thread row was rejected by its evidence schema'
write_complete_checksums
cp "$baseline_artifact_work_dir/manifest.tsv" "$test_root/complete-manifest.tsv"
sed 's/ajo[.]baseline[.]digitalocean[.]v2/ajo.baseline.digitalocean.v1/' \
	"$baseline_artifact_work_dir/manifest.tsv" > \
	"$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" \
	"$baseline_artifact_work_dir/manifest.tsv"
write_complete_checksums
if publish_baseline_artifact pass; then
	fail 'legacy complete baseline schema was accepted'
fi
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_evidence
sed 's/idle_pre_workload_after_quiescence/post_workload/' \
	"$baseline_artifact_work_dir/manifest.tsv" > "$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_checksums
if publish_baseline_artifact pass; then
	fail 'unexpected guest measurement semantics were accepted'
fi
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_checksums
awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "source_tree" { $2 = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd" }
	{ print }
' "$baseline_artifact_work_dir/manifest.tsv" > "$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_checksums
if publish_baseline_artifact pass; then
	fail 'passing artifact with mixed Git object formats was accepted'
fi
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_checksums
sed 's/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab/' \
	"$baseline_artifact_work_dir/manifest.tsv" > "$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" "$baseline_artifact_work_dir/manifest.tsv"
if publish_baseline_artifact pass; then
	fail 'passing artifact with a stale manifest checksum was accepted'
fi
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"
write_complete_checksums
printf '%s\n' tampered >> "$baseline_artifact_work_dir/build.log"
if publish_baseline_artifact pass; then
	fail 'passing artifact with stale checksums was accepted'
fi
write_complete_evidence
baseline_validate_host_text host.txt || \
	fail 'guest host evidence with an absent Alpine release marker was rejected'
baseline_validate_builder_evidence || \
	fail 'builder host evidence with a present Alpine release marker was rejected'

sed \
	-e 's/alpine_release_file_status=present/alpine_release_file_status=absent/' \
	-e 's/alpine_release=3[.]22[.]0/alpine_release=/' \
	"$baseline_artifact_work_dir/builder-host.txt" > \
	"$baseline_artifact_work_dir/builder-host.changed"
mv "$baseline_artifact_work_dir/builder-host.changed" \
	"$baseline_artifact_work_dir/builder-host.txt"
expect_semantic_rejection 'absent builder Alpine release marker was accepted'

sed 's/alpine_release=3[.]22[.]0/alpine_release=/' \
	"$baseline_artifact_work_dir/builder-host.txt" > \
	"$baseline_artifact_work_dir/builder-host.changed"
mv "$baseline_artifact_work_dir/builder-host.changed" \
	"$baseline_artifact_work_dir/builder-host.txt"
expect_semantic_rejection 'present builder Alpine release with an empty value was accepted'

sed 's/^alpine_release=$/alpine_release=3.22.0/' \
	"$baseline_artifact_work_dir/host.txt" > \
	"$baseline_artifact_work_dir/host.changed"
mv "$baseline_artifact_work_dir/host.changed" \
	"$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'absent guest Alpine release with a value was accepted'

sed 's/alpine_release_file_status=absent/alpine_release_file_status=unknown/' \
	"$baseline_artifact_work_dir/host.txt" > \
	"$baseline_artifact_work_dir/host.changed"
mv "$baseline_artifact_work_dir/host.changed" \
	"$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'unknown guest Alpine release status was accepted'

sed \
	-e 's/alpine_release_file_status=absent/alpine_release_file_status=present/' \
	-e 's/^alpine_release=$/alpine_release=3.22 bad/' \
	"$baseline_artifact_work_dir/host.txt" > \
	"$baseline_artifact_work_dir/host.changed"
mv "$baseline_artifact_work_dir/host.changed" \
	"$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'malformed present guest Alpine release was accepted'

sed 's/ajo[.]metrics[.]host[.]v2/ajo.metrics.host.v1/' \
	"$baseline_artifact_work_dir/host.txt" > \
	"$baseline_artifact_work_dir/host.changed"
mv "$baseline_artifact_work_dir/host.changed" \
	"$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'legacy guest host schema was accepted'

sed '/^alpine_release_file_status=/d' \
	"$baseline_artifact_work_dir/host.txt" > \
	"$baseline_artifact_work_dir/host.changed"
mv "$baseline_artifact_work_dir/host.changed" \
	"$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'guest host evidence missing release status was accepted'

printf '%s\n' 'unexpected=value' >> "$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'guest host evidence with an extra field was accepted'

printf 'schema\tajo.baseline.packages.v1\n' > "$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'schema-only package evidence was accepted'

for package_version_file in packages.tsv package-closures.tsv; do
	awk -F '\t' 'BEGIN { OFS = "\t" }
		$1 == "musl" { $2 = "garbage" }
		{ print }
	' "$baseline_artifact_work_dir/$package_version_file" > \
		"$baseline_artifact_work_dir/$package_version_file.changed"
	mv "$baseline_artifact_work_dir/$package_version_file.changed" \
		"$baseline_artifact_work_dir/$package_version_file"
done
expect_semantic_rejection 'invalid primary package version was accepted'

for package_version_file in packages.tsv package-closures.tsv; do
	awk -F '\t' 'BEGIN { OFS = "\t" }
		$1 == "musl" { $2 = "--help" }
		{ print }
	' "$baseline_artifact_work_dir/$package_version_file" > \
		"$baseline_artifact_work_dir/$package_version_file.changed"
	mv "$baseline_artifact_work_dir/$package_version_file.changed" \
		"$baseline_artifact_work_dir/$package_version_file"
done
expect_semantic_rejection 'option-shaped primary package version was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "musl" { $5 = $5 " unused=garbage" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'invalid unused provided capability version was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = ""; $5 = 0; $6 = 0 }
	{ print }
' "$baseline_artifact_work_dir/package-closures.tsv" > \
	"$baseline_artifact_work_dir/package-closures.changed"
mv "$baseline_artifact_work_dir/package-closures.changed" \
	"$baseline_artifact_work_dir/package-closures.tsv"
expect_semantic_rejection 'plausible but unresolved package dependency closure was accepted'

sed 's/musl>=9/musl>=10/' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'incompatible direct package dependency version was accepted'

sed 's/so:libc[.]musl-x86_64[.]so[.]1>=1[.]2/so:libc.musl-x86_64.so.1>=2/' \
	"$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'incompatible provided capability version was accepted'

sed 's/so:libc[.]musl-x86_64[.]so[.]1=1[.]2[.]5/so:libc.musl-x86_64.so.1/' \
	"$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'unversioned capability satisfied a versioned dependency'

sed \
	-e 's/so:libc[.]musl-x86_64[.]so[.]1>=1[.]2/so:libc.musl-x86_64.so.1/' \
	-e 's/so:libc[.]musl-x86_64[.]so[.]1=1[.]2[.]5/so:libc.musl-x86_64.so.1~1.2.5/' \
	"$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'malformed provided capability operator was accepted'

sed 's/musl>=9/musl~9/' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'unsupported fuzzy package constraint was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !musl>=9" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'installed package satisfying a conflict was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !musl>10" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
baseline_validate_package_closures_evidence || \
	fail 'non-matching package conflict was rejected'
write_complete_evidence

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !so:libc.musl-x86_64.so.1>=1.2" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'installed capability satisfying a conflict was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !no-such" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
baseline_validate_package_closures_evidence || \
	fail 'non-matching unversioned conflict was rejected'
write_complete_evidence

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !no-such~9" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'unsupported fuzzy non-matching conflict was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !no-such>=garbage" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'invalid non-matching conflict version was accepted'

awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "nginx" { $4 = $4 " !no-such>=1+2" }
	{ print }
' "$baseline_artifact_work_dir/packages.tsv" > \
	"$baseline_artifact_work_dir/packages.changed"
mv "$baseline_artifact_work_dir/packages.changed" \
	"$baseline_artifact_work_dir/packages.tsv"
expect_semantic_rejection 'APK-invalid non-matching conflict version was accepted'

printf 'nbd\t/dev/nbd0\t1024\n' >> \
	"$baseline_artifact_work_dir/build-resources-after.tsv"
expect_semantic_rejection 'changed build resource evidence was accepted'

for resource_file in build-resources-before.tsv build-resources-after.tsv; do
	printf 'nbd\t/dev/nbd0\t1024\nnbd\t/dev/nbd0\t2048\n' >> \
		"$baseline_artifact_work_dir/$resource_file"
done
expect_semantic_rejection 'contradictory build resource evidence was accepted'

sed 's/used_kib\t100/used_kib\t101/' "$baseline_artifact_work_dir/filesystem.tsv" > \
	"$baseline_artifact_work_dir/filesystem.changed"
mv "$baseline_artifact_work_dir/filesystem.changed" "$baseline_artifact_work_dir/filesystem.tsv"
expect_semantic_rejection 'filesystem evidence inconsistent with the manifest was accepted'

sed 's/rss_sum_kib\t20/rss_sum_kib\t21/' "$baseline_artifact_work_dir/processes.tsv" > \
	"$baseline_artifact_work_dir/processes.changed"
mv "$baseline_artifact_work_dir/processes.changed" "$baseline_artifact_work_dir/processes.tsv"
expect_semantic_rejection 'process evidence with an invalid RSS sum was accepted'

sed 's/process_skipped_count\t0/process_skipped_count\t1/' \
	"$baseline_artifact_work_dir/manifest.tsv" > \
	"$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" \
	"$baseline_artifact_work_dir/manifest.tsv"
sed 's/skipped_count\t0/skipped_count\t1/' \
	"$baseline_artifact_work_dir/processes.tsv" > \
	"$baseline_artifact_work_dir/processes.changed"
mv "$baseline_artifact_work_dir/processes.changed" \
	"$baseline_artifact_work_dir/processes.tsv"
expect_semantic_rejection 'passing artifact with an unaudited skipped process was accepted'
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"

sed 's/process_skipped_count\t0/process_skipped_count\t1/' \
	"$baseline_artifact_work_dir/manifest.tsv" > \
	"$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" \
	"$baseline_artifact_work_dir/manifest.tsv"
awk -F '\t' '
	$1 == "sampled_count" {
		print "4\tunavailable\tunavailable\tunavailable\tskipped\tunavailable"
	}
	{ print }
' "$baseline_artifact_work_dir/processes.tsv" > \
	"$baseline_artifact_work_dir/processes.changed"
mv "$baseline_artifact_work_dir/processes.changed" \
	"$baseline_artifact_work_dir/processes.tsv"
sed 's/skipped_count\t0/skipped_count\t1/' \
	"$baseline_artifact_work_dir/processes.tsv" > \
	"$baseline_artifact_work_dir/processes.changed"
mv "$baseline_artifact_work_dir/processes.changed" \
	"$baseline_artifact_work_dir/processes.tsv"
baseline_validate_processes_evidence || \
	fail 'audited skipped process row was rejected by its evidence schema'
expect_semantic_rejection 'passing artifact with an audited skipped process was accepted'
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"

sed 's/excluded\tcollector/excluded\tsession_ancestor/' \
	"$baseline_artifact_work_dir/processes.tsv" > \
	"$baseline_artifact_work_dir/processes.changed"
mv "$baseline_artifact_work_dir/processes.changed" "$baseline_artifact_work_dir/processes.tsv"
expect_semantic_rejection 'process evidence without one collector exclusion was accepted'

sed 's/default\tnginx\ttrue\ttrue/default\tnginx\ttrue\tfalse/' \
	"$baseline_artifact_work_dir/services.tsv" > "$baseline_artifact_work_dir/services.changed"
mv "$baseline_artifact_work_dir/services.changed" "$baseline_artifact_work_dir/services.tsv"
expect_semantic_rejection 'service evidence inconsistent with active nginx was accepted'

sed 's/pull_duration_ms\t1/pull_duration_ms\t2/' \
	"$baseline_artifact_work_dir/workload.tsv" > "$baseline_artifact_work_dir/workload.changed"
mv "$baseline_artifact_work_dir/workload.changed" "$baseline_artifact_work_dir/workload.tsv"
expect_semantic_rejection 'workload evidence inconsistent with the manifest was accepted'

sed 's/pull_timeout_seconds\t600/pull_timeout_seconds\t601/' \
	"$baseline_artifact_work_dir/workload.tsv" > "$baseline_artifact_work_dir/workload.changed"
mv "$baseline_artifact_work_dir/workload.changed" "$baseline_artifact_work_dir/workload.tsv"
expect_semantic_rejection 'workload timeout evidence inconsistent with the manifest was accepted'

sed 's/total_ms\t12/total_ms\t13/' "$baseline_artifact_work_dir/nginx.tsv" > \
	"$baseline_artifact_work_dir/nginx.changed"
mv "$baseline_artifact_work_dir/nginx.changed" "$baseline_artifact_work_dir/nginx.tsv"
expect_semantic_rejection 'nginx evidence inconsistent with the manifest was accepted'

sed 's/real 0[.]012/real 0.013/' "$baseline_artifact_work_dir/nginx-time.txt" > \
	"$baseline_artifact_work_dir/nginx-time.changed"
mv "$baseline_artifact_work_dir/nginx-time.changed" \
	"$baseline_artifact_work_dir/nginx-time.txt"
expect_semantic_rejection 'nginx timing inconsistent with the manifest was accepted'

sed 's/qemu_machine\tq35/qemu_machine\tpc/' "$baseline_artifact_work_dir/builder.tsv" > \
	"$baseline_artifact_work_dir/builder.changed"
mv "$baseline_artifact_work_dir/builder.changed" "$baseline_artifact_work_dir/builder.tsv"
expect_semantic_rejection 'builder evidence inconsistent with the manifest was accepted'

sed 's/source_bytes\t100/source_bytes\t101/' "$baseline_artifact_work_dir/artifact.tsv" > \
	"$baseline_artifact_work_dir/artifact.changed"
mv "$baseline_artifact_work_dir/artifact.changed" "$baseline_artifact_work_dir/artifact.tsv"
expect_semantic_rejection 'artifact evidence inconsistent with the manifest was accepted'

printf '%s\n' 'unexpected=value' >> "$baseline_artifact_work_dir/host.txt"
expect_semantic_rejection 'guest host evidence with an unknown field was accepted'

sed 's/memory_total_kib=500000/memory_total_kib=1048576/' \
	"$baseline_artifact_work_dir/host.txt" > "$baseline_artifact_work_dir/host.changed"
mv "$baseline_artifact_work_dir/host.changed" "$baseline_artifact_work_dir/host.txt"
sed 's/guest_memory_total_kib\t500000/guest_memory_total_kib\t1048576/' \
	"$baseline_artifact_work_dir/manifest.tsv" > \
	"$baseline_artifact_work_dir/manifest.changed"
mv "$baseline_artifact_work_dir/manifest.changed" \
	"$baseline_artifact_work_dir/manifest.tsv"
expect_semantic_rejection 'guest memory outside the configured 512 MiB profile was accepted'
cp "$test_root/complete-manifest.tsv" "$baseline_artifact_work_dir/manifest.tsv"

write_complete_checksums
grep -Ev ' [* ]build[.]log$' "$baseline_artifact_work_dir/checksums.sha256" > \
	"$test_root/incomplete-checksums.sha256"
cp "$test_root/incomplete-checksums.sha256" "$baseline_artifact_work_dir/checksums.sha256"
if publish_baseline_artifact pass; then
	fail 'passing artifact with incomplete checksum coverage was accepted'
fi
write_complete_checksums
publish_baseline_artifact pass
if ! grep -Fx 'result	pass' "$test_root/complete-pass/manifest.tsv" >/dev/null; then
	fail 'complete passing artifact did not publish its result'
fi
published_pass_before=$(published_artifact_fingerprint "$test_root/complete-pass") || \
	fail 'cannot fingerprint published passing artifact before verification'
verify_published_baseline_artifact "$test_root/complete-pass" pass || \
	fail 'valid published passing artifact was rejected'
published_pass_after=$(published_artifact_fingerprint "$test_root/complete-pass") || \
	fail 'cannot fingerprint published passing artifact after verification'
[ "$published_pass_after" = "$published_pass_before" ] || \
	fail 'published passing verification modified the artifact'
expect_published_rejection "$test_root/complete-pass" fail \
	'published passing artifact satisfied an expected failing result'

semantic_pass_tamper=$test_root/published-pass-semantic-tamper
copy_published_artifact "$test_root/complete-pass" "$semantic_pass_tamper"
awk -F '\t' 'BEGIN { OFS = "\t" }
	$1 == "provider" { $2 = "other" }
	{ print }
' "$semantic_pass_tamper/manifest.tsv" > "$test_root/pass-manifest-tamper.tsv"
mv "$test_root/pass-manifest-tamper.tsv" "$semantic_pass_tamper/manifest.tsv"
reseal_published_artifact "$semantic_pass_tamper" pass
expect_published_rejection "$semantic_pass_tamper" pass \
	'published verifier accepted checksum-consistent semantic tampering'

extra_pass_entry=$test_root/published-pass-extra-entry
copy_published_artifact "$test_root/complete-pass" "$extra_pass_entry"
printf '%s\n' unexpected > "$extra_pass_entry/unexpected.txt"
reseal_published_artifact "$extra_pass_entry" pass
expect_published_rejection "$extra_pass_entry" pass \
	'published verifier accepted a checksum-consistent unexpected passing entry'

missing_pass_entry=$test_root/published-pass-missing-entry
copy_published_artifact "$test_root/complete-pass" "$missing_pass_entry"
rm "$missing_pass_entry/build.log"
reseal_published_artifact "$missing_pass_entry" pass
expect_published_rejection "$missing_pass_entry" pass \
	'published verifier accepted checksum-consistent missing passing evidence'

sibling="$test_root/sibling"
mkdir "$sibling"
printf '%s\n' keep > "$sibling/keep"
preexisting_staging=$test_root/.unsafe-mktemp.tmp.$$
mkdir "$preexisting_staging"
printf '%s\n' foreign > "$preexisting_staging/foreign"
if start_baseline_artifact "$test_root/unsafe-mktemp"; then
	fail 'pre-existing exact staging path was accepted'
fi
[ "$(cat "$preexisting_staging/foreign")" = foreign ] || \
	fail 'pre-existing exact staging path was modified'
rm -rf -- "$preexisting_staging"
[ "$(cat "$sibling/keep")" = keep ] || fail 'pre-existing staging test modified a sibling'

start_baseline_artifact "$test_root/invalid-fields"
if append_baseline_field 'Bad-Key' value; then
	fail 'invalid manifest key was accepted'
fi
if append_baseline_field 'valid!' value; then
	fail 'invalid trailing character in manifest key was accepted'
fi
tab=$(printf '\tX')
tab=${tab%X}
if append_baseline_field valid "unsafe${tab}value"; then
	fail 'tab in manifest value was accepted'
fi
newline='first
second'
if append_baseline_field valid "$newline"; then
	fail 'newline in manifest value was accepted'
fi
carriage_return=$(printf '\r')
if append_baseline_field valid "unsafe${carriage_return}value"; then
	fail 'carriage return in manifest value was accepted'
fi
[ ! -s "$baseline_artifact_work_dir/manifest.tsv" ] || fail 'invalid fields emitted partial data'
if copy_baseline_file "$test_root/source.txt" '../escape'; then
	fail 'unsafe evidence filename was accepted'
fi
if copy_baseline_file "$test_root/source.txt" 'evidence.txt/escape'; then
	fail 'unsafe trailing evidence filename content was accepted'
fi
if copy_baseline_file "$test_root/missing" missing.txt; then
	fail 'missing evidence source was accepted'
fi

staging_dir=$baseline_artifact_work_dir
abandon_baseline_artifact
[ ! -e "$staging_dir" ] || fail 'owned staging directory was not removed'
[ "$(cat "$sibling/keep")" = keep ] || fail 'cleanup touched a sibling path'

start_baseline_artifact "$test_root/replaced-cleanup-output"
replaced_cleanup_staging=$baseline_artifact_work_dir
mv -- "$replaced_cleanup_staging" "$test_root/displaced-cleanup-artifact"
mkdir -- "$replaced_cleanup_staging"
printf '%s\n' foreign > "$replaced_cleanup_staging/foreign"
if abandon_baseline_artifact; then
	fail 'cleanup accepted a replaced staging directory'
fi
[ -z "$baseline_artifact_work_dir" ] || \
	fail 'replaced cleanup retained stale staging ownership'
[ "$(cat "$replaced_cleanup_staging/foreign")" = foreign ] || \
	fail 'cleanup modified the foreign staging replacement'
[ -f "$test_root/displaced-cleanup-artifact/manifest.tsv" ] || \
	fail 'cleanup replacement lost the original staging directory'

signal_bin=$test_root/signal-bin
mkdir "$signal_bin"
real_mkdir=$(command -v mkdir)
cat > "$signal_bin/mkdir" <<'EOF'
#!/bin/sh
"$AJO_TEST_REAL_MKDIR" "$@" || exit $?
for signal_argument do signal_target=$signal_argument; done
case $signal_target in
	*"$AJO_TEST_MKDIR_MATCH"*)
		printf '%s\n' "$signal_target" > "$AJO_TEST_MKDIR_MARKER" || exit 90
		kill "-$AJO_TEST_MKDIR_SIGNAL" 0 || exit 91
		;;
esac
EOF
chmod +x "$signal_bin/mkdir"
for creation_signal_case in HUP:129 INT:130 TERM:143; do
	creation_signal=${creation_signal_case%%:*}
	creation_signal_status=${creation_signal_case#*:}
	creation_marker=$test_root/start-$creation_signal.path
	if "$real_setsid" -w env \
		AJO_BASELINE_CREATION_HARNESS_ACTION=start \
		AJO_BASELINE_CREATION_HARNESS_OUTPUT="$test_root/signal-start-$creation_signal" \
		AJO_TEST_REAL_MKDIR="$real_mkdir" \
		AJO_TEST_MKDIR_MATCH=".signal-start-$creation_signal.tmp." \
		AJO_TEST_MKDIR_MARKER="$creation_marker" \
		AJO_TEST_MKDIR_SIGNAL="$creation_signal" \
		PATH="$signal_bin:$PATH" \
		"$test_shell" "$0"; then
		observed_creation_status=0
	else
		observed_creation_status=$?
	fi
	[ "$observed_creation_status" -eq "$creation_signal_status" ] || \
		fail "staging creation lost $creation_signal status"
	created_signal_path=$(cat "$creation_marker") || \
		fail 'staging creation signal did not record its exact path'
	[ -d "$created_signal_path" ] || \
		fail 'ambiguous staging creation was not preserved'
	rm -rf -- "$created_signal_path"

	reserve_output=$test_root/signal-output-$creation_signal
	reserve_marker=$test_root/reserve-$creation_signal.path
	if "$real_setsid" -w env \
		AJO_BASELINE_CREATION_HARNESS_ACTION=reserve \
		AJO_BASELINE_CREATION_HARNESS_OUTPUT="$reserve_output" \
		AJO_TEST_REAL_MKDIR="$real_mkdir" \
		AJO_TEST_MKDIR_MATCH="$reserve_output" \
		AJO_TEST_MKDIR_MARKER="$reserve_marker" \
		AJO_TEST_MKDIR_SIGNAL="$creation_signal" \
		PATH="$signal_bin:$PATH" \
		"$test_shell" "$0"; then
		observed_reserve_status=0
	else
		observed_reserve_status=$?
	fi
	[ "$observed_reserve_status" -eq "$creation_signal_status" ] || \
		fail "output reservation lost $creation_signal status"
	[ "$(cat "$reserve_marker")" = "$reserve_output" ] || \
		fail 'output reservation signal recorded the wrong path'
	[ -d "$reserve_output" ] || \
		fail 'ambiguous output reservation was not preserved'
	rm -rf -- "$reserve_output"
done

identity_signal_bin=$test_root/identity-signal-bin
mkdir "$identity_signal_bin"
real_stat=$(command -v stat)
cat > "$identity_signal_bin/stat" <<'EOF'
#!/bin/sh
for stat_argument do stat_target=$stat_argument; done
case $stat_target in
	*"$AJO_TEST_STAT_MATCH"*)
		stat_count=0
		[ ! -f "$AJO_TEST_STAT_COUNTER" ] || read -r stat_count < "$AJO_TEST_STAT_COUNTER"
		stat_count=$((stat_count + 1))
		printf '%s\n' "$stat_count" > "$AJO_TEST_STAT_COUNTER" || exit 90
		if [ "$stat_count" -eq "$AJO_TEST_STAT_OCCURRENCE" ]; then
			printf '%s\n' "$stat_target" > "$AJO_TEST_STAT_MARKER" || exit 91
			kill "-$AJO_TEST_STAT_SIGNAL" 0 || exit 92
		fi
		;;
esac
exec "$AJO_TEST_REAL_STAT" "$@"
EOF
chmod +x "$identity_signal_bin/stat"
for identity_signal_case in HUP:129 INT:130 TERM:143; do
	identity_signal=${identity_signal_case%%:*}
	identity_signal_status=${identity_signal_case#*:}
	identity_output=$test_root/identity-signal-$identity_signal
	identity_marker=$test_root/identity-$identity_signal.path
	identity_counter=$test_root/identity-$identity_signal.count
	if "$real_setsid" -w env \
		AJO_BASELINE_CREATION_HARNESS_ACTION=start \
		AJO_BASELINE_CREATION_HARNESS_OUTPUT="$identity_output" \
		AJO_TEST_REAL_STAT="$real_stat" \
		AJO_TEST_STAT_MATCH=".identity-signal-$identity_signal.tmp." \
		AJO_TEST_STAT_MARKER="$identity_marker" \
		AJO_TEST_STAT_COUNTER="$identity_counter" \
		AJO_TEST_STAT_OCCURRENCE=2 \
		AJO_TEST_STAT_SIGNAL="$identity_signal" \
		PATH="$identity_signal_bin:$PATH" \
		"$test_shell" "$0"; then
		observed_identity_status=0
	else
		observed_identity_status=$?
	fi
	[ "$observed_identity_status" -eq "$identity_signal_status" ] || \
		fail "staging identity transfer lost $identity_signal status"
	identity_signal_path=$(cat "$identity_marker") || \
		fail 'staging identity signal did not record its exact path'
	[ ! -e "$identity_signal_path" ] && [ ! -L "$identity_signal_path" ] || \
		fail 'identified staging creation signal leaked its owned directory'
done

restored_handler_output=$test_root/restored-handler
if env \
	AJO_BASELINE_CREATION_HARNESS_ACTION=restore \
	AJO_BASELINE_CREATION_HARNESS_OUTPUT=$restored_handler_output \
	"$test_shell" "$0"; then
	restored_handler_status=0
else
	restored_handler_status=$?
fi
[ "$restored_handler_status" -eq 77 ] || \
	fail 'artifact creation did not restore the harness HUP handler'
[ ! -e "$restored_handler_output" ] || \
	fail 'restored-handler probe leaked its owned staging directory'

set_budget_fixture_defaults() {
	budget_fixture_artifact_source_bytes=104857600
	budget_fixture_artifact_qcow2_bytes=209715200
	budget_fixture_artifact_qcow2_allocated_bytes=209715200
	budget_fixture_artifact_qcow2_virtual_bytes=2147483648
	budget_fixture_filesystem_used_kib=196608
	budget_fixture_filesystem_reserved_kib=131072
	budget_fixture_package_count=112
	budget_fixture_package_installed_bytes=184549376
	budget_fixture_process_rss_sum_kib=73728
	budget_fixture_openrc_runlevel_link_count=16
	budget_fixture_openrc_enabled_service_count=14
	budget_fixture_openrc_started_service_count=12
	budget_fixture_build_duration_ms=45000
	budget_fixture_ssh_ready_duration_ms=10000
	budget_fixture_bootstrap_ready_duration_ms=10000
	budget_fixture_podman_pull_duration_ms=30000
	budget_fixture_podman_start_duration_ms=1000
	budget_fixture_nginx_active=true
	budget_fixture_nginx_total_ms=500
	budget_fixture_nginx_mean_us=5000
	budget_fixture_nginx_requests_per_second=200
	budget_fixture_skip=
}

append_budget_fixture_field() {
	budget_fixture_key=$1
	budget_fixture_value=$2
	[ "$budget_fixture_skip" = "$budget_fixture_key" ] || \
		append_baseline_field "$budget_fixture_key" "$budget_fixture_value"
}

start_budget_fixture() {
	start_baseline_artifact "$1"
	append_baseline_field schema ajo.baseline.digitalocean.v2
	append_baseline_field provider digitalocean
	append_baseline_field memory_mib 512
	append_baseline_field cpu_count 1
	append_budget_fixture_field artifact_source_bytes \
		"$budget_fixture_artifact_source_bytes"
	append_budget_fixture_field artifact_qcow2_bytes \
		"$budget_fixture_artifact_qcow2_bytes"
	append_budget_fixture_field artifact_qcow2_allocated_bytes \
		"$budget_fixture_artifact_qcow2_allocated_bytes"
	append_budget_fixture_field artifact_qcow2_virtual_bytes \
		"$budget_fixture_artifact_qcow2_virtual_bytes"
	append_budget_fixture_field filesystem_used_kib \
		"$budget_fixture_filesystem_used_kib"
	append_budget_fixture_field filesystem_reserved_kib \
		"$budget_fixture_filesystem_reserved_kib"
	append_budget_fixture_field package_count "$budget_fixture_package_count"
	append_budget_fixture_field package_installed_bytes \
		"$budget_fixture_package_installed_bytes"
	append_budget_fixture_field process_rss_sum_kib \
		"$budget_fixture_process_rss_sum_kib"
	append_budget_fixture_field openrc_runlevel_link_count \
		"$budget_fixture_openrc_runlevel_link_count"
	append_budget_fixture_field openrc_enabled_service_count \
		"$budget_fixture_openrc_enabled_service_count"
	append_budget_fixture_field openrc_started_service_count \
		"$budget_fixture_openrc_started_service_count"
	append_budget_fixture_field build_duration_ms "$budget_fixture_build_duration_ms"
	append_budget_fixture_field ssh_ready_duration_ms \
		"$budget_fixture_ssh_ready_duration_ms"
	append_budget_fixture_field bootstrap_ready_duration_ms \
		"$budget_fixture_bootstrap_ready_duration_ms"
	append_budget_fixture_field podman_pull_duration_ms \
		"$budget_fixture_podman_pull_duration_ms"
	append_budget_fixture_field podman_start_duration_ms \
		"$budget_fixture_podman_start_duration_ms"
	append_budget_fixture_field nginx_active "$budget_fixture_nginx_active"
	append_budget_fixture_field nginx_total_ms "$budget_fixture_nginx_total_ms"
	append_budget_fixture_field nginx_mean_us "$budget_fixture_nginx_mean_us"
	append_budget_fixture_field nginx_requests_per_second \
		"$budget_fixture_nginx_requests_per_second"
}

baseline_budget_result=
set_budget_fixture_defaults
start_budget_fixture "$test_root/budget-boundary-output"
baseline_evaluate_budgets || fail 'exact budget boundaries were rejected'
[ "$baseline_budget_result" = pass ] || fail 'exact budget boundaries did not pass'
append_baseline_field budget_profile ajo.baseline.digitalocean.phase2.v1
append_baseline_field budget_status "$baseline_budget_result"
budget_report=$baseline_artifact_work_dir/budgets.tsv
baseline_validate_budget_evidence || fail 'valid budget evidence was rejected'
grep -Fqx 'schema	ajo.baseline.budgets.v1' "$budget_report" || \
	fail 'budget evidence omitted its schema'
grep -Fqx 'profile	ajo.baseline.digitalocean.phase2.v1' "$budget_report" || \
	fail 'budget evidence omitted its profile'
[ "$(grep -c 'hard	le.*pass$' "$budget_report")" -eq 12 ] || \
	fail 'budget evidence omitted hard boundary rows'
[ "$(grep -c 'monitor	.*pass$' "$budget_report")" -eq 8 ] || \
	fail 'budget evidence omitted monitor boundary rows'
grep -Fqx 'result	pass' "$budget_report" || \
	fail 'budget evidence omitted its passing result'
cp "$baseline_artifact_work_dir/manifest.tsv" "$test_root/budget-valid-manifest.tsv"
cp "$budget_report" "$test_root/budget-valid-report.tsv"
expect_budget_evidence_rejection() {
	budget_rejection_message=$1
	if baseline_validate_budget_evidence; then
		fail "$budget_rejection_message"
	fi
	cp "$test_root/budget-valid-manifest.tsv" \
		"$baseline_artifact_work_dir/manifest.tsv"
	cp "$test_root/budget-valid-report.tsv" "$budget_report"
}
sed 's/phase2[.]v1/phase2.v2/' "$baseline_artifact_work_dir/manifest.tsv" > \
	"$test_root/budget-tampered-manifest.tsv"
cp "$test_root/budget-tampered-manifest.tsv" \
	"$baseline_artifact_work_dir/manifest.tsv"
expect_budget_evidence_rejection 'unknown budget profile was accepted'
sed 's/budget_status	pass/budget_status	fail/' \
	"$baseline_artifact_work_dir/manifest.tsv" > \
	"$test_root/budget-tampered-manifest.tsv"
cp "$test_root/budget-tampered-manifest.tsv" \
	"$baseline_artifact_work_dir/manifest.tsv"
expect_budget_evidence_rejection 'incorrect budget status was accepted'
sed 's/artifact_source_bytes	hard	le	104857600/artifact_source_bytes	hard	le	104857601/' \
	"$budget_report" > "$test_root/budget-tampered-report.tsv"
cp "$test_root/budget-tampered-report.tsv" "$budget_report"
expect_budget_evidence_rejection 'tampered budget limit was accepted'
sed 's/artifact_source_bytes	hard	le	104857600	104857600/artifact_source_bytes	hard	le	104857600	104857599/' \
	"$budget_report" > "$test_root/budget-tampered-report.tsv"
cp "$test_root/budget-tampered-report.tsv" "$budget_report"
expect_budget_evidence_rejection 'tampered budget actual value was accepted'
sed 's/artifact_source_bytes	hard	le	104857600	104857600	pass/artifact_source_bytes	hard	le	104857600	104857600	fail/' \
	"$budget_report" > "$test_root/budget-tampered-report.tsv"
cp "$test_root/budget-tampered-report.tsv" "$budget_report"
expect_budget_evidence_rejection 'tampered budget result was accepted'
budget_duplicate_row=$(grep '^artifact_source_bytes	' "$budget_report") || \
	fail 'cannot capture valid budget row for duplicate test'
printf '%s\n' "$budget_duplicate_row" >> "$budget_report"
expect_budget_evidence_rejection 'duplicate budget row was accepted'
printf 'unknown_metric\thard\tle\t1\t1\tpass\n' >> "$budget_report"
expect_budget_evidence_rejection 'unknown budget row was accepted'
abandon_baseline_artifact

cat > "$test_root/hard-budget-cases" <<'EOF'
artifact_source_bytes 104857601
artifact_qcow2_bytes 209715201
artifact_qcow2_allocated_bytes 209715201
artifact_qcow2_virtual_bytes 2147483649
filesystem_used_kib 196609
filesystem_reserved_kib 131073
package_count 113
package_installed_bytes 184549377
process_rss_sum_kib 73729
openrc_runlevel_link_count 17
openrc_enabled_service_count 15
openrc_started_service_count 13
EOF
budget_case_number=0
while read -r budget_case_key budget_case_value; do
	set_budget_fixture_defaults
	case $budget_case_key in
		artifact_source_bytes) budget_fixture_artifact_source_bytes=$budget_case_value ;;
		artifact_qcow2_bytes) budget_fixture_artifact_qcow2_bytes=$budget_case_value ;;
		artifact_qcow2_allocated_bytes) budget_fixture_artifact_qcow2_allocated_bytes=$budget_case_value ;;
		artifact_qcow2_virtual_bytes) budget_fixture_artifact_qcow2_virtual_bytes=$budget_case_value ;;
		filesystem_used_kib) budget_fixture_filesystem_used_kib=$budget_case_value ;;
		filesystem_reserved_kib) budget_fixture_filesystem_reserved_kib=$budget_case_value ;;
		package_count) budget_fixture_package_count=$budget_case_value ;;
		package_installed_bytes) budget_fixture_package_installed_bytes=$budget_case_value ;;
		process_rss_sum_kib) budget_fixture_process_rss_sum_kib=$budget_case_value ;;
		openrc_runlevel_link_count) budget_fixture_openrc_runlevel_link_count=$budget_case_value ;;
		openrc_enabled_service_count) budget_fixture_openrc_enabled_service_count=$budget_case_value ;;
		openrc_started_service_count) budget_fixture_openrc_started_service_count=$budget_case_value ;;
		*) fail 'unknown hard budget test case' ;;
	esac
	budget_case_number=$((budget_case_number + 1))
	start_budget_fixture "$test_root/budget-hard-$budget_case_number-output"
	baseline_evaluate_budgets || fail 'hard budget exceedance could not be evaluated'
	[ "$baseline_budget_result" = fail ] || \
		fail "hard budget exceedance passed: $budget_case_key"
	append_baseline_field budget_profile ajo.baseline.digitalocean.phase2.v1
	append_baseline_field budget_status "$baseline_budget_result"
	awk -F '\t' -v metric="$budget_case_key" -v actual="$budget_case_value" '
		$1 == metric && $2 == "hard" && $3 == "le" &&
			$5 == actual && $6 == "fail" { count++ }
		END { exit count == 1 ? 0 : 1 }
	' "$baseline_artifact_work_dir/budgets.tsv" || \
		fail "hard budget failure was not evidenced: $budget_case_key"
	baseline_validate_budget_evidence || \
		fail 'well-formed failing budget evidence was rejected'
	abandon_baseline_artifact
done < "$test_root/hard-budget-cases"

set_budget_fixture_defaults
budget_fixture_build_duration_ms=45001
budget_fixture_ssh_ready_duration_ms=10001
budget_fixture_bootstrap_ready_duration_ms=10001
budget_fixture_podman_pull_duration_ms=30001
budget_fixture_podman_start_duration_ms=1001
budget_fixture_nginx_total_ms=501
budget_fixture_nginx_mean_us=5001
budget_fixture_nginx_requests_per_second=199
start_budget_fixture "$test_root/budget-monitor-output"
baseline_evaluate_budgets || fail 'monitor exceedances could not be evaluated'
[ "$baseline_budget_result" = pass ] || fail 'monitor exceedances failed hard budgets'
[ "$(grep -c 'monitor	.*fail$' "$baseline_artifact_work_dir/budgets.tsv")" -eq 8 ] || \
	fail 'monitor exceedances were not fully evidenced'
grep -Fqx 'result	pass' "$baseline_artifact_work_dir/budgets.tsv" || \
	fail 'monitor exceedances changed the overall budget result'
abandon_baseline_artifact

set_budget_fixture_defaults
budget_fixture_nginx_active=false
budget_fixture_nginx_total_ms=not_measured
budget_fixture_nginx_mean_us=not_measured
budget_fixture_nginx_requests_per_second=not_measured
start_budget_fixture "$test_root/budget-nginx-inactive-output"
baseline_evaluate_budgets || fail 'inactive nginx budget could not be evaluated'
[ "$baseline_budget_result" = pass ] || fail 'inactive nginx failed hard budgets'
[ "$(grep -c 'nginx_.*monitor	.*skipped$' "$baseline_artifact_work_dir/budgets.tsv")" -eq 3 ] || \
	fail 'inactive nginx did not produce skipped monitor rows'
append_baseline_field budget_profile ajo.baseline.digitalocean.phase2.v1
append_baseline_field budget_status "$baseline_budget_result"
baseline_validate_budget_evidence || \
	fail 'valid inactive nginx budget evidence was rejected'
abandon_baseline_artifact

set_budget_fixture_defaults
budget_fixture_skip=package_count
start_budget_fixture "$test_root/budget-missing-output"
if baseline_evaluate_budgets >/dev/null 2>&1; then
	fail 'budget evaluation accepted a missing metric'
fi
[ ! -e "$baseline_artifact_work_dir/budgets.tsv" ] || \
	fail 'invalid budget input published partial evidence'
abandon_baseline_artifact

set_budget_fixture_defaults
budget_fixture_package_count=invalid
start_budget_fixture "$test_root/budget-malformed-output"
if baseline_evaluate_budgets >/dev/null 2>&1; then
	fail 'budget evaluation accepted a malformed metric'
fi
[ ! -e "$baseline_artifact_work_dir/budgets.tsv" ] || \
	fail 'malformed budget input published partial evidence'
abandon_baseline_artifact

set_budget_fixture_defaults
budget_fixture_build_duration_ms=999999999999999999999999999999999999
start_budget_fixture "$test_root/budget-overflow-output"
if baseline_evaluate_budgets >/dev/null 2>&1; then
	fail 'budget evaluation accepted an out-of-range integer'
fi
[ ! -e "$baseline_artifact_work_dir/budgets.tsv" ] || \
	fail 'out-of-range budget input published partial evidence'
abandon_baseline_artifact

set_budget_fixture_defaults
start_budget_fixture "$test_root/budget-duplicate-output"
printf 'package_count\t112\n' >> "$baseline_artifact_work_dir/manifest.tsv"
if baseline_evaluate_budgets >/dev/null 2>&1; then
	fail 'budget evaluation accepted a duplicate metric'
fi
[ ! -e "$baseline_artifact_work_dir/budgets.tsv" ] || \
	fail 'duplicate budget input published partial evidence'
abandon_baseline_artifact

set_budget_fixture_defaults
start_budget_fixture "$test_root/budget-create-only-output"
baseline_artifact_write_file budgets.tsv printf 'foreign\n'
if baseline_evaluate_budgets >/dev/null 2>&1; then
	fail 'budget evaluation replaced a pre-existing report'
fi
[ "$(cat "$baseline_artifact_work_dir/budgets.tsv")" = foreign ] || \
	fail 'budget evaluation modified a pre-existing report'
# The artifact module deliberately relinquishes staging ownership when a
# destination already exists. The enclosing private test root still owns cleanup.
reset_baseline_artifact_state

if publish_baseline_artifact pass; then
	fail 'publication without an active artifact was accepted'
fi
printf '[ajo] baseline artifact tests passed\n'
