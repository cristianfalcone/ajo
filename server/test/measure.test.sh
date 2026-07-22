#!/bin/sh
set -eu

export LC_ALL=C

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
subject=$repo_root/measure.sh

log() {
	printf '[ajo] %s\n' "$*"
}

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

[ -f "$subject" ] || fail 'measure.sh is missing'
for required_command in awk cat cmp chmod dirname env grep ln mkdir mktemp rm rmdir; do
	command -v "$required_command" >/dev/null 2>&1 || fail "required command not found: $required_command"
done

temp_parent=${TMPDIR:-/tmp}
temp_parent=$(CDPATH='' cd -- "$temp_parent" && pwd -P) || fail 'cannot resolve temporary directory'
temp_prefix=$temp_parent/ajo-measure-test.
temp_root=$(mktemp -d "$temp_prefix"XXXXXX) || fail 'cannot create temporary directory'
case $temp_root in
	"$temp_prefix"*)
		temp_suffix=${temp_root#"$temp_prefix"}
		case $temp_suffix in
			''|*/*) fail "unexpected temporary directory: $temp_root" ;;
		esac
		;;
	*) fail "unexpected temporary directory: $temp_root" ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case $temp_root in
		"$temp_prefix"*)
			temp_suffix=${temp_root#"$temp_prefix"}
			case $temp_suffix in
				''|*/*)
					printf '[ajo] [error] refusing to remove unexpected temporary directory\n' >&2
					[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					;;
				*)
					if ! rm -rf -- "$temp_root"; then
						printf '[ajo] [error] cannot remove temporary directory\n' >&2
						[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					fi
					;;
			esac
			;;
		*)
			printf '[ajo] [error] refusing to remove unexpected temporary directory\n' >&2
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
			;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

stdout_file=$temp_root/stdout
stderr_file=$temp_root/stderr

run_case() {
	case_name=$1
	expected_status=$2
	shift 2
	: > "$stdout_file"
	: > "$stderr_file"
	if "$@" >"$stdout_file" 2>"$stderr_file"; then
		actual_status=0
	else
		actual_status=$?
	fi
	[ "$actual_status" -eq "$expected_status" ] ||
		fail "$case_name: expected status $expected_status, got $actual_status"
}

assert_empty() {
	case_name=$1
	file=$2
	[ ! -s "$file" ] || fail "$case_name: expected an empty stream"
}

assert_info_lines() {
	case_name=$1
	file=$2
	[ -s "$file" ] || fail "$case_name: expected info output"
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
			"[ajo]"|"[ajo] "*) ;;
			*) fail "$case_name: unprefixed info output" ;;
		esac
	done < "$file"
}

assert_error_lines() {
	case_name=$1
	file=$2
	[ -s "$file" ] || fail "$case_name: expected error output"
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
			"[ajo] [error] "*) ;;
			*) fail "$case_name: unprefixed error output" ;;
		esac
	done < "$file"
}

assert_operational_error() {
	case_name=$1
	cat > "$temp_root/expected-error" <<'EOF'
[ajo] [error] cannot collect host metrics
EOF
	cmp -s "$temp_root/expected-error" "$stderr_file" ||
		fail "$case_name: expected one generic operational error"
}

assert_metric_line() {
	case_name=$1
	expected_line=$2
	line_count=$(awk -v expected="$expected_line" '$0 == expected { count++ } END { print count + 0 }' "$stdout_file")
	[ "$line_count" -eq 1 ] ||
		fail "$case_name: expected metric line exactly once: $expected_line"
}

run_host_case() {
	case_name=$1
	expected_status=$2
	shift 2
	run_case "$case_name" "$expected_status" env \
		PATH="$fake_bin" \
		AJO_METRICS_PROC_ROOT="$proc_root" \
		AJO_METRICS_ETC_ROOT="$etc_root" \
		AJO_METRICS_ROOT="$root_path" \
		"$subject" host "$@"
}

write_valid_meminfo() {
	cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemFree:          200000 kB
MemAvailable:     400000 kB
EOF
}

write_valid_stat() {
	cat > "$proc_root/stat" <<'EOF'
cpu  1 2 3 4 5 6 7 8 9 10
cpu0 1 2 3 4 5 6 7 8 9 10
cpu1 1 2 3 4 5 6 7 8 9 10
EOF
}

write_valid_process_202() {
	cat > "$proc_root/202/status" <<'EOF'
Name:	two
VmRSS:	     250 kB
EOF
}

