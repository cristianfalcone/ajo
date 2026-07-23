#!/bin/sh
set -eu

export LC_ALL=C

test_dir=$(CDPATH='' cd -- "$(dirname "$0")" && pwd -P)
subject=$test_dir/guest-metrics.sh
subject_shell=${AJO_GUEST_METRICS_TEST_SHELL:-sh}

fail() {
	printf '[ajo] [error] guest metrics test: %s\n' "$*" >&2
	exit 1
}

for required_command in awk cat chmod cmp env mkdir mktemp rm; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

temp_parent=${TMPDIR:-/tmp}
temp_parent=$(CDPATH='' cd -- "$temp_parent" && pwd -P) ||
	fail 'cannot resolve temporary directory'
temp_prefix=$temp_parent/ajo-guest-metrics-test.
temp_root=$(mktemp -d "$temp_prefix"XXXXXX) ||
	fail 'cannot create temporary directory'
case $temp_root in
	"$temp_prefix"*) ;;
	*) fail "unexpected temporary directory: $temp_root" ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case $temp_root in
		"$temp_prefix"*) rm -rf -- "$temp_root" ;;
		*) cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

[ -f "$subject" ] || fail 'guest-metrics.sh is missing'

fixture=$temp_root/fixture
fake_bin=$temp_root/bin
proc_root=$fixture/proc
filesystem_root=$fixture/rootfs
apk_db=$fixture/lib/apk/db/installed
etc_root=$fixture/etc
mkdir -p -- "$fake_bin" "$filesystem_root" "${apk_db%/*}" \
	"$etc_root/init.d" "$etc_root/runlevels/default" \
	"$etc_root/runlevels/boot" \
	"$proc_root/1" "$proc_root/100" "$proc_root/200" "$proc_root/300" \
	"$proc_root/400" "$proc_root/500" "$proc_root/600"

cat > "$proc_root/meminfo" <<'EOF'
MemTotal:         524288 kB
MemFree:           12000 kB
MemAvailable:     400000 kB
EOF

cat > "$proc_root/1/status" <<'EOF'
Name:	init
PPid:	0
VmRSS:	100 kB
EOF
cat > "$proc_root/100/status" <<'EOF'
Name:	sshd
PPid:	1
VmRSS:	50 kB
EOF
cat > "$proc_root/200/status" <<'EOF'
Name:	sshd
PPid:	100
VmRSS:	30 kB
EOF
cat > "$proc_root/300/status" <<'EOF'
Name:	sh
PPid:	200
VmRSS:	5 kB
EOF
cat > "$proc_root/400/status" <<'EOF'
Name:	nginx
PPid:	1
VmRSS:	40 kB
EOF
cat > "$proc_root/500/status" <<'EOF'
Name:	kworker
PPid:	1
Kthread:	1
EOF
cat > "$proc_root/600/status" <<'EOF'
Name:	vanished
PPid:	1
VmRSS:	unavailable
EOF

write_valid_apk_db() {
	cat > "$apk_db" <<'EOF'
P:busybox
V:1.37.0-r0
I:100
D:so:libc.musl-x86_64.so.1

P:nginx
V:1.28.0-r0
I:250
p:cmd:nginx
EOF
}
write_valid_apk_db

: > "$etc_root/init.d/nginx"
: > "$etc_root/init.d/sshd"
: > "$etc_root/runlevels/default/nginx"
: > "$etc_root/runlevels/boot/nginx"
: > "$etc_root/runlevels/default/sshd"

cat > "$fake_bin/df" <<EOF
#!/bin/sh
[ "\$#" -eq 2 ] && [ "\$1" = -Pk ] && [ "\$2" = "$filesystem_root" ] || exit 9
printf '%s\n' \
	'Filesystem 1024-blocks Used Available Capacity Mounted on' \
	'/dev/vda3 1000 400 500 45% /'
EOF
write_valid_rc_service() {
cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" = -C ] || exit 9
shift
case $1:$2 in
	--exists:nginx) exit 0 ;;
	--exists:sshd) exit 0 ;;
	nginx:status)
		printf '%s\n' ' * status: started'
		exit 0
		;;
	sshd:status)
		printf '%s\n' ' * status: stopped'
		exit 3
		;;
	*) exit 9 ;;
esac
EOF
	chmod +x "$fake_bin/rc-service"
}
write_valid_rc_service
cat > "$fake_bin/find" <<EOF
#!/bin/sh
[ "\$#" -eq 4 ] && [ "\$1" = "$etc_root/runlevels" ] &&
	[ "\$2" = -type ] && [ "\$3" = l ] && [ "\$4" = -print ] || exit 9
