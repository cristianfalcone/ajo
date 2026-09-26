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

for required_command in awk cmp grep mktemp rm sed sort stat; do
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
late_seal_log=$test_root/late-seal.serial.log
after_access_log=$test_root/after-access.serial.log
after_access_unsealed_log=$test_root/after-access-unsealed.serial.log
pre_access_seal_log=$test_root/pre-access-seal.serial.log
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] metadata-sealed uid=1000 address=169.254.169.254' \
	'[ajo] resource-boundaries-ready cgroup=memory,cpu,pids quota=project storage_floor=measured' \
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
# Sealed last: growth or boundaries could have degraded the host with it open.
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] resource-boundaries-ready cgroup=memory,cpu,pids quota=project storage_floor=measured' \
	'[ajo] metadata-sealed uid=1000 address=169.254.169.254' \
	'[ajo] host-ready growth_occurred=yes filesystem_size_bytes=2147483648' \
	'ajo-server login:' > "$late_seal_log"
# Degraded after access: sshd still starts, so the seal must already be in.
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] metadata-sealed uid=1000 address=169.254.169.254' \
	'[ajo] result=degraded machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] [error] first boot degraded: resource_boundaries_failed' \
	' * Starting sshd ...' \
	'ajo-server login:' > "$after_access_log"
printf '%s\r\n' \
	' * Establish Ajo host identity and Owner access ...[ajo] access-ready instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] result=degraded machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=1' \
	'[ajo] [error] first boot degraded: resource_boundaries_failed' \
	' * Starting sshd ...' \
	'ajo-server login:' > "$after_access_unsealed_log"
printf '%s\r\n' \
	'[ajo] metadata-sealed uid=1000 address=169.254.169.254' \
	' * Establish Ajo host identity and Owner access ...[ajo] result=degraded machine_id=0123456789abcdef0123456789abcdef host_key_fingerprint=SHA256:fixture instance_id=123456789 hostname=ajo-server authorized_key_count=0' \
	'[ajo] [error] first boot degraded: imds_public_keys_invalid' \
	'ajo-server login:' > "$pre_access_seal_log"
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

# The budget rows the library declares. A case that drives an enforcement or a
# comparator the shipped rows do not use overrides this and arrange_healthy_guest
# puts it back, so the evaluator is exercised on every branch it has.
default_guest_budgets=$guest_budgets

helper_stdout=$test_root/helper.stdout
helper_stderr=$test_root/helper.stderr
expected_stdout=$test_root/expected.stdout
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

# The budget assertion reports every number it measured, in budget or not, and
# it reports them on the way to failing too. Judging it on its exit status alone
# would be judging a decoration, and the two helpers above cannot see stdout on a
# rejection at all, so this one takes the whole result: the values reported, the
# message, and the status.
expect_measured() {
	case_name=$1
	helper_fixture=$2
	expected_status=$3
	expected_report=$4
	expected_message=$5
	shift 5
	run_helper "$helper_fixture" "$@"
	if [ "$helper_status" -ne "$expected_status" ]; then
		fail "$case_name returned status $helper_status instead of $expected_status"
	fi
	if [ -z "$expected_report" ]; then
		if [ -s "$helper_stdout" ]; then
			fail "$case_name reported values it had not measured"
		fi
	else
		printf '%s\n' "$expected_report" > "$expected_stdout"
		if ! cmp -s "$expected_stdout" "$helper_stdout"; then
			fail "$case_name did not report the exact expected values"
		fi
	fi
	if [ -z "$expected_message" ]; then
		if [ -s "$helper_stderr" ]; then
			fail "$case_name emitted an unexpected message"
		fi
	else
		printf '%s\n' "$expected_message" > "$expected_stderr"
		if ! cmp -s "$expected_stderr" "$helper_stderr"; then
			fail "$case_name did not emit the exact expected message"
		fi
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
	'[ajo] [error] fixture boot did not seal the metadata route right after access-ready' \
	assert_metadata_sealed \
	'fixture boot' \
	"$early_seal_log"
expect_reject \
	'assert_metadata_sealed rejects a seal after later first-boot steps' \
	"$late_seal_log" \
	'[ajo] [error] fixture boot did not seal the metadata route right after access-ready' \
	assert_metadata_sealed \
	'fixture boot' \
	"$late_seal_log"
expect_accept \
	'assert_metadata_sealed accepts a boot degraded after access that sealed' \
	"$after_access_log" \
	assert_metadata_sealed \
	'fixture boot' \
	"$after_access_log"
expect_reject \
	'assert_metadata_sealed rejects a boot degraded after access unsealed' \
	"$after_access_unsealed_log" \
	'[ajo] [error] fixture boot did not seal the metadata route' \
	assert_metadata_sealed \
	'fixture boot' \
	"$after_access_unsealed_log"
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
	'assert_metadata_not_sealed rejects a pre-access boot that sealed' \
	"$pre_access_seal_log" \
	'[ajo] [error] fixture fault sealed the metadata route before access-ready' \
	assert_metadata_not_sealed \
	'fixture fault' \
	"$pre_access_seal_log"
expect_reject \
	'assert_metadata_not_sealed rejects a boot that reached access-ready' \
	"$after_access_unsealed_log" \
	'[ajo] [error] fixture fault reached access-ready, so it must be sealed' \
	assert_metadata_not_sealed \
	'fixture fault' \
	"$after_access_unsealed_log"

# The live assertions judge a running guest instead of a serial log, so there is
# no fixture file to hand them. They all reach the guest through one function,
# and shadowing it is what makes them testable at all -- which matters most for
# exactly these, because an assertion nobody has watched reject is a decoration.
#
# Only what the real helpers expand before the seam is reached: the client
# options are on the other side of it and never evaluated here. Exported for the
# same reason `serial_log` is -- the library is sourced, not read.
owner_key=$test_root/owner-key
metadata_hostname=ajo-server
export owner_key metadata_hostname

# Nothing here is waiting for sshd to come up.
sleep() {
	:
}

# Reaching the guest over HTTP is the other harness seam and has its own boot to
# prove it; here it would only need wget and a guest that does not exist.
assert_ingress_answers() {
	:
}

# Minting is host work with openssl and never touches the guest, so it is
# shadowed like the round trips are. What stays real is the material: the builder
# in shadow_acme_client reads these two files and turns them into the command that
# carries them into the guest, and that builder is one of the things under test.
#
# A single quote is the one byte the command cannot survive, so a case below
# writes one here on purpose.
smoke_fingerprint='sha256 Fingerprint=00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF'
mint_tls_material() {
	minted_cert=$test_root/minted.pem
	minted_key=$test_root/minted.key
	printf '%s\n' '-----BEGIN AJO SMOKE FIXTURE-----' "$minted_line" \
		'-----END AJO SMOKE FIXTURE-----' > "$minted_cert"
	printf '%s\n' '-----BEGIN AJO SMOKE FIXTURE-----' "$minted_line" \
		'-----END AJO SMOKE FIXTURE-----' > "$minted_key"
	minted_fingerprint=$smoke_fingerprint
}

# Keyed on the name rather than on call order, because the two questions the
# served assertion asks are told apart by which name they ask about.
tls_probe() {
	# Read by the real assertions in the sourced library, which ShellCheck does
	# not follow, so it sees three write-only variables.
	# shellcheck disable=SC2034
	case $1 in
		unknown.example)
			tls_probe_status=$guest_unknown_status
			tls_probe_fingerprint=
			tls_probe_status_line=
			;;
		*)
			tls_probe_status=$guest_probe_status
			tls_probe_fingerprint=$guest_probe_fingerprint
			tls_probe_status_line=$guest_probe_status_line
			;;
	esac
}