fixture=$temp_root/fixture
proc_root=$fixture/proc
etc_root=$fixture/etc
root_path=$fixture/root
fake_bin=$temp_root/bin
mkdir -p \
	"$proc_root/sys/kernel" \
	"$proc_root/101" \
	"$proc_root/202" \
	"$proc_root/303" \
	"$etc_root/runlevels/boot" \
	"$etc_root/runlevels/default" \
	"$root_path" \
	"$fake_bin"

printf '%s\n' '6.18.38-0-virt' > "$proc_root/sys/kernel/osrelease"
write_valid_meminfo
printf '%s\n' '123.45 456.78' > "$proc_root/uptime"
write_valid_stat
cat > "$proc_root/101/status" <<'EOF'
Name:	one
VmRSS:	     100 kB
EOF
write_valid_process_202
printf '%s\n' 'Name: vanished' > "$proc_root/303/status"
printf '%s\n' '3.24.1' > "$etc_root/alpine-release"
ln -s /etc/init.d/syslog "$etc_root/runlevels/boot/syslog"
ln -s /etc/init.d/sshd "$etc_root/runlevels/default/sshd"

real_awk=$(command -v awk)
ln -s "$real_awk" "$fake_bin/awk"
cat > "$fake_bin/date" <<'EOF'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = +%s ] || exit 64
printf '%s\n' 1750000000
EOF
cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = -Pk ] || exit 64
printf '%s\n' \
	'Filesystem 1024-blocks Used Available Capacity Mounted on' \
	'/dev/vda1 2048 512 1400 27% /'
EOF
cat > "$fake_bin/apk" <<'EOF'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = info ] || exit 64
printf '%s\n' alpine-baselayout busybox openrc
EOF
chmod +x "$fake_bin/date" "$fake_bin/df" "$fake_bin/apk"

run_case help 0 env PATH="$fake_bin" "$subject" --help
assert_info_lines help "$stdout_file"
assert_empty help "$stderr_file"

run_case missing-command 2 env PATH="$fake_bin" "$subject"
assert_empty missing-command "$stdout_file"
assert_error_lines missing-command "$stderr_file"

run_case invalid-format 2 env PATH="$fake_bin" "$subject" host --format yaml
assert_empty invalid-format "$stdout_file"
assert_error_lines invalid-format "$stderr_file"

run_case host-text 0 env \
	PATH="$fake_bin" \
	AJO_METRICS_PROC_ROOT="$proc_root" \
	AJO_METRICS_ETC_ROOT="$etc_root" \
	AJO_METRICS_ROOT="$root_path" \
	"$subject" host
assert_empty host-text "$stderr_file"
cat > "$temp_root/expected-text" <<'EOF'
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
openrc_runlevel_links=2
EOF
cmp -s "$temp_root/expected-text" "$stdout_file" || fail 'host-text: output mismatch'

run_host_case host-text-explicit 0 --format text
assert_empty host-text-explicit "$stderr_file"
cmp -s "$temp_root/expected-text" "$stdout_file" ||
	fail 'host-text-explicit: output mismatch'

run_case host-json 0 env \
	PATH="$fake_bin" \
	AJO_METRICS_PROC_ROOT="$proc_root" \
	AJO_METRICS_ETC_ROOT="$etc_root" \
	AJO_METRICS_ROOT="$root_path" \
	"$subject" host --format json
assert_empty host-json "$stderr_file"
cat > "$temp_root/expected-json" <<'EOF'
{
  "schema": "ajo.metrics.host.v2",
  "captured_at_unix": 1750000000,
  "kernel_release": "6.18.38-0-virt",
  "alpine_release_file_status": "present",
  "alpine_release": "3.24.1",
  "uptime_seconds": 123,
  "cpu_logical_count": 2,
  "memory_total_kib": 524288,
  "memory_available_kib": 400000,
  "processes_sampled": 2,
  "processes_skipped": 1,
  "process_rss_sum_kib": 350,
  "root_total_kib": 2048,
  "root_used_kib": 512,
  "root_available_kib": 1400,
  "apk_installed_packages": 3,
  "openrc_runlevel_links": 2
}
EOF
cmp -s "$temp_root/expected-json" "$stdout_file" || fail 'host-json: output mismatch'

rm -f -- "$etc_root/alpine-release"
run_host_case host-text-absent-release 0
assert_empty host-text-absent-release "$stderr_file"
sed \
	-e 's/alpine_release_file_status=present/alpine_release_file_status=absent/' \
	-e 's/alpine_release=3[.]24[.]1/alpine_release=/' \
	"$temp_root/expected-text" > "$temp_root/expected-text-absent-release"
