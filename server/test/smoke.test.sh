#!/bin/sh
set -eu

LC_ALL=C
export LC_ALL

case $0 in
	*/*) test_parent=${0%/*} ;;
	*) test_parent=. ;;
esac
if ! test_dir=$(CDPATH='' cd -- "$test_parent" 2>/dev/null && pwd -P); then
	printf '[ajo] [error] smoke helper test: cannot resolve test directory\n' >&2
	exit 1
fi
subject=$test_dir/smoke.sh

fail() {
	printf '[ajo] [error] smoke helper test: %s\n' "$*" >&2
	exit 1
}

for required_command in awk cmp grep mktemp rm sort stat; do
	if ! command -v "$required_command" >/dev/null 2>&1; then
		fail "required command not found: $required_command"
	fi
done

if [ ! -f "$subject" ] || [ -L "$subject" ]; then
	fail 'smoke.sh is missing or unsafe'
fi

test_path_identity() {
	test_identity_path=$1
	if [ ! -e "$test_identity_path" ] || [ -L "$test_identity_path" ]; then
		return 1
	fi
	stat -c '%d:%i:%F' -- "$test_identity_path" 2>/dev/null
}

test_root=$(mktemp -d /tmp/ajo-smoke-test.XXXXXX) ||
	fail 'cannot create temporary directory'
case $test_root in
	/tmp/ajo-smoke-test.??????) ;;
	*) fail 'mktemp returned an unsafe temporary path' ;;
esac
test_root_identity=$(test_path_identity "$test_root") ||
	fail 'cannot identify temporary directory'

cleanup_test() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case $test_root in
		/tmp/ajo-smoke-test.??????)
			current_test_root_identity=$(
				test_path_identity "$test_root"
			) || current_test_root_identity=
			if [ "$current_test_root_identity" != \
				"$test_root_identity" ]
			then
				printf '%s\n' \
					'[ajo] [error] smoke helper test: refusing to remove an unowned temporary directory' >&2
				cleanup_status=1
			elif ! rm -rf -- "$test_root"; then
				printf '%s\n' \
					'[ajo] [error] smoke helper test: cannot remove the owned temporary directory' >&2
				cleanup_status=1
			fi
			;;
		*)
			printf '%s\n' \
				'[ajo] [error] smoke helper test: refusing to remove an unsafe temporary path' >&2
			cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}
trap cleanup_test EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

helper_library=$test_root/smoke-helpers.sh
if ! awk '
	$0 == "if [ \"$#\" -ne 1 ] || [ -z \"$1\" ]; then" {
		found = 1
		exit
	}
	{ print }
	END { exit found ? 0 : 1 }
' "$subject" > "$helper_library"
then
	fail 'cannot extract smoke helper region at the guarded main sentinel'
fi

ready_log=$test_root/ready.serial.log
degraded_log=$test_root/degraded.serial.log
no_marker_log=$test_root/no-marker.serial.log
service_started_log=$test_root/service-started.serial.log
unsealed_log=$test_root/unsealed.serial.log
early_seal_log=$test_root/early-seal.serial.log
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] metadata-sealed uid=1000 address=169.254.169.254' \
	'[ajo] host-ready growth_occurred=yes filesystem_size_bytes=2147483648' \
	'[ajo] result=ready machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	' * Starting local ...' \
	'ajo-server login:' > "$ready_log"
# A ready boot that never sealed: the tenant boundary silently absent.
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] host-ready growth_occurred=yes filesystem_size_bytes=2147483648' \
	'[ajo] result=ready machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'ajo-server login:' > "$unsealed_log"
# Sealed before the host earned it: a boundary claimed ahead of Owner access.
printf '%s\r\n' \
	'[ajo] metadata-sealed uid=1000 address=169.254.169.254' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] host-ready growth_occurred=yes filesystem_size_bytes=2147483648' \
	'ajo-server login:' > "$early_seal_log"
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] result=degraded machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=0' \
	'[ajo] [error] first boot degraded: imds_public_keys_invalid' \
	' * ERROR: ajo-first-boot failed to start' \
	'ajo-server login:' > "$degraded_log"
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] result=degraded machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=0' \
	'[ajo] [error] first boot degraded: imds_public_keys_invalid' > "$no_marker_log"
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] host-ready growth_occurred=yes filesystem_size_bytes=2147483648' \
	'[ajo] result=ready machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	' * Starting sshd ...' \
	'ajo-server login:' > "$service_started_log"

expected_requests='GET /metadata/v1/hostname
GET /metadata/v1/id
GET /metadata/v1/public-keys'
exact_requests=$test_root/exact.requests
different_requests=$test_root/different.requests
subset_requests=$test_root/subset.requests
printf '%s\n' \
	'GET /metadata/v1/public-keys' \
	'GET /metadata/v1/id' \
	'GET /metadata/v1/hostname' > "$exact_requests"
printf '%s\n' \
	'GET /metadata/v1/hostname' \
	'GET /metadata/v1/id' \
	'GET /metadata/v1/user-data' > "$different_requests"
printf '%s\n' \
	'GET /metadata/v1/hostname' \
	'GET /metadata/v1/id' > "$subset_requests"

# Source only the function region. The exact main sentinel above prevents a
# line-number drift from silently turning this suite into a test of no code.
# shellcheck source=/dev/null
. "$helper_library"

helper_stdout=$test_root/helper.stdout
helper_stderr=$test_root/helper.stderr
expected_stderr=$test_root/expected.stderr

run_helper() {
	helper_fixture=$1
	shift
	: > "$helper_stdout"
	: > "$helper_stderr"
	if (
		serial_log=$helper_fixture
		export serial_log
		"$@"
	) > "$helper_stdout" 2> "$helper_stderr"
	then
		helper_status=0
	else
		helper_status=$?
	fi
}

passed=0
expect_accept() {
	case_name=$1
	helper_fixture=$2
	shift 2
	run_helper "$helper_fixture" "$@"
	if [ "$helper_status" -ne 0 ]; then
		fail "$case_name returned status $helper_status instead of 0"
	fi
	if [ -s "$helper_stdout" ] || [ -s "$helper_stderr" ]; then
		fail "$case_name emitted output"
	fi
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$case_name"
}

expect_reject() {
	case_name=$1
	helper_fixture=$2
	expected_error=$3
	shift 3
	run_helper "$helper_fixture" "$@"
	if [ "$helper_status" -ne 1 ]; then
		fail "$case_name returned status $helper_status instead of 1"
	fi
	if [ -s "$helper_stdout" ]; then
		fail "$case_name emitted stdout"
	fi
	printf '%s\n' "$expected_error" > "$expected_stderr"
	if ! cmp -s "$expected_stderr" "$helper_stderr"; then
		fail "$case_name did not emit the exact expected stderr message"
	fi
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$case_name"
}

expect_accept \
	'assert_log_absent accepts a completed log without the pattern' \
	"$ready_log" \
	assert_log_absent \
	'degraded result was present' \
	'[ajo] result=degraded'
expect_reject \
	'assert_log_absent rejects a present pattern' \
	"$ready_log" \
	'[ajo] [error] ready result was present' \
	assert_log_absent \
	'ready result was present' \
	'[ajo] result=ready'
expect_reject \
	'assert_log_absent rejects a log without the terminal marker' \
	"$no_marker_log" \
	'[ajo] [error] cannot assert absent log content before the terminal login marker' \
	assert_log_absent \
	'host-ready was present' \
	'[ajo] host-ready'

expect_accept \
	'assert_boot_requests accepts the exact request set' \
	"$ready_log" \
	assert_boot_requests \
	'fixture boot' \
	"$exact_requests" \
	"$expected_requests"
expect_reject \
	'assert_boot_requests rejects a different request set' \
	"$ready_log" \
	'[ajo] [error] fixture boot metadata request set does not match the expected leaves' \
	assert_boot_requests \
	'fixture boot' \
	"$different_requests" \
	"$expected_requests"
expect_reject \
	'assert_boot_requests rejects a strict subset' \
	"$ready_log" \
	'[ajo] [error] fixture boot metadata request set does not match the expected leaves' \
	assert_boot_requests \
	'fixture boot' \
	"$subset_requests" \
	"$expected_requests"

expect_accept \
	'assert_degraded_result accepts the expected degraded result' \
	"$degraded_log" \
	assert_degraded_result \
	'fixture boot' \
	degraded \
	"$degraded_log" \
	imds_public_keys_invalid
expect_reject \
	'assert_degraded_result rejects result=ready' \
	"$ready_log" \
	'[ajo] [error] fixture boot reported result=ready instead of degraded' \
	assert_degraded_result \
	'fixture boot' \
	ready \
	"$ready_log" \
	imds_public_keys_invalid

expect_accept \
	'assert_service_not_started accepts an absent service after the marker' \
	"$ready_log" \
	assert_service_not_started \
	nginx
expect_reject \
	'assert_service_not_started rejects a started service' \
	"$service_started_log" \
	'[ajo] [error] sshd started unexpectedly' \
	assert_service_not_started \
	sshd
expect_reject \
	'assert_service_not_started rejects a log without the terminal marker' \
	"$no_marker_log" \
	'[ajo] [error] cannot assert an unstarted service before the terminal login marker' \
	assert_service_not_started \
	nginx

expect_accept \
	'assert_metadata_sealed accepts a ready boot that sealed after access-ready' \
	"$ready_log" \
	assert_metadata_sealed \
	'fixture boot' \
	"$ready_log"
expect_reject \
	'assert_metadata_sealed rejects a ready boot that never sealed' \
	"$unsealed_log" \
	'[ajo] [error] fixture boot did not seal the metadata route' \
	assert_metadata_sealed \
	'fixture boot' \
	"$unsealed_log"
expect_reject \
	'assert_metadata_sealed rejects a seal claimed before access-ready' \
	"$early_seal_log" \
	'[ajo] [error] fixture boot sealed the metadata route before reporting access-ready' \
	assert_metadata_sealed \
	'fixture boot' \
	"$early_seal_log"
expect_reject \
	'assert_metadata_sealed rejects a log without the terminal marker' \
	"$no_marker_log" \
	'[ajo] [error] cannot judge fixture boot metadata seal before the terminal login marker' \
	assert_metadata_sealed \
	'fixture boot' \
	"$no_marker_log"

expect_accept \
	'assert_metadata_not_sealed accepts a degraded boot that stayed reachable' \
	"$degraded_log" \
	assert_metadata_not_sealed \
	'fixture fault' \
	"$degraded_log"
expect_reject \
	'assert_metadata_not_sealed rejects a boot sealed without reaching ready' \
	"$ready_log" \
	'[ajo] [error] fixture fault sealed the metadata route without reaching ready' \
	assert_metadata_not_sealed \
	'fixture fault' \
	"$ready_log"

printf '[ajo] smoke helper contract passed: %s cases\n' "$passed"