guest_ssh() {
	guest_user=
	guest_key=absent
	guest_command=
	for guest_argument in "$@"; do
		case $guest_argument in
			-i) guest_key=present ;;
			root@127.0.0.1) guest_user=root ;;
			ajo-ops@127.0.0.1) guest_user=ajo-ops ;;
		esac
		guest_command=$guest_argument
	done
	guest_answer
}

# The served-site listing is read twice, before and after the renewal, and the
# whole point of one case below is that the second read differs. A subshell
# cannot carry a counter back, so the calls are counted on disk.
guest_site_calls=$test_root/guest-site-calls
: > "$guest_site_calls" || fail 'cannot initialize the guest call counter'
# The same trick for the TLS material, which the success branch reads before it
# installs anything and again after it has taken everything back off.
guest_material_calls=$test_root/guest-material-calls
: > "$guest_material_calls" || fail 'cannot initialize the guest material counter'

guest_answer() {
	case $guest_command in
		*AJO-IN*)
			if [ "$guest_key" = present ] &&
				[ "$guest_user" = ajo-ops ]
			then
				printf '%s' "$guest_login"
			fi
			;;
		*AJO-ROOT*) printf '%s' "$guest_root" ;;
		*AJO-NOKEY*) printf '%s' "$guest_nokey" ;;
		*'crond status'*) printf '%s' "$guest_crond" ;;
		*HOOK-OK*) printf '%s' "$guest_hook" ;;
		*CRON-OK*) printf '%s' "$guest_crontab" ;;
		*'ls /etc/nginx/http.d/'*)
			printf 'x' >> "$guest_site_calls"
			if [ "$(stat -c '%s' -- "$guest_site_calls")" -eq 1 ]
			then
				printf '%s' "$guest_sites_before"
			else
				printf '%s' "$guest_sites_after"
			fi
			;;
		*STILL-THERE*) printf '%s' "$guest_tls_site" ;;
		*STILL-STUBBED*) printf '%s' "$guest_restored" ;;
		*STUB-OK*) printf '%s' "$guest_stub" ;;
		*SITE-OK*) printf '%s' "$guest_site_exists" ;;
		*'cat /etc/nginx/http.d/'*) printf '%s' "$guest_site_content" ;;
		*'ls /etc/ssl/ajo/'*)
			printf 'x' >> "$guest_material_calls"
			if [ "$(stat -c '%s' -- "$guest_material_calls")" -eq 1 ]
			then
				printf '%s' "$guest_tls_material"
			else
				printf '%s' "$guest_tls_material_after"
			fi
			;;
		*'127.0.0.1:1/directory'*) printf '%s' "$guest_arranged" ;;
		*'libexec/ajo/renew-cert'*) printf '%s' "$guest_renewal" ;;
		*'nginx status'*) printf '%s' "$guest_nginx_service" ;;
		*'nginx -t'*) printf '%s' "$guest_nginx_test" ;;
		*run-parts*) printf '%s' "$guest_periodic" ;;
		*'app-boundary floor deploy'*) printf '%s' "$guest_storage_projection" ;;
		*'/usr/sbin/dumpe2fs'*) printf '%s' "$guest_quota_state" ;;
		*VmRSS*) printf '%s' "$guest_processes" ;;
		*'df -Pk'*) printf '%s' "$guest_filesystem" ;;
	esac
	return 0
}

# /proc writes a tab after the field name, so the fixtures carry one.
proc_tab=$(printf '\tX')
proc_tab=${proc_tab%X}