cmp -s "$temp_root/expected-text-absent-release" "$stdout_file" || \
	fail 'host-text-absent-release: output mismatch'

run_host_case host-json-absent-release 0 --format json
assert_empty host-json-absent-release "$stderr_file"
sed \
	-e 's/"alpine_release_file_status": "present"/"alpine_release_file_status": "absent"/' \
	-e 's/"alpine_release": "3[.]24[.]1"/"alpine_release": null/' \
	"$temp_root/expected-json" > "$temp_root/expected-json-absent-release"
cmp -s "$temp_root/expected-json-absent-release" "$stdout_file" || \
	fail 'host-json-absent-release: output mismatch'

: > "$etc_root/alpine-release"
run_host_case host-empty-release 1
assert_empty host-empty-release "$stdout_file"
assert_operational_error host-empty-release

printf '%s\n' '3.24.1' forged > "$etc_root/alpine-release"
run_host_case host-multiline-release 1
assert_empty host-multiline-release "$stdout_file"
assert_operational_error host-multiline-release

printf '%s\n' '3.24.1 forged' > "$etc_root/alpine-release"
run_host_case host-invalid-release 1
assert_empty host-invalid-release "$stdout_file"
assert_operational_error host-invalid-release

awk 'BEGIN { for (character = 0; character < 129; character++) printf "a"; print "" }' > \
	"$etc_root/alpine-release"
run_host_case host-long-release 1
assert_empty host-long-release "$stdout_file"
assert_operational_error host-long-release

rm -f -- "$etc_root/alpine-release"
ln -s "$etc_root/missing-release" "$etc_root/alpine-release"
run_host_case host-broken-release-symlink 1
assert_empty host-broken-release-symlink "$stdout_file"
assert_operational_error host-broken-release-symlink

rm -f -- "$etc_root/alpine-release"
mkdir "$etc_root/alpine-release"
run_host_case host-release-directory 1
assert_empty host-release-directory "$stdout_file"
assert_operational_error host-release-directory
rmdir "$etc_root/alpine-release"

printf '%s\n' '3.24.1' > "$etc_root/alpine-release"
run_host_case host-release-restored 0
assert_empty host-release-restored "$stderr_file"
assert_metric_line host-release-restored 'alpine_release_file_status=present'
assert_metric_line host-release-restored 'alpine_release=3.24.1'

cat > "$fake_bin/apk" <<'EOF'
#!/bin/sh
printf '%s\n' 'sensitive apk diagnostic' >&2
exit 7
EOF
chmod +x "$fake_bin/apk"
run_case apk-failure 1 env \
	PATH="$fake_bin" \
	AJO_METRICS_PROC_ROOT="$proc_root" \
	AJO_METRICS_ETC_ROOT="$etc_root" \
	AJO_METRICS_ROOT="$root_path" \
	"$subject" host
assert_empty apk-failure "$stdout_file"
assert_operational_error apk-failure
if grep -Fq sensitive "$stderr_file"; then
	fail 'apk-failure: external diagnostic leaked'
fi
cat > "$fake_bin/apk" <<'EOF'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = info ] || exit 64
printf '%s\n' alpine-baselayout busybox openrc
EOF
chmod +x "$fake_bin/apk"

cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
printf '%s\n' 'sensitive df diagnostic' >&2
exit 8
EOF
chmod +x "$fake_bin/df"
run_case df-failure 1 env \
	PATH="$fake_bin" \
	AJO_METRICS_PROC_ROOT="$proc_root" \
	AJO_METRICS_ETC_ROOT="$etc_root" \
	AJO_METRICS_ROOT="$root_path" \
	"$subject" host
assert_empty df-failure "$stdout_file"
assert_operational_error df-failure
if grep -Fq sensitive "$stderr_file"; then
	fail 'df-failure: external diagnostic leaked'
fi

cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = -Pk ] || exit 64
printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on'
EOF
chmod +x "$fake_bin/df"
run_case df-truncated 1 env \
	PATH="$fake_bin" \
	AJO_METRICS_PROC_ROOT="$proc_root" \
	AJO_METRICS_ETC_ROOT="$etc_root" \
	AJO_METRICS_ROOT="$root_path" \
	"$subject" host
assert_empty df-truncated "$stdout_file"
assert_operational_error df-truncated

cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = -Pk ] || exit 64
printf '%s\n' \
	'Filesystem 1024-blocks Used Available Capacity Mounted on' \
	'/dev/vda1 2048 512 1400 27% /'
EOF
chmod +x "$fake_bin/df"