printf '%s\n' \
	'$etc_root/runlevels/default/nginx' \
	'$etc_root/runlevels/boot/nginx' \
	'$etc_root/runlevels/default/sshd'
EOF
chmod +x "$fake_bin/df" "$fake_bin/find"

stdout_file=$temp_root/stdout
stderr_file=$temp_root/stderr
expected_file=$temp_root/expected

run_subject() {
	: > "$stdout_file"
	: > "$stderr_file"
	if env \
		PATH="$fake_bin:$PATH" \
		AJO_GUEST_METRICS_PROC_ROOT="$proc_root" \
		AJO_GUEST_METRICS_FILESYSTEM_ROOT="$filesystem_root" \
		AJO_GUEST_METRICS_APK_DB="$apk_db" \
		AJO_GUEST_METRICS_ETC_ROOT="$etc_root" \
		AJO_GUEST_METRICS_SELF_PID=300 \
		"$subject_shell" "$subject" "$@" >"$stdout_file" 2>"$stderr_file"; then
		subject_status=0
	else
		subject_status=$?
	fi
}

assert_operational_failure() {
	case_name=$1
	failure_stage=$2
	[ "$subject_status" -eq 1 ] ||
		fail "$case_name returned status $subject_status instead of 1"
	[ ! -s "$stdout_file" ] || fail "$case_name wrote partial stdout"
	printf '[ajo] [error] cannot collect guest %s metrics\n' \
		"$failure_stage" > "$expected_file"
	cmp -s "$expected_file" "$stderr_file" ||
		fail "$case_name did not return the generic operational error"
}

run_subject snapshot
if [ "$subject_status" -ne 0 ]; then
	cat "$stderr_file" >&2
	fail 'complete snapshot failed'
fi

cat > "$expected_file" <<'EOF'
schema	ajo.metrics.guest.v1
memory_total_kib	524288
filesystem_total_kib	1000
filesystem_used_kib	400
filesystem_available_kib	500
filesystem_reserved_kib	100
package_count	2
package_installed_bytes	350
process_sampled_count	4
process_skipped_count	1
process_rss_sum_kib	190
process_excluded_count	2
openrc_runlevel_link_count	3
openrc_enabled_service_count	2
openrc_started_service_count	1
EOF

if ! cmp -s "$expected_file" "$stdout_file"; then
	printf '[ajo] expected guest metrics:\n' >&2
	cat "$expected_file" >&2
	printf '[ajo] actual guest metrics:\n' >&2
	cat "$stdout_file" >&2
	fail 'complete snapshot output changed'
fi
[ ! -s "$stderr_file" ] || fail 'complete snapshot wrote stderr'

valid_apk_db=$apk_db
apk_db=$temp_root/missing-apk-database
run_subject snapshot
assert_operational_failure 'missing APK database' package
apk_db=$valid_apk_db

valid_etc_root=$etc_root
etc_root=$temp_root/missing-openrc
run_subject snapshot
assert_operational_failure 'missing OpenRC runlevels' OpenRC
etc_root=$valid_etc_root

run_subject packages
[ "$subject_status" -eq 2 ] ||
	fail "legacy command returned status $subject_status instead of 2"
[ ! -s "$stdout_file" ] || fail 'legacy command wrote stdout'
cat > "$expected_file" <<'EOF'
[ajo] [error] usage: guest-metrics.sh snapshot
EOF
cmp -s "$expected_file" "$stderr_file" ||
	fail 'legacy command did not return the exact usage error'

cat > "$apk_db" <<'EOF'
P:busybox
V:1.37.0-r0
EOF
run_subject snapshot
assert_operational_failure 'malformed APK database' package
write_valid_apk_db

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" = -C ] || exit 9
shift
case $1:$2 in
	--exists:nginx|--exists:sshd) exit 0 ;;
	nginx:status)
		printf '%s\n' ' * status: starting'
		exit 0
		;;
	sshd:status)
		printf '%s\n' ' * status: stopped'
		exit 3
		;;
	*) exit 9 ;;
esac
EOF
chmod +x "$fake_bin/rc-service"
run_subject snapshot
assert_operational_failure 'malformed OpenRC status' OpenRC
write_valid_rc_service

cat > "$proc_root/300/status" <<'EOF'
Name:	sh
PPid:	200
VmRSS:	unavailable
EOF
run_subject snapshot
assert_operational_failure 'unauditable collector process' process

printf '[ajo] guest metrics tests passed\n'