# A guest at rest, as the measurement finds it: init, the sshd that is listening,
# an nginx master with one worker, two kernel threads with no resident set at all,
# and then the three processes the measurement itself brought -- the sshd that
# took this connection, the shell it started, and the grep that shell forked.
#
# 2252 + 3100 + 1800 + 2400 = 9552 KiB is the host. 4600 KiB is the harness, and
# the whole reason the exclusion exists is that it is 48% of the host on a fixture
# and would be about 4 MiB of a 23 MiB number on a real guest.
healthy_processes=$(printf '%s\n' \
	'self 812' \
	"/proc/1/status:PPid:${proc_tab}0" \
	"/proc/1/status:VmRSS:${proc_tab}    2252 kB" \
	"/proc/2/status:PPid:${proc_tab}0" \
	"/proc/60/status:PPid:${proc_tab}2" \
	'/proc/700/status:PPid: 1' \
	'/proc/700/status:VmRSS:    3100 kB' \
	"/proc/720/status:PPid:${proc_tab}1" \
	"/proc/720/status:VmRSS:${proc_tab}    1800 kB" \
	"/proc/730/status:PPid:${proc_tab}720" \
	"/proc/730/status:VmRSS:${proc_tab}    2400 kB" \
	"/proc/810/status:PPid:${proc_tab}700" \
	"/proc/810/status:VmRSS:${proc_tab}    2600 kB" \
	"/proc/812/status:PPid:${proc_tab}810" \
	"/proc/812/status:VmRSS:${proc_tab}     900 kB" \
	"/proc/815/status:PPid:${proc_tab}812" \
	"/proc/815/status:VmRSS:${proc_tab}    1100 kB")

# The same guest, with the harness's own three processes inflated past every
# budget there is. The reported number has to be the same 9552.
noisy_processes=$(printf '%s\n' "$healthy_processes" |
	sed -e 's/    2600 kB/  262600 kB/' \
		-e 's/     900 kB/  260900 kB/' \
		-e 's/    1100 kB/  261100 kB/')

# The listening sshd is the parent of the connection's sshd, so the walk has to
# stop one short of it. Point 810 straight at init and 700 stops being an
# ancestor: only the shell and its grep come out, and 810's 2600 KiB joins the
# host's total.
shallow_processes=$(printf '%s\n' "$healthy_processes" |
	sed -e "s|^/proc/810/status:PPid:.*|/proc/810/status:PPid:${proc_tab}1|")

# PPid without VmRSS is how a kernel thread and a process that exited mid-read
# both look, and neither has a resident set to charge. Dropping init's is
# different: it is the only line that proves the read reached the guest at all.
blind_processes=$(printf '%s\n' "$healthy_processes" |
	sed -e '/^\/proc\/1\/status:VmRSS:/d')

foreign_processes=$(printf '%s\n' "$healthy_processes" |
	sed -e 's/^self 812$/self 9999/')

cyclic_processes=$(printf '%s\n' "$healthy_processes" |
	sed -e "s|^/proc/810/status:PPid:.*|/proc/810/status:PPid:${proc_tab}812|")

# sshd forks: the process that took the connection has a second child beside the
# shell. It belongs to the session and not to the host, and the only rule that
# removes it is the one excluding anything whose parent is on the chain --
# narrowing that to "parent is the measuring shell" leaves it charged.
sibling_processes=$(printf '%s\n%s\n%s\n' "$healthy_processes" \
	"/proc/811/status:PPid:${proc_tab}810" \
	"/proc/811/status:VmRSS:${proc_tab}     700 kB")

renewal_failed_closed='[ajo] [error] renew-cert: acme-client failed (1)
[ajo] [error] renew-cert: nginx was NOT reloaded|exit=1'

# Restored before every case, so each one states its own single deviation.
arrange_healthy_guest() {
	guest_login=AJO-IN
	guest_root='root@127.0.0.1: Permission denied (publickey).'
	guest_nokey='ajo-ops@127.0.0.1: Permission denied (publickey).'
	guest_crond=' * status: started'
	guest_hook=HOOK-OK
	guest_crontab=CRON-OK
	guest_sites_before='00-default.conf 20-tls.conf '
	guest_sites_after=$guest_sites_before
	guest_arranged=1
	guest_renewal=$renewal_failed_closed
	guest_nginx_test='nginx: configuration file /etc/nginx/nginx.conf test is successful'
	guest_periodic='[ajo] [error] renew-cert: acme-client failed (1)'
	guest_tls_site=
	guest_tls_material='ajo-server.key ajo-server.pem demo.ajo-server.key demo.ajo-server.pem '
	guest_tls_material_after=$guest_tls_material
	guest_stub=STUB-OK
	guest_restored=
	guest_site_exists=SITE-OK
	guest_site_content='server {
	server_name ajo-server;
}'
	guest_nginx_service=' * status: started'
	guest_probe_status=0
	guest_probe_fingerprint=$smoke_fingerprint
	# What mint_tls_material would have left behind. The served assertion is also
	# driven on its own, without the success branch running the mint first.
	# shellcheck disable=SC2034
	minted_fingerprint=$smoke_fingerprint
	guest_probe_status_line='HTTP/1.1 503 Service Temporarily Unavailable'
	guest_unknown_status=1
	guest_storage_projection='schema	ajo.storage.state/v1
generated	1786406400
context	deploy
result	ready
free_kib	1048576
free_inodes	100000
required_free_kib	1572864
required_free_inodes	74576
host_floor_kib	524288
host_floor_inodes	8192'
	guest_quota_state='Filesystem features:      has_journal extent quota project
Project quota inode:    12
root_options	rw,relatime,prjquota
backup_attributes	200000 -------P------e--- /var/lib/ajo-backups
Project,BlockStatus,FileStatus,BlockUsed,BlockSoftLimit,BlockHardLimit,BlockGrace,FileUsed,FileSoftLimit,FileHardLimit,FileGrace
#200000,--,--,0,0,2097152,0,1,0,8192,0'
	minted_line=AJOSMOKEFIXTURE
	guest_processes=$healthy_processes
	guest_filesystem='Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda3 2026344 165320 1840760 9% /'
	guest_budgets=$default_guest_budgets
	: > "$guest_site_calls"
	: > "$guest_material_calls"
}