rm -f "$fake_bin/awk"
cat > "$fake_bin/awk" <<EOF
#!/bin/sh
if [ "\$#" -eq 1 ]; then
	printf '%s\n' 'sensitive awk diagnostic' >&2
	exit 9
fi
exec "$real_awk" "\$@"
EOF
chmod +x "$fake_bin/awk"
run_host_case awk-stream-failure 1
assert_empty awk-stream-failure "$stdout_file"
assert_operational_error awk-stream-failure
if grep -Fq sensitive "$stderr_file"; then
	fail 'awk-stream-failure: external diagnostic leaked'
fi
rm -f "$fake_bin/awk"
ln -s "$real_awk" "$fake_bin/awk"

cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemTotal:         524288 kB
MemAvailable:     400000 kB
EOF
run_host_case duplicate-memtotal 1
assert_empty duplicate-memtotal "$stdout_file"
assert_operational_error duplicate-memtotal
write_valid_meminfo

cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemAvailable:     400000 kB
MemAvailable:     400000 kB
EOF
run_host_case duplicate-memavailable 1
assert_empty duplicate-memavailable "$stdout_file"
assert_operational_error duplicate-memavailable
write_valid_meminfo

cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 KiB
MemAvailable:     400000 kB
EOF
run_host_case invalid-memory-unit 1
assert_empty invalid-memory-unit "$stdout_file"
assert_operational_error invalid-memory-unit
write_valid_meminfo

cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemAvailable:     524289 kB
EOF
run_host_case excessive-memavailable 1
assert_empty excessive-memavailable "$stdout_file"
assert_operational_error excessive-memavailable
write_valid_meminfo

printf '%s\n' 'cpu 1 2 3 4 5 6 7 8 9 10' > "$proc_root/stat"
run_host_case no-logical-cpus 1
assert_empty no-logical-cpus "$stdout_file"
assert_operational_error no-logical-cpus
write_valid_stat

cat > "$proc_root/202/status" <<'EOF'
Name:	malformed
VmRSS:	unknown kB
EOF
run_host_case malformed-vmrss 0
assert_empty malformed-vmrss "$stderr_file"
assert_metric_line malformed-vmrss 'processes_sampled=1'
assert_metric_line malformed-vmrss 'processes_skipped=2'
assert_metric_line malformed-vmrss 'process_rss_sum_kib=100'

cat > "$proc_root/202/status" <<'EOF'
Name:	duplicate
VmRSS:	250 kB
VmRSS:	250 kB
EOF
run_host_case duplicate-vmrss 0
assert_empty duplicate-vmrss "$stderr_file"
assert_metric_line duplicate-vmrss 'processes_sampled=1'
assert_metric_line duplicate-vmrss 'processes_skipped=2'
assert_metric_line duplicate-vmrss 'process_rss_sum_kib=100'
write_valid_process_202

rm -f \
	"$etc_root/runlevels/boot/syslog" \
	"$etc_root/runlevels/default/sshd"
run_host_case zero-openrc-links 0
assert_empty zero-openrc-links "$stderr_file"
assert_metric_line zero-openrc-links 'openrc_runlevel_links=0'

rm -rf -- "$etc_root/runlevels"
run_host_case missing-openrc-runlevels 1
assert_empty missing-openrc-runlevels "$stdout_file"
assert_operational_error missing-openrc-runlevels

mkdir "$etc_root/runlevels"
chmod 000 "$etc_root/runlevels"
run_host_case unreadable-openrc-runlevels 1
assert_empty unreadable-openrc-runlevels "$stdout_file"
assert_operational_error unreadable-openrc-runlevels
chmod 700 "$etc_root/runlevels"

rm -rf -- "$proc_root/101" "$proc_root/202" "$proc_root/303"
run_host_case no-processes 0
assert_empty no-processes "$stderr_file"
assert_metric_line no-processes 'processes_sampled=0'
assert_metric_line no-processes 'processes_skipped=0'
assert_metric_line no-processes 'process_rss_sum_kib=0'

printf '%s\n' 'bad' 'forged' > "$proc_root/sys/kernel/osrelease"
run_case invalid-kernel 1 env \
	PATH="$fake_bin" \
	AJO_METRICS_PROC_ROOT="$proc_root" \
	AJO_METRICS_ETC_ROOT="$etc_root" \
	AJO_METRICS_ROOT="$root_path" \
	"$subject" host
assert_empty invalid-kernel "$stdout_file"
assert_error_lines invalid-kernel "$stderr_file"
if grep -Fq forged "$stderr_file"; then
	fail 'invalid-kernel: untrusted input leaked'
fi

log 'host measurement contract tests passed'
