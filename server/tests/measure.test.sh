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
subject=$repo_root/src/measure.sh

[ -f "$subject" ] || fail 'measure.sh is missing'
for required_command in awk cat chmod cmp env grep ln mkdir mktemp rm sh; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d /tmp/ajo-measure-contract.XXXXXX) ||
	fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-measure-contract.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		/tmp/ajo-measure-contract.*)
			rm -rf -- "$test_root" || cleanup_status=1
			;;
		*)
			printf '[ajo] [error] refusing to remove an unexpected test directory\n' >&2
			cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

fixture=$test_root/fixture
proc_root=$fixture/proc
etc_root=$fixture/etc
root_path=$fixture/root
fake_bin=$test_root/bin
stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
expected_file=$test_root/expected
real_awk=$(command -v awk)
case $real_awk in
	/*) ;;
	*) fail 'awk path is not absolute' ;;
esac

mkdir "$fake_bin"
cat > "$fake_bin/awk" <<'EOF'
#!/bin/sh
if [ "${AJO_MEASURE_TEST_FAILURE:-}" = awk ]; then
	printf '%s\n' 'sensitive awk diagnostic' >&2
	exit 9
fi
exec "$AJO_MEASURE_TEST_AWK" "$@"
EOF
cat > "$fake_bin/date" <<'EOF'
#!/bin/sh
if [ "${AJO_MEASURE_TEST_FAILURE:-}" = date ]; then
	printf '%s\n' 'sensitive date diagnostic' >&2
	exit 7
fi
[ "$#" -eq 1 ] && [ "$1" = +%s ] || exit 64
if [ "${AJO_MEASURE_TEST_FAILURE:-}" = date-malformed ]; then
	printf '%s\n' invalid
else
	printf '%s\n' 1750000000
fi
EOF
cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
if [ "${AJO_MEASURE_TEST_FAILURE:-}" = df ]; then
	printf '%s\n' 'sensitive df diagnostic' >&2
	exit 8
fi
[ "$#" -eq 2 ] && [ "$1" = -Pk ] || exit 64
printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on'
if [ "${AJO_MEASURE_TEST_FAILURE:-}" != df-malformed ]; then
	printf '%s\n' '/dev/vda1 2048 512 1400 27% /'
fi
EOF
cat > "$fake_bin/apk" <<'EOF'
#!/bin/sh
if [ "${AJO_MEASURE_TEST_FAILURE:-}" = apk ]; then
	printf '%s\n' 'sensitive apk diagnostic' >&2
	exit 6
fi
[ "$#" -eq 1 ] && [ "$1" = info ] || exit 64
printf '%s\n' alpine-baselayout busybox openrc
EOF
chmod +x "$fake_bin/awk" "$fake_bin/date" "$fake_bin/df" "$fake_bin/apk"

write_valid_fixture() {
	rm -rf -- "$fixture"
	mkdir -p \
		"$proc_root/sys/kernel" \
		"$proc_root/101" \
		"$proc_root/202" \
		"$proc_root/303" \
		"$etc_root/runlevels/boot" \
		"$etc_root/runlevels/default" \
		"$root_path"
	printf '%s\n' '6.18.38-0-virt' > "$proc_root/sys/kernel/osrelease"
	printf '%s\n' '123.45 456.78' > "$proc_root/uptime"
	cat > "$proc_root/stat" <<'EOF'
cpu  1 2 3 4 5 6 7 8 9 10
cpu0 1 2 3 4 5 6 7 8 9 10
cpu1 1 2 3 4 5 6 7 8 9 10
EOF
	cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemFree:          200000 kB
MemAvailable:     400000 kB
EOF
	cat > "$proc_root/101/status" <<'EOF'
Name:	one
VmRSS:	     100 kB
EOF
	cat > "$proc_root/202/status" <<'EOF'
Name:	two
VmRSS:	     250 kB
EOF
	printf '%s\n' 'Name: vanished' > "$proc_root/303/status"
	printf '%s\n' '3.24.1' > "$etc_root/alpine-release"
	expected_openrc_links=0
	if ln -s /etc/init.d/syslog \
		"$etc_root/runlevels/boot/syslog" 2>/dev/null; then
		expected_openrc_links=$((expected_openrc_links + 1))
	fi
	if ln -s /etc/init.d/sshd \
		"$etc_root/runlevels/default/sshd" 2>/dev/null; then
		expected_openrc_links=$((expected_openrc_links + 1))
	fi
}

run_command() {
	case_name=$1
	expected_status=$2
	shift 2
	set +e
	"$@" >"$stdout_file" 2>"$stderr_file"
	actual_status=$?
	set -e
	if [ "$actual_status" -ne "$expected_status" ]; then
		while IFS= read -r output_line || [ -n "$output_line" ]; do
			printf '[ajo] [error] stdout: %s\n' "$output_line" >&2
		done < "$stdout_file"
		while IFS= read -r output_line || [ -n "$output_line" ]; do
			printf '[ajo] [error] stderr: %s\n' "$output_line" >&2
		done < "$stderr_file"
		fail "$case_name: expected status $expected_status, got $actual_status"
	fi
}

run_host() {
	case_name=$1
	expected_status=$2
	failure=${3:-}
	run_command "$case_name" "$expected_status" env \
		PATH="$fake_bin" \
		AJO_MEASURE_TEST_AWK="$real_awk" \
		AJO_MEASURE_TEST_FAILURE="$failure" \
		AJO_METRICS_PROC_ROOT="$proc_root" \
		AJO_METRICS_ETC_ROOT="$etc_root" \
		AJO_METRICS_ROOT="$root_path" \
		"$subject" host
}

assert_operational_failure() {
	case_name=$1
	[ ! -s "$stdout_file" ] ||
		fail "$case_name: emitted partial stdout"
	grep -Eq '^\[ajo\] \[error\] ' "$stderr_file" ||
		fail "$case_name: missing prefixed error"
	! grep -Fq sensitive "$stderr_file" ||
		fail "$case_name: external diagnostic leaked"
	log "$case_name passed"
}

expect_usage_failure() {
	case_name=$1
	shift
	run_command "$case_name" 2 env PATH="$fake_bin" "$subject" "$@"
	[ ! -s "$stdout_file" ] || fail "$case_name: unexpected stdout"
	grep -Eq '^\[ajo\] \[error\] ' "$stderr_file" ||
		fail "$case_name: missing prefixed error"
}

write_expected_metrics() {
	cat > "$expected_file" <<'EOF'
schema=ajo.metrics.host.v2
captured_at_unix=1750000000
kernel_release=6.18.38-0-virt
alpine_release_file_status=present
alpine_release=3.24.1
uptime_seconds=123
cpu_logical_count=2
memory_total_kib=524288
memory_available_kib=400000
processes_sampled=2
processes_skipped=1
process_rss_sum_kib=350
root_total_kib=2048
root_used_kib=512
root_available_kib=1400
apk_installed_packages=3
EOF
	printf 'openrc_runlevel_links=%s\n' "$expected_openrc_links" >> "$expected_file"
}

write_valid_fixture
write_expected_metrics

run_command help 0 env PATH="$fake_bin" "$subject" --help
[ ! -s "$stderr_file" ] || fail 'help: unexpected stderr'
grep -Fq 'measure.sh host' "$stdout_file" || fail 'help: missing host usage'
! grep -Fq -- '--format' "$stdout_file" || fail 'help: obsolete format advertised'
log 'help passed'

expect_usage_failure usage-missing
expect_usage_failure usage-help-extra --help extra
expect_usage_failure usage-format-text host --format text
expect_usage_failure usage-format-json host --format json
expect_usage_failure usage-extra host extra
expect_usage_failure usage-unknown unknown
log 'usage matrix passed'

run_host host 0
[ ! -s "$stderr_file" ] || fail 'host: unexpected stderr'
cmp -s "$expected_file" "$stdout_file" || fail 'host: metrics mismatch'
log 'host passed'

write_valid_fixture
rm "$etc_root/alpine-release"
run_host absent-release 0
grep -Fxq 'alpine_release_file_status=absent' "$stdout_file" ||
	fail 'absent-release: missing status'
grep -Fxq 'alpine_release=' "$stdout_file" ||
	fail 'absent-release: missing empty value'
log 'absent-release passed'

write_valid_fixture
cat > "$proc_root/202/status" <<'EOF'
Name:	malformed
VmRSS:	unknown kB
EOF
run_host skipped-process 0
grep -Fxq 'processes_sampled=1' "$stdout_file" ||
	fail 'skipped-process: sampled count mismatch'
grep -Fxq 'processes_skipped=2' "$stdout_file" ||
	fail 'skipped-process: skipped count mismatch'
grep -Fxq 'process_rss_sum_kib=100' "$stdout_file" ||
	fail 'skipped-process: RSS mismatch'
log 'skipped-process passed'

for external_failure in awk date date-malformed df apk df-malformed; do
	write_valid_fixture
	run_host "external-$external_failure" 1 "$external_failure"
	assert_operational_failure "external-$external_failure"
done

for malformed_case in kernel uptime cpu memory release runlevels proc-root; do
	write_valid_fixture
	case $malformed_case in
		kernel)
			printf '%s\n' bad forged > "$proc_root/sys/kernel/osrelease"
			;;
		uptime)
			printf '%s\n' invalid > "$proc_root/uptime"
			;;
		cpu)
			printf '%s\n' 'cpu 1 2 3 4' > "$proc_root/stat"
			;;
		memory)
			cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemAvailable:     524289 kB
EOF
			;;
		release)
			: > "$etc_root/alpine-release"
			;;
		runlevels)
			rm -rf -- "$etc_root/runlevels"
			;;
		proc-root)
			rm -rf -- "$proc_root"
			;;
	esac
	run_host "malformed-$malformed_case" 1
	assert_operational_failure "malformed-$malformed_case"
done

log 'host measurement interface tests passed'