# The failure branch and the success branch reach the guest through the same
# command, so a case has to say which of the two it is arranging.
arrange_renewed_guest() {
	arrange_healthy_guest
	guest_renewal="[ajo] cert-renewed host=$metadata_hostname|exit=0"
}

arrange_healthy_guest
expect_accept \
	'assert_owner_can_log_in accepts a host that takes the Owner key' \
	"$ready_log" \
	assert_owner_can_log_in \
	'fixture boot'
arrange_healthy_guest
guest_login=
expect_reject \
	'assert_owner_can_log_in rejects a host that never answers' \
	"$ready_log" \
	'[ajo] [error] fixture boot did not accept the Owner key over SSH' \
	assert_owner_can_log_in \
	'fixture boot'

arrange_healthy_guest
expect_accept \
	'assert_ssh_offers_keys_only accepts a host that refuses root and passwords' \
	"$ready_log" \
	assert_ssh_offers_keys_only \
	'fixture boot'
arrange_healthy_guest
guest_root=AJO-ROOT
expect_reject \
	'assert_ssh_offers_keys_only rejects a host that lets root in' \
	"$ready_log" \
	'[ajo] [error] fixture boot let root in over SSH' \
	assert_ssh_offers_keys_only \
	'fixture boot'
arrange_healthy_guest
guest_nokey=AJO-NOKEY
expect_reject \
	'assert_ssh_offers_keys_only rejects a host that authenticates without a key' \
	"$ready_log" \
	'[ajo] [error] fixture boot authenticated without a key' \
	assert_ssh_offers_keys_only \
	'fixture boot'
arrange_healthy_guest
guest_nokey='ajo-ops@127.0.0.1: Permission denied (publickey,password).'
expect_reject \
	'assert_ssh_offers_keys_only rejects a host that also offers passwords' \
	"$ready_log" \
	'[ajo] [error] fixture boot offers more than public keys: ajo-ops@127.0.0.1: Permission denied (publickey,password).' \
	assert_ssh_offers_keys_only \
	'fixture boot'

arrange_healthy_guest
expect_accept \
	'assert_renewal_is_scheduled accepts a running crond with an executable hook' \
	"$ready_log" \
	assert_renewal_is_scheduled \
	'fixture boot'
arrange_healthy_guest
guest_crond=' * status: stopped'
expect_reject \
	'assert_renewal_is_scheduled rejects a stopped crond' \
	"$ready_log" \
	'[ajo] [error] fixture boot is not running crond, so nothing renews' \
	assert_renewal_is_scheduled \
	'fixture boot'
arrange_healthy_guest
guest_hook=
expect_reject \
	'assert_renewal_is_scheduled rejects a hook that is not executable' \
	"$ready_log" \
	'[ajo] [error] fixture boot has no executable daily renewal hook' \
	assert_renewal_is_scheduled \
	'fixture boot'
arrange_healthy_guest
guest_crontab=
expect_reject \
	'assert_renewal_is_scheduled rejects a crontab that never runs the hooks' \
	"$ready_log" \
	'[ajo] [error] fixture boot has no crontab running the periodic hooks' \
	assert_renewal_is_scheduled \
	'fixture boot'

arrange_healthy_guest
expect_accept \
	'assert_renewal_fails_closed accepts a wrapper that fails without reloading' \
	"$ready_log" \
	assert_renewal_fails_closed \
	'fixture boot'
arrange_healthy_guest
guest_arranged=0
expect_reject \
	'assert_renewal_fails_closed rejects an arrangement that did not take' \
	"$ready_log" \
	'[ajo] [error] fixture boot could not point the renewal at an unreachable authority' \
	assert_renewal_fails_closed \
	'fixture boot'
arrange_healthy_guest
guest_renewal='|exit=0'
expect_reject \
	'assert_renewal_fails_closed rejects a renewal that reported success' \
	"$ready_log" \
	'[ajo] [error] fixture boot renewal did not fail closed against an unreachable authority' \
	assert_renewal_fails_closed \
	'fixture boot'
# The status is right and the wrapper is not the one that produced it: a missing
# file and a refused doas both exit 1 too.
arrange_healthy_guest
guest_renewal='doas: /usr/local/libexec/ajo/renew-cert: No such file or directory|exit=1'
expect_reject \
	'assert_renewal_fails_closed rejects the right status from the wrong source' \
	"$ready_log" \
	'[ajo] [error] fixture boot renewal did not fail closed against an unreachable authority' \
	assert_renewal_fails_closed \
	'fixture boot'
arrange_healthy_guest
guest_sites_after='00-default.conf '
expect_reject \
	'assert_renewal_fails_closed rejects a failed renewal that changed the sites' \
	"$ready_log" \
	'[ajo] [error] fixture boot failed renewal changed the served sites' \
	assert_renewal_fails_closed \
	'fixture boot'
arrange_healthy_guest
guest_nginx_test='nginx: configuration file /etc/nginx/nginx.conf test failed'
expect_reject \
	'assert_renewal_fails_closed rejects a failed renewal that broke nginx' \
	"$ready_log" \
	'[ajo] [error] fixture boot failed renewal left nginx invalid' \
	assert_renewal_fails_closed \
	'fixture boot'
arrange_healthy_guest
guest_periodic='run-parts: /etc/periodic/daily: No such file or directory'
expect_reject \
	'assert_renewal_fails_closed rejects a periodic run that never reached the wrapper' \
	"$ready_log" \
	'[ajo] [error] fixture boot periodic run did not reach the renewal wrapper' \
	assert_renewal_fails_closed \
	'fixture boot'

arrange_healthy_guest
expect_accept \
	'assert_storage_floor accepts mounted free-block and free-inode headroom' \
	"$ready_log" \
	assert_storage_floor \
	'fixture boot'
arrange_healthy_guest
guest_storage_projection='schema	ajo.storage.state/v1
generated	1786406400
context	deploy
result	refused
reason	free_space_below_reserve
host_floor_kib	524288
host_floor_inodes	8192'
expect_reject \
	'assert_storage_floor rejects a floor helper that did not publish ready' \
	"$ready_log" \
	'[ajo] [error] fixture boot did not enforce and publish the host storage floor' \
	assert_storage_floor \
	'fixture boot'
arrange_healthy_guest
guest_storage_projection=$(printf '%s\n' "$guest_storage_projection" |
	sed 's/^required_free_kib	1572864$/required_free_kib	1048576/')
expect_reject \
	'assert_storage_floor rejects deploy admission that omits tenant block quota' \
	"$ready_log" \
	'[ajo] [error] fixture boot did not enforce and publish the host storage floor' \
	assert_storage_floor \
	'fixture boot'
arrange_healthy_guest
guest_storage_projection=$(printf '%s\n' "$guest_storage_projection" |
	sed 's/^required_free_inodes	74576$/required_free_inodes	24576/')
expect_reject \
	'assert_storage_floor rejects deploy admission that omits tenant inode quota' \
	"$ready_log" \
	'[ajo] [error] fixture boot did not enforce and publish the host storage floor' \
	assert_storage_floor \
	'fixture boot'

arrange_healthy_guest
expect_accept \
	'assert_project_quota accepts enforced and readable backup project quota' \
	"$ready_log" \
	assert_project_quota \
	'fixture boot'
arrange_healthy_guest
guest_quota_state=$(printf '%s\n' "$guest_quota_state" |
	sed 's/ quota project$/ quota/')
expect_reject \
	'assert_project_quota rejects a root without the project feature' \
	"$ready_log" \
	'[ajo] [error] fixture boot root filesystem lacks project quota features' \
	assert_project_quota \
	'fixture boot'
arrange_healthy_guest
guest_quota_state=$(printf '%s\n' "$guest_quota_state" |
	sed 's/^root_options	rw,relatime,prjquota$/root_options	rw,relatime/')
expect_reject \
	'assert_project_quota rejects a root mount without project quotas' \
	"$ready_log" \
	'[ajo] [error] fixture boot root filesystem is not mounted with project quotas' \
	assert_project_quota \
	'fixture boot'
arrange_healthy_guest
guest_quota_state=$(printf '%s\n' "$guest_quota_state" |
	sed 's/^backup_attributes	200000 /backup_attributes	0 /')
expect_reject \
	'assert_project_quota rejects the wrong backup project identity' \
	"$ready_log" \
	'[ajo] [error] fixture boot backup tree lacks its project identity or inheritance' \
	assert_project_quota \
	'fixture boot'
arrange_healthy_guest
guest_quota_state=$(printf '%s\n' "$guest_quota_state" |
	sed 's/,2097152,0,1,0,8192,0$/,1048576,0,1,0,8192,0/')
expect_reject \
	'assert_project_quota rejects the wrong backup block limit' \
	"$ready_log" \
	'[ajo] [error] fixture boot backup project quota is not applied and readable' \
	assert_project_quota \
	'fixture boot'

arrange_healthy_guest
expect_accept \
	'assert_foreign_tls_discarded accepts a reboot that dropped only the foreign material' \
	"$ready_log" \
	assert_foreign_tls_discarded \
	'fixture boot'
arrange_healthy_guest
guest_tls_site=STILL-THERE
expect_reject \
	'assert_foreign_tls_discarded rejects a TLS site issued to another host' \
	"$ready_log" \
	'[ajo] [error] fixture boot kept a TLS site issued to another host' \
	assert_foreign_tls_discarded \
	'fixture boot'
arrange_healthy_guest
guest_tls_material='ajo-server.key ajo-server.pem other.example.key other.example.pem '
expect_reject \
	'assert_foreign_tls_discarded rejects a private key left behind by another host' \
	"$ready_log" \
	'[ajo] [error] fixture boot kept TLS material for another host: ajo-server.key ajo-server.pem other.example.key other.example.pem ' \
	assert_foreign_tls_discarded \
	'fixture boot'
# The tenant case the 2026-08-10 live reboot proved: a boot that kept the
# host pair but dropped a tenant's material must be rejected.
arrange_healthy_guest
guest_tls_material='ajo-server.key ajo-server.pem demo.ajo-server.key '
expect_reject \
	'assert_foreign_tls_discarded rejects a boot that discarded a tenant certificate' \
	"$ready_log" \
	'[ajo] [error] fixture boot discarded a tenant certificate: ajo-server.key ajo-server.pem demo.ajo-server.key ' \
	assert_foreign_tls_discarded \
	'fixture boot'
arrange_healthy_guest
guest_tls_material='ajo-server.key ajo-server.pem demo.ajo-server.pem '
expect_reject \
	'assert_foreign_tls_discarded rejects a boot that discarded a tenant private key' \
	"$ready_log" \
	'[ajo] [error] fixture boot discarded a tenant private key: ajo-server.key ajo-server.pem demo.ajo-server.pem ' \
	assert_foreign_tls_discarded \
	'fixture boot'
# The mirror-image failure, and the worse one: a host that deletes its own
# certificate every reboot serves plain HTTP and blames anything but the boot.
arrange_healthy_guest
guest_tls_material='ajo-server.key '
expect_reject \
	'assert_foreign_tls_discarded rejects a host that discarded its own certificate' \
	"$ready_log" \
	'[ajo] [error] fixture boot discarded its own certificate: ajo-server.key ' \
	assert_foreign_tls_discarded \
	'fixture boot'
arrange_healthy_guest
guest_tls_material='ajo-server.pem '
expect_reject \
	'assert_foreign_tls_discarded rejects a host that discarded its own private key' \
	"$ready_log" \
	'[ajo] [error] fixture boot discarded its own private key: ajo-server.pem ' \
	assert_foreign_tls_discarded \
	'fixture boot'

arrange_renewed_guest
expect_accept \
	'assert_tls_site_is_served accepts the certificate the harness installed' \
	"$ready_log" \
	assert_tls_site_is_served \
	'fixture boot'
arrange_renewed_guest
guest_probe_status=1
expect_reject \
	'assert_tls_site_is_served rejects a refused handshake for the host name' \
	"$ready_log" \
	'[ajo] [error] fixture boot refused a TLS handshake for its own name' \
	assert_tls_site_is_served \
	'fixture boot'
arrange_renewed_guest
guest_probe_fingerprint=
expect_reject \
	'assert_tls_site_is_served rejects a handshake that served nothing readable' \
	"$ready_log" \
	'[ajo] [error] fixture boot served no readable certificate for its own name' \
	assert_tls_site_is_served \
	'fixture boot'
# The one that matters most: a host serving SOME certificate proves only that
# nginx has one, not that the wrapper installed the one it was handed.
arrange_renewed_guest
guest_probe_fingerprint='sha256 Fingerprint=FF:EE:DD:CC:BB:AA:99:88:77:66:55:44:33:22:11:00:FF:EE:DD:CC:BB:AA:99:88:77:66:55:44:33:22:11:00'
expect_reject \
	'assert_tls_site_is_served rejects a certificate the harness never installed' \
	"$ready_log" \
	'[ajo] [error] fixture boot served a certificate this harness never installed' \
	assert_tls_site_is_served \
	'fixture boot'
# 502 is what the block answers when error_page names a location nginx does not
# have, which is the exact mistake nobody could have seen by reading it.
arrange_renewed_guest
guest_probe_status_line='HTTP/1.1 502 Bad Gateway'
expect_reject \
	'assert_tls_site_is_served rejects an unmapped upstream failure over TLS' \
	"$ready_log" \
	'[ajo] [error] fixture boot did not answer its own name with 503 over TLS: HTTP/1.1 502 Bad Gateway' \
	assert_tls_site_is_served \
	'fixture boot'
arrange_renewed_guest
guest_unknown_status=0
expect_reject \
	'assert_tls_site_is_served rejects a handshake completed for an unknown name' \
	"$ready_log" \
	'[ajo] [error] fixture boot completed a TLS handshake for an unknown name' \
	assert_tls_site_is_served \
	'fixture boot'

arrange_renewed_guest
expect_accept \
	'assert_renewal_success_branch accepts a wrapper that installed and served a site' \
	"$ready_log" \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
minted_line="ajo'smoke"
expect_reject \
	'assert_renewal_success_branch rejects material the remote command cannot carry' \
	"$ready_log" \
	'[ajo] [error] fixture boot cannot build a stand-in from the minted TLS material' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_stub=
expect_reject \
	'assert_renewal_success_branch rejects a stand-in that never landed' \
	"$ready_log" \
	'[ajo] [error] fixture boot could not put a stand-in in place of acme-client' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_renewal='[ajo] [error] renew-cert: reload failed|exit=1'
expect_reject \
	'assert_renewal_success_branch rejects a wrapper that did not reach the end' \
	"$ready_log" \
	'[ajo] [error] fixture boot renewal did not report the success branch' \
	assert_renewal_success_branch \
	'fixture boot'
# Exit 0 from something that is not the wrapper, which is what a stand-in that
# swallowed the invocation would look like.
arrange_renewed_guest
guest_renewal='|exit=0'
expect_reject \
	'assert_renewal_success_branch rejects the right status from the wrong source' \
	"$ready_log" \
	'[ajo] [error] fixture boot renewal did not report the success branch' \
	assert_renewal_success_branch \
	'fixture boot'
# The marker and the status are two observables and each has to be able to
# reject alone. A wrapper that prints cert-renewed before reloading and then
# fails the reload emits the marker with a nonzero exit, and the status is the
# only thing that sees it.
arrange_renewed_guest
guest_renewal="[ajo] cert-renewed host=$metadata_hostname|exit=1"
expect_reject \
	'assert_renewal_success_branch rejects the success marker with a nonzero exit' \
	"$ready_log" \
	'[ajo] [error] fixture boot renewal did not report the success branch' \
	assert_renewal_success_branch \
	'fixture boot'
# And the other way round: the marker names the host it renewed, so a marker for
# somebody else with a clean exit must not pass either.
arrange_renewed_guest
guest_renewal='[ajo] cert-renewed host=other.example|exit=0'
expect_reject \
	'assert_renewal_success_branch rejects a success marker naming another host' \
	"$ready_log" \
	'[ajo] [error] fixture boot renewal did not report the success branch' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_site_exists=
expect_reject \
	'assert_renewal_success_branch rejects a success that wrote no TLS site' \
	"$ready_log" \
	'[ajo] [error] fixture boot wrote no TLS site on the success branch' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_site_content='server {
	server_name other.example;
}'
expect_reject \
	'assert_renewal_success_branch rejects a TLS site naming another host' \
	"$ready_log" \
	'[ajo] [error] fixture boot wrote a TLS site that does not name this host' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_nginx_test='nginx: configuration file /etc/nginx/nginx.conf test failed'
expect_reject \
	'assert_renewal_success_branch rejects a TLS site that broke nginx' \
	"$ready_log" \
	'[ajo] [error] fixture boot TLS site left nginx invalid' \
	assert_renewal_success_branch \
	'fixture boot'
# A reload that stops nginx takes plain HTTP down with TLS, which is the failure
# the wrapper validates before reloading precisely to avoid.
arrange_renewed_guest
guest_nginx_service=' * status: stopped'
expect_reject \
	'assert_renewal_success_branch rejects a reload that left nginx down' \
	"$ready_log" \
	'[ajo] [error] fixture boot did not leave nginx running after the reload' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_restored=STILL-STUBBED
expect_reject \
	'assert_renewal_success_branch rejects a stand-in left in place of acme-client' \
	"$ready_log" \
	'[ajo] [error] fixture boot could not put the real acme-client back' \
	assert_renewal_success_branch \
	'fixture boot'
# The other half of the same check, and the one that would go unnoticed: the real
# binary is back at its own path but a copy of it is still parked beside it.
arrange_renewed_guest
guest_restored=STILL-ASIDE
expect_reject \
	'assert_renewal_success_branch rejects the moved-aside binary left behind' \
	"$ready_log" \
	'[ajo] [error] fixture boot could not put the real acme-client back' \
	assert_renewal_success_branch \
	'fixture boot'
# Nothing else proves the success branch still calls the served assertion: the
# two are exercised in isolation above, and this is their only production seam.
arrange_renewed_guest
guest_probe_status=1
expect_reject \
	'assert_renewal_success_branch still asks what the guest actually serves' \
	"$ready_log" \
	'[ajo] [error] fixture boot refused a TLS handshake for its own name' \
	assert_renewal_success_branch \
	'fixture boot'
# The two leftovers the reboot would be judged on: the next assertion plants the
# state a snapshot-derived host arrives with, and anything left here would be
# read as material this host had legitimately obtained.
arrange_renewed_guest
guest_sites_after='00-default.conf 10-host.conf 20-tls.conf '
expect_reject \
	'assert_renewal_success_branch rejects a TLS site left behind' \
	"$ready_log" \
	'[ajo] [error] fixture boot left its TLS site behind: 00-default.conf 20-tls.conf  -> 00-default.conf 10-host.conf 20-tls.conf ' \
	assert_renewal_success_branch \
	'fixture boot'
arrange_renewed_guest
guest_tls_material_after='ajo-server.key ajo-server.pem demo.ajo-server.key demo.ajo-server.pem extra.key '
expect_reject \
	'assert_renewal_success_branch rejects TLS material left behind' \
	"$ready_log" \
	'[ajo] [error] fixture boot left its TLS material behind: ajo-server.key ajo-server.pem demo.ajo-server.key demo.ajo-server.pem  -> ajo-server.key ajo-server.pem demo.ajo-server.key demo.ajo-server.pem extra.key ' \
	assert_renewal_success_branch \
	'fixture boot'

healthy_report='[ajo] fixture boot process_rss_sum_kib=9552 KiB, budget hard le 73728
[ajo] fixture boot filesystem_reserved_kib=20264 KiB, budget hard le 40960'

arrange_healthy_guest
expect_measured \
	'assert_guest_budgets reports an idle guest within both budgets' \
	"$ready_log" 0 "$healthy_report" '' \
	assert_guest_budgets \
	'fixture boot'
# The number, not the exit status. If the exclusion ever stopped removing the
# processes this measurement brings with it, the sum would be 14152 here and the
# case above would already have caught it; this one is what a regression that
# only matters at scale looks like -- the harness inflated past every budget
# there is, and the reported host unchanged.
arrange_healthy_guest
guest_processes=$noisy_processes
expect_measured \
	'assert_guest_budgets charges the host nothing for the session that measured it' \
	"$ready_log" 0 "$healthy_report" '' \
	assert_guest_budgets \
	'fixture boot'
# And the other direction, which is the one that would go unnoticed: a walk that
# climbed one step too far would swallow the listening sshd, and every run would
# under-report an idle host by however much sshd costs.
arrange_healthy_guest
guest_processes=$sibling_processes
expect_measured \
	'assert_guest_budgets charges the host nothing for a sibling of the measuring shell' \
	"$ready_log" 0 "$healthy_report" '' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_processes=$shallow_processes
expect_measured \
	'assert_guest_budgets keeps the listening sshd in the host total' \
	"$ready_log" 0 \
	'[ajo] fixture boot process_rss_sum_kib=12152 KiB, budget hard le 73728
[ajo] fixture boot filesystem_reserved_kib=20264 KiB, budget hard le 40960' '' \
	assert_guest_budgets \
	'fixture boot'

arrange_healthy_guest
guest_processes=
expect_measured \
	'assert_guest_budgets rejects a guest that answered with no process table' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot produced no readable idle process table' \
	assert_guest_budgets \
	'fixture boot'
# A read that fails wholesale still returns lines, and every process without a
# resident set contributes zero -- so the sum would be a small plausible number
# rather than an error. init always has one.
arrange_healthy_guest
guest_processes=$blind_processes
expect_measured \
	'assert_guest_budgets rejects a table in which init has no resident set' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot produced no readable idle process table' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_processes=$foreign_processes
expect_measured \
	'assert_guest_budgets rejects a table the measuring shell is absent from' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot produced no readable idle process table' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_processes=$cyclic_processes
expect_measured \
	'assert_guest_budgets rejects an ancestry that never reaches init' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot produced no readable idle process table' \
	assert_guest_budgets \
	'fixture boot'

# guest_ssh folds stderr into what it returns, so anything the client says lands
# ahead of the answer. A read fixed to the second line would take the warning and
# blame the guest -- and this is not hypothetical: every clone has its own host
# key, so the second clone's every command carries a changed-key banner unless
# the known-hosts file is cleared between boots.
arrange_healthy_guest
guest_filesystem='@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda3 2026344 165320 1840760 9% /'
expect_measured \
	'assert_guest_budgets reads the filesystem report through leading client noise' \
	"$ready_log" 0 "$healthy_report" '' \
	assert_guest_budgets \
	'fixture boot'

arrange_healthy_guest
guest_filesystem=
expect_measured \
	'assert_guest_budgets rejects a guest that answered with no filesystem report' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot reported no readable root filesystem usage' \
	assert_guest_budgets \
	'fixture boot'
# Used and available adding up past the total is how a truncated or wrapped df
# looks, and subtracting them would report a reserve of nothing at all.
arrange_healthy_guest
guest_filesystem='Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda3 2026344 165320 9840760 9% /'
expect_measured \
	'assert_guest_budgets rejects a filesystem report that does not add up' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot reported no readable root filesystem usage' \
	assert_guest_budgets \
	'fixture boot'

arrange_healthy_guest
guest_budgets='process_rss_sum_kib uint KiB hard le 9551'
expect_measured \
	'assert_guest_budgets rejects a measurement over a hard budget' \
	"$ready_log" 1 \
	'[ajo] fixture boot process_rss_sum_kib=9552 KiB, budget hard le 9551' \
	'[ajo] [error] fixture boot process_rss_sum_kib=9552 KiB is outside its budget (le 9551)' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_budgets='filesystem_reserved_kib uint KiB monitor le 20263'
expect_measured \
	'assert_guest_budgets warns without failing on a monitor budget' \
	"$ready_log" 0 \
	'[ajo] fixture boot filesystem_reserved_kib=20264 KiB, budget monitor le 20263' \
	'[ajo] [warning] fixture boot filesystem_reserved_kib=20264 KiB is outside its budget (le 20263)' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_budgets='process_rss_sum_kib uint KiB hard ge 9552'
expect_measured \
	'assert_guest_budgets accepts a floor the measurement meets' \
	"$ready_log" 0 \
	'[ajo] fixture boot process_rss_sum_kib=9552 KiB, budget hard ge 9552' '' \
	assert_guest_budgets \
	'fixture boot'

# The one that keeps the table honest. An actual nobody produced is the empty
# string, which compares numerically as zero and would pass every le budget ever
# written -- so a row whose name nothing measures has to be a failure and not a
# quiet pass.
arrange_healthy_guest
guest_budgets='guest_rss_kib uint KiB hard le 73728'
expect_measured \
	'assert_guest_budgets rejects a budget row nothing measures' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot declares a guest budget nothing measures: guest_rss_kib' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_budgets='process_rss_sum_kib uint KiB hard le'
expect_measured \
	'assert_guest_budgets rejects a budget row missing a column' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot declares a malformed guest budget row' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_budgets='process_rss_sum_kib bytes KiB hard le 73728'
expect_measured \
	'assert_guest_budgets rejects a budget row that is not a uint' \
	"$ready_log" 1 '' \
	'[ajo] [error] fixture boot declares a malformed guest budget row' \
	assert_guest_budgets \
	'fixture boot'
arrange_healthy_guest
guest_budgets='process_rss_sum_kib uint KiB hard lt 9551'
expect_measured \
	'assert_guest_budgets rejects a comparator it cannot apply' \
	"$ready_log" 1 \
	'[ajo] fixture boot process_rss_sum_kib=9552 KiB, budget hard lt 9551' \
	'[ajo] [error] fixture boot declares an unknown guest budget comparator: lt' \
	assert_guest_budgets \
	'fixture boot'
# Reached only by a row that is already outside its budget, which is the only
# moment the enforcement column is consulted -- and the only moment a typo in it
# could decide between stopping and shrugging.
arrange_healthy_guest
guest_budgets='process_rss_sum_kib uint KiB advisory le 9551'
expect_measured \
	'assert_guest_budgets rejects an enforcement it cannot apply' \
	"$ready_log" 1 \
	'[ajo] fixture boot process_rss_sum_kib=9552 KiB, budget advisory le 9551' \
	'[ajo] [error] fixture boot declares an unknown guest budget enforcement: advisory' \
	assert_guest_budgets \
	'fixture boot'

# The one property no shadowed guest can prove: which boot the budgets are taken
# on. Clone A's first boot is where a live assertion naturally goes and the one
# boot where idle means nothing -- by the time its hook returns it has answered
# TLS handshakes, reloaded nginx and run the periodic hooks. That wiring lives
# past the sentinel this suite stops extracting at, so it is read out of the
# source instead.
budgets_armed_on_clone_b() {
	awk -v hook='boot_live_hook=assert_guest_budgets' \
		-v boot="'clone B first boot' \\\\" '
		$0 == hook {
			armed = NR + 2
			next
		}
		armed && NR == armed {
			line = $0
			sub(/^[[:blank:]]+/, "", line)
			if (line == boot)
				found = 1
		}
		END { exit found ? 0 : 1 }
	' "$1"
}

expect_armed() {
	case_name=$1
	armed_subject=$2
	armed_expectation=$3
	if budgets_armed_on_clone_b "$armed_subject"; then
		[ "$armed_expectation" = armed ] ||
			fail "$case_name accepted a subject that arms them elsewhere"
	else
		[ "$armed_expectation" = elsewhere ] ||
			fail "$case_name did not find them armed for clone B"
	fi
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$case_name"
}

unarmed_subject=$test_root/unarmed-smoke.sh
misarmed_subject=$test_root/misarmed-smoke.sh
sed 's/^boot_live_hook=assert_guest_budgets$/boot_live_hook=/' \
	"$subject" > "$unarmed_subject" ||
	fail 'cannot build the unarmed smoke subject'
sed -e 's/^boot_live_hook=assert_guest_budgets$/boot_live_hook=/' \
	-e 's/^boot_live_hook=assert_ingress_contract$/boot_live_hook=assert_guest_budgets/' \
	"$subject" > "$misarmed_subject" ||
	fail 'cannot build the misarmed smoke subject'

expect_armed \
	'the guest budgets are armed for clone B first boot' \
	"$subject" armed
expect_armed \
	'the arming check rejects budgets that are never armed' \
	"$unarmed_subject" elsewhere
expect_armed \
	'the arming check rejects budgets armed for clone A first boot' \
	"$misarmed_subject" elsewhere

printf '[ajo] smoke helper contract passed: %s cases\n' "$passed"
