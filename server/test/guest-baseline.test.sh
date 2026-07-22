#!/bin/sh
set -eu
export LC_ALL=C

fail() {
	printf '[ajo] [error] guest baseline test: %s\n' "$*" >&2
	exit 1
}

case $0 in
	*/*) test_dir=${0%/*} ;;
	*) test_dir=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_dir" && pwd -P) || fail 'cannot resolve test directory'
subject=$test_dir/guest-baseline.sh
[ -x "$subject" ] || fail 'guest baseline collector is missing or not executable'

test_root=$(mktemp -d /tmp/ajo-server-guest-baseline-test.XXXXXX)
case $test_root in
	/tmp/ajo-server-guest-baseline-test.*) ;;
	*) fail 'unexpected temporary test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case $test_root in
		/tmp/ajo-server-guest-baseline-test.*)
			test_suffix=${test_root#/tmp/ajo-server-guest-baseline-test.}
			case $test_suffix in
				''|*/*) [ "$cleanup_status" -ne 0 ] || cleanup_status=1 ;;
				*)
					if ! rm -rf -- "$test_root" 2>/dev/null; then
						printf '[ajo] [error] cannot remove guest baseline test directory\n' >&2
						[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					fi
					;;
			esac
			;;
		*) [ "$cleanup_status" -ne 0 ] || cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
run_case() {
	expected_status=$1
	shift
	: > "$stdout_file"
	: > "$stderr_file"
	if "$@" > "$stdout_file" 2> "$stderr_file"; then
		actual_status=0
	else
		actual_status=$?
	fi
	if [ "$actual_status" -ne "$expected_status" ]; then
		cat "$stderr_file" >&2
		fail "expected status $expected_status, got $actual_status"
	fi
}

assert_output() {
	expected_output=$1
	actual_output=$(cat "$stdout_file")
	if [ "$actual_output" != "$expected_output" ]; then
		if [ -s "$stderr_file" ]; then
			cat "$stderr_file" >&2
		fi
		printf '[ajo] [error] expected collector output:\n%s\n' "$expected_output" >&2
		printf '[ajo] [error] actual collector output:\n%s\n' "$actual_output" >&2
		fail 'collector output did not match its schema'
	fi
	if [ -s "$stderr_file" ]; then
		cat "$stderr_file" >&2
		fail 'successful collector wrote stderr'
	fi
}

assert_clean_tmp() {
	if find "$fixture_tmp" -mindepth 1 -print | grep -q .; then
		fail 'collector left guest temporary files'
	fi
}

fixture=$test_root/fixture
fixture_tmp=$test_root/tmp
fixture_proc=$fixture/proc
fixture_etc=$fixture/etc
fixture_db=$fixture/lib/apk/db/installed
fake_bin=$test_root/bin
private_capture_shape=$test_root/private-capture-shape
current_uid=$(id -u)
real_stat=$(command -v stat)
real_cat=$(command -v cat)
real_mktemp=$(command -v mktemp)
real_rm=$(command -v rm)
real_setsid=$(command -v setsid) || fail 'cannot locate setsid'
mkdir -p "$fixture_tmp" "$fixture_proc/3" "$fixture_proc/10" "$fixture_proc/20" \
	"$fixture_proc/30" "$fixture_proc/40" "$fixture_proc/50" "$fixture_proc/60" \
	"$fixture_proc/70" \
	"$fixture_etc/apk" "$fixture_etc/init.d" \
	"$fixture_etc/runlevels/default" "$fixture_etc/runlevels/boot" \
	"$fixture_etc/runlevels/sysinit" \
	"${fixture_db%/*}" "$fake_bin"
for fixture_service in nginx sshd; do
	printf '#!/bin/sh\n' > "$fixture_etc/init.d/$fixture_service"
	chmod +x "$fixture_etc/init.d/$fixture_service"
done
ln -s "$fixture_etc/init.d/nginx" "$fixture_etc/runlevels/default/nginx"
ln -s "$fixture_etc/init.d/nginx" "$fixture_etc/runlevels/sysinit/nginx"
ln -s "$fixture_etc/init.d/sshd" "$fixture_etc/runlevels/boot/sshd"

cat > "$fixture_db" <<'EOF'
P:zeta
V:2.0-r1
I:2048
D:musl so:libz.so.1 !vlan>=1
p:cmd:zeta=2.0-r1

P:beta
V:1.5-r0
I:128
D:musl !openssh-client-krb5@edge
p:so:libz.so.1

P:alpha
V:1.0-r0
I:512
p:musl
EOF
printf 'zeta\nalpha\nbeta\n' > "$fixture_etc/apk/world"
printf 'init\n' > "$fixture_proc/3/comm"
printf 'Name:\tinit\nPPid:\t1\nVmRSS:\t100 kB\n' > "$fixture_proc/3/status"
printf 'sshd\n' > "$fixture_proc/10/comm"
printf 'Name:\tsshd\nPPid:\t1\nVmRSS:\t60 kB\n' > "$fixture_proc/10/status"
printf 'sshd-session\n' > "$fixture_proc/20/comm"
printf 'Name:\tsshd-session\nPPid:\t10\nVmRSS:\t12 kB\n' > "$fixture_proc/20/status"
printf 'ash\n' > "$fixture_proc/30/comm"
printf 'Name:\tash\nPPid:\t20\nVmRSS:\t8 kB\n' > "$fixture_proc/30/status"
printf 'worker\n' > "$fixture_proc/40/comm"
printf 'Name:\tworker\nPPid:\t3\nVmRSS:\t42 kB\n' > "$fixture_proc/40/status"
printf 'racing\n' > "$fixture_proc/50/comm"
printf 'Name:\tracing\nKthread:\t01\nPPid:\t3\n' > "$fixture_proc/50/status"
printf 'Name:\tlate-name\nPPid:\t3\nVmRSS:\t9 kB\n' > "$fixture_proc/60/status"
printf 'kworker/0:0\n' > "$fixture_proc/70/comm"
printf 'Name:\tkworker/0:0\nKthread:\t1\nPPid:\t3\n' > "$fixture_proc/70/status"
cat > "$fake_bin/df" <<EOF
#!/bin/sh
private_dir=
for private_candidate in '$fixture_tmp'/ajo-guest-baseline.*; do
	[ -d "\$private_candidate" ] || continue
	[ -z "\$private_dir" ] || exit 91
	private_dir=\$private_candidate
done
[ -n "\$private_dir" ] || exit 92
[ "\$('$real_stat' -c '%u:%a' "\$private_dir")" = '$current_uid:700' ] || exit 93
for private_name in output scratch; do
	private_file=\$private_dir/\$private_name
	[ -f "\$private_file" ] && [ ! -L "\$private_file" ] || exit 94
	[ "\$('$real_stat' -c '%u:%a' "\$private_file")" = '$current_uid:600' ] || exit 95
done
printf 'private\t%s\n' "\$private_dir" > '$private_capture_shape'
cat <<'OUTPUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda1 1000 300 650 32% /
OUTPUT
EOF
cat > "$fake_bin/find" <<EOF
#!/bin/sh
printf '%s\n' \
	'$fixture_etc/runlevels/default/nginx' \
	'$fixture_etc/runlevels/boot/sshd' \
	'$fixture_etc/runlevels/sysinit/nginx'
EOF
cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
case $1:$2 in
	nginx:status)
		printf ' * status: started\n'
		exit 0
		;;
	sshd:status)
		printf ' * status: stopped\n'
		exit 3
		;;
	*) exit 1 ;;
esac
EOF
apk_graph=$test_root/apk-dot
vlan_node='  "vlan" [style=dashed, color=red, fontcolor=red, shape=octagon];'
openssh_node='  "openssh-client-krb5" [style=dashed, color=red, fontcolor=red, shape=octagon];'
write_apk_graph() {
	{
		printf '%s\n' \
			'digraph "apkindex" {' \
			' rankdir=LR;' \
			' node [shape=box];' \
			' "zeta-2.0-r1" -> "alpha-1.0-r0"[];' \
			' "zeta-2.0-r1" -> "beta-1.5-r0"[];' \
			' "beta-1.5-r0" -> "alpha-1.0-r0"[];'
		printf '%s\n' "$@"
		printf '%s\n' '}'
	} > "$apk_graph"
}
write_apk_graph "$vlan_node" "$openssh_node"
cat > "$fake_bin/apk" <<EOF
#!/bin/sh
[ "\$#" -eq 2 ] && [ "\$1" = dot ] && [ "\$2" = --installed ] || exit 2
cat -- '$apk_graph'
EOF
chmod +x "$fake_bin/apk" "$fake_bin/df" "$fake_bin/find" \
	"$fake_bin/rc-service"
valid_apk=$test_root/valid-apk
cp "$fake_bin/apk" "$valid_apk"
valid_df=$test_root/valid-df
cp "$fake_bin/df" "$valid_df"
valid_find=$test_root/valid-find
cp "$fake_bin/find" "$valid_find"

run_collector() {
	env \
		AJO_BASELINE_TMP_ROOT="$fixture_tmp" \
		AJO_BASELINE_FILESYSTEM_ROOT="$fixture" \
		AJO_BASELINE_APK_DB="$fixture_db" \
		AJO_BASELINE_WORLD_FILE="$fixture_etc/apk/world" \
		AJO_BASELINE_PROC_ROOT="$fixture_proc" \
		AJO_BASELINE_PROC_SELF_PID=30 \
		AJO_BASELINE_ETC_ROOT="$fixture_etc" \
		PATH="$fake_bin:$PATH" \
		"$subject" "$1"
}

run_package_closures_with_db() {
	package_db=$1
	env \
		AJO_BASELINE_TMP_ROOT="$fixture_tmp" \
		AJO_BASELINE_APK_DB="$package_db" \
		PATH="$fake_bin:$PATH" \
		"$subject" package-closures
}

run_process_collector_with_pid() {
	env \
		AJO_BASELINE_TMP_ROOT="$fixture_tmp" \
		AJO_BASELINE_PROC_ROOT="$fixture_proc" \
		AJO_BASELINE_PROC_SELF_PID="$1" \
		PATH="$fake_bin:$PATH" \
		"$subject" processes
}

run_collector_in_new_session() {
	"$real_setsid" env \
		AJO_BASELINE_TMP_ROOT="$fixture_tmp" \
		AJO_BASELINE_FILESYSTEM_ROOT="$fixture" \
		AJO_BASELINE_APK_DB="$fixture_db" \
		AJO_BASELINE_WORLD_FILE="$fixture_etc/apk/world" \
		AJO_BASELINE_PROC_ROOT="$fixture_proc" \
		AJO_BASELINE_PROC_SELF_PID=30 \
		AJO_BASELINE_ETC_ROOT="$fixture_etc" \
		PATH="$fake_bin:$PATH" \
		"$subject" "$1"
}

run_case 0 run_collector filesystem
[ -s "$private_capture_shape" ] || fail 'collector did not use a private capture directory'
assert_output 'schema	ajo.baseline.filesystem.v1
total_kib	1000
used_kib	300
available_kib	650
reserved_kib	50'
assert_clean_tmp

creation_signal_marker=$test_root/creation-signal
cat > "$fake_bin/mktemp" <<EOF
#!/bin/sh
created_dir=\$('$real_mktemp' "\$@") || exit 91
printf '%s\n' "\$created_dir" > '$creation_signal_marker'
kill -TERM 0 || exit 92
printf '%s\n' "\$created_dir"
EOF
chmod +x "$fake_bin/mktemp"
run_case 143 run_collector_in_new_session filesystem
[ ! -s "$stdout_file" ] || fail 'signal during capture-directory creation leaked output'
[ -s "$creation_signal_marker" ] || fail 'creation signal did not reach the mktemp edge'
creation_signal_dir=$(cat "$creation_signal_marker")
case $creation_signal_dir in
	"$fixture_tmp"/ajo-guest-baseline.*) ;;
	*) fail 'creation signal recorded an unexpected private directory' ;;
esac
[ ! -e "$creation_signal_dir" ] && [ ! -L "$creation_signal_dir" ] || \
	fail 'signal during mktemp left an attributable private directory'
rm -f "$fake_bin/mktemp"
assert_clean_tmp

file_creation_signal_marker=$test_root/file-creation-signal
cat > "$fake_bin/stat" <<EOF
#!/bin/sh
stat_path=
for stat_argument do
	stat_path=\$stat_argument
done
case \$stat_path in
	'$fixture_tmp'/ajo-guest-baseline.*/output)
		if [ ! -e '$file_creation_signal_marker' ]; then
			printf '%s\n' "\$stat_path" > '$file_creation_signal_marker'
			kill -TERM 0 || exit 91
		fi
		;;
esac
exec '$real_stat' "\$@"
EOF
chmod +x "$fake_bin/stat"
run_case 143 run_collector_in_new_session filesystem
[ ! -s "$stdout_file" ] || fail 'signal during capture-file creation leaked output'
[ -s "$file_creation_signal_marker" ] || \
	fail 'file creation signal did not reach the identity-transfer edge'
file_creation_signal_path=$(cat "$file_creation_signal_marker")
case $file_creation_signal_path in
	"$fixture_tmp"/ajo-guest-baseline.*/output) ;;
	*) fail 'file creation signal recorded an unexpected capture path' ;;
esac
[ ! -e "${file_creation_signal_path%/output}" ] && \
	[ ! -L "${file_creation_signal_path%/output}" ] || \
	fail 'signal during capture-file creation left an attributable directory'
rm -f "$fake_bin/stat"
assert_clean_tmp

unknown_capture_marker=$test_root/unknown-capture
cat > "$fake_bin/df" <<EOF
#!/bin/sh
private_dir=
for private_candidate in '$fixture_tmp'/ajo-guest-baseline.*; do
	[ -d "\$private_candidate" ] || continue
	[ -z "\$private_dir" ] || exit 91
	private_dir=\$private_candidate
done
[ -n "\$private_dir" ] || exit 92
: > "\$private_dir/unexpected"
printf '%s\n' "\$private_dir" > '$unknown_capture_marker'
cat <<'OUTPUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda1 1000 300 650 32% /
OUTPUT
EOF
chmod +x "$fake_bin/df"
run_case 1 run_collector filesystem
[ ! -s "$stdout_file" ] || fail 'unknown temporary entry leaked collector output'
unknown_capture_dir=$(cat "$unknown_capture_marker")
case $unknown_capture_dir in
	"$fixture_tmp"/ajo-guest-baseline.*) ;;
	*) fail 'unknown-entry test did not identify an owned private directory' ;;
esac
[ -f "$unknown_capture_dir/unexpected" ] || \
	fail 'collector removed an unknown private-directory entry'
[ -f "$unknown_capture_dir/output" ] && \
	[ -f "$unknown_capture_dir/scratch" ] || \
	fail 'collector partially removed owned files beside an unknown entry'
rm -rf -- "$unknown_capture_dir"
assert_clean_tmp

replacement_capture_marker=$test_root/replacement-capture
replacement_target=$test_root/replacement-target
printf 'unchanged\n' > "$replacement_target"
cat > "$fake_bin/df" <<EOF
#!/bin/sh
private_dir=
for private_candidate in '$fixture_tmp'/ajo-guest-baseline.*; do
	[ -d "\$private_candidate" ] || continue
	[ -z "\$private_dir" ] || exit 91
	private_dir=\$private_candidate
done
[ -n "\$private_dir" ] || exit 92
rm -f -- "\$private_dir/output" || exit 93
ln -s '$replacement_target' "\$private_dir/output" || exit 94
printf '%s\n' "\$private_dir" > '$replacement_capture_marker'
cat <<'OUTPUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda1 1000 300 650 32% /
OUTPUT
EOF
chmod +x "$fake_bin/df"
run_case 1 run_collector filesystem
[ ! -s "$stdout_file" ] || fail 'replaced capture file leaked collector output'
replacement_capture_dir=$(cat "$replacement_capture_marker")
case $replacement_capture_dir in
	"$fixture_tmp"/ajo-guest-baseline.*) ;;
	*) fail 'replacement test did not identify an owned private directory' ;;
esac
[ -L "$replacement_capture_dir/output" ] || \
	fail 'collector removed a replaced capture path'
[ "$(cat "$replacement_target")" = unchanged ] || \
	fail 'collector wrote through a replaced capture path'
[ -f "$replacement_capture_dir/scratch" ] || \
	fail 'collector partially removed scratch beside a replacement'
rm -rf -- "$replacement_capture_dir"
assert_clean_tmp

directory_replacement_marker=$test_root/directory-replacement
cat > "$fake_bin/df" <<EOF
#!/bin/sh
private_dir=
for private_candidate in '$fixture_tmp'/ajo-guest-baseline.*; do
	[ -d "\$private_candidate" ] || continue
	[ -z "\$private_dir" ] || exit 91
	private_dir=\$private_candidate
done
[ -n "\$private_dir" ] || exit 92
original_dir=\$private_dir.original
mv -- "\$private_dir" "\$original_dir" || exit 93
mkdir -- "\$private_dir" || exit 94
chmod 700 "\$private_dir" || exit 95
: > "\$private_dir/replacement"
printf '%s\t%s\n' "\$private_dir" "\$original_dir" > \
	'$directory_replacement_marker'
cat <<'OUTPUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda1 1000 300 650 32% /
OUTPUT
EOF
chmod +x "$fake_bin/df"
run_case 1 run_collector filesystem
[ ! -s "$stdout_file" ] || fail 'replaced private directory leaked collector output'
directory_replacement_values=$(cat "$directory_replacement_marker")
directory_replacement_tab=$(printf '\tX')
directory_replacement_tab=${directory_replacement_tab%X}
directory_replacement_path=${directory_replacement_values%%"$directory_replacement_tab"*}
directory_original_path=${directory_replacement_values#*"$directory_replacement_tab"}
case $directory_replacement_path:$directory_original_path in
	"$fixture_tmp"/ajo-guest-baseline.*:"$fixture_tmp"/ajo-guest-baseline.*.original) ;;
	*) fail 'directory replacement escaped the test temporary root' ;;
esac
[ -f "$directory_replacement_path/replacement" ] || \
	fail 'collector removed a replacement private directory'
[ -f "$directory_original_path/output" ] && \
	[ -f "$directory_original_path/scratch" ] || \
	fail 'collector removed files from the displaced owned directory'
rm -rf -- "$directory_replacement_path" "$directory_original_path"
assert_clean_tmp
cp "$valid_df" "$fake_bin/df"
chmod +x "$fake_bin/df"

descriptor_replacement_marker=$test_root/descriptor-replacement
descriptor_replacement_target=$test_root/descriptor-replacement-target
printf 'replacement-secret\n' > "$descriptor_replacement_target"
cat > "$fake_bin/cat" <<EOF
#!/bin/sh
if [ "\$#" -eq 2 ] && [ "\$1" = -- ]; then
	case \$2 in
		/proc/self/fd/[34])
			private_dir=
			for private_candidate in '$fixture_tmp'/ajo-guest-baseline.*; do
				[ -d "\$private_candidate" ] || continue
				[ -z "\$private_dir" ] || exit 91
				private_dir=\$private_candidate
			done
			[ -n "\$private_dir" ] || exit 92
			rm -f -- "\$private_dir/output" || exit 93
			ln -s '$descriptor_replacement_target' \
				"\$private_dir/output" || exit 94
			printf '%s\n' "\$private_dir" > '$descriptor_replacement_marker'
			;;
	esac
fi
exec '$real_cat' "\$@"
EOF
chmod +x "$fake_bin/cat"
run_case 1 run_collector filesystem
if grep -F 'replacement-secret' "$stdout_file" >/dev/null; then
	fail 'replaced capture path leaked data during descriptor-bound output'
fi
descriptor_replacement_dir=$(cat "$descriptor_replacement_marker")
case $descriptor_replacement_dir in
	"$fixture_tmp"/ajo-guest-baseline.*) ;;
	*) fail 'descriptor replacement did not identify its private directory' ;;
esac
[ -L "$descriptor_replacement_dir/output" ] || \
	fail 'collector removed a path replaced during descriptor-bound output'
[ "$(cat "$descriptor_replacement_target")" = replacement-secret ] || \
	fail 'collector modified the replacement target during descriptor-bound output'
rm -rf -- "$descriptor_replacement_dir"
rm -f "$fake_bin/cat"
assert_clean_tmp

cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
kill -TERM "$PPID" || exit 91
cat <<'OUTPUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/vda1 1000 300 650 32% /
OUTPUT
EOF
chmod +x "$fake_bin/df"
run_case 143 run_collector filesystem
[ ! -s "$stdout_file" ] || fail 'TERM during collection leaked output'
assert_clean_tmp
cp "$valid_df" "$fake_bin/df"
chmod +x "$fake_bin/df"

cleanup_signal_marker=$test_root/cleanup-signal
cat > "$fake_bin/rm" <<EOF
#!/bin/sh
if [ ! -e '$cleanup_signal_marker' ]; then
	printf 'injected\n' > '$cleanup_signal_marker'
	kill -HUP "\$PPID" || exit 91
fi
exec '$real_rm' "\$@"
EOF
chmod +x "$fake_bin/rm"
run_case 129 run_collector filesystem
assert_output 'schema	ajo.baseline.filesystem.v1
total_kib	1000
used_kib	300
available_kib	650
reserved_kib	50'
[ -s "$cleanup_signal_marker" ] || fail 'cleanup signal injection did not run'
assert_clean_tmp

rm -f "$cleanup_signal_marker"
cat > "$fake_bin/df" <<'EOF'
#!/bin/sh
exit 9
EOF
chmod +x "$fake_bin/df"
run_case 1 run_collector filesystem
[ -s "$cleanup_signal_marker" ] || \
	fail 'failing collector cleanup signal injection did not run'
assert_clean_tmp
rm -f "$fake_bin/rm" "$cleanup_signal_marker"
cp "$valid_df" "$fake_bin/df"
chmod +x "$fake_bin/df"

kill_capture_marker=$test_root/kill-capture
kill_worker_done=$test_root/kill-worker-done
cat > "$fake_bin/df" <<EOF
#!/bin/sh
private_dir=
for private_candidate in '$fixture_tmp'/ajo-guest-baseline.*; do
	[ -d "\$private_candidate" ] || continue
	[ -z "\$private_dir" ] || exit 91
	private_dir=\$private_candidate
done
[ -n "\$private_dir" ] || exit 92
printf '%s\n' "\$private_dir" > '$kill_capture_marker'
collector_pid=\$PPID
while kill -0 "\$collector_pid" 2>/dev/null; do
	sleep 1
done
: > '$kill_worker_done'
exit 1
EOF
chmod +x "$fake_bin/df"
: > "$stdout_file"
: > "$stderr_file"
env \
	AJO_BASELINE_TMP_ROOT="$fixture_tmp" \
	AJO_BASELINE_FILESYSTEM_ROOT="$fixture" \
	AJO_BASELINE_APK_DB="$fixture_db" \
	AJO_BASELINE_WORLD_FILE="$fixture_etc/apk/world" \
	AJO_BASELINE_PROC_ROOT="$fixture_proc" \
	AJO_BASELINE_PROC_SELF_PID=30 \
	AJO_BASELINE_ETC_ROOT="$fixture_etc" \
	PATH="$fake_bin:$PATH" \
	"$subject" filesystem > "$stdout_file" 2> "$stderr_file" &
kill_collector_pid=$!
kill_wait=0
while [ ! -s "$kill_capture_marker" ] && [ "$kill_wait" -lt 10 ]; do
	sleep 1
	kill_wait=$((kill_wait + 1))
done
[ -s "$kill_capture_marker" ] || fail 'SIGKILL test did not reach collection'
kill -KILL "$kill_collector_pid"
if wait "$kill_collector_pid"; then
	kill_status=0
else
	kill_status=$?
fi
[ "$kill_status" -eq 137 ] || fail "expected SIGKILL status 137, got $kill_status"
kill_wait=0
while [ ! -e "$kill_worker_done" ] && [ "$kill_wait" -lt 10 ]; do
	sleep 1
	kill_wait=$((kill_wait + 1))
done
[ -e "$kill_worker_done" ] || fail 'SIGKILL test helper did not terminate'
[ ! -s "$stdout_file" ] || fail 'SIGKILL collector leaked output'
kill_capture_dir=$(cat "$kill_capture_marker")
case $kill_capture_dir in
	"$fixture_tmp"/ajo-guest-baseline.*) ;;
	*) fail 'SIGKILL residue is not attributable to the private collector directory' ;;
esac
[ -d "$kill_capture_dir" ] && [ ! -L "$kill_capture_dir" ] || \
	fail 'SIGKILL did not preserve the private collector directory'
[ "$("$real_stat" -c '%u:%a' "$kill_capture_dir")" = "$current_uid:700" ] || \
	fail 'SIGKILL residue lost private-directory ownership'
for kill_capture_name in output scratch; do
	kill_capture_file=$kill_capture_dir/$kill_capture_name
	[ -f "$kill_capture_file" ] && [ ! -L "$kill_capture_file" ] || \
		fail 'SIGKILL residue contains an invalid collector file'
	[ "$("$real_stat" -c '%u:%a' "$kill_capture_file")" = "$current_uid:600" ] || \
		fail 'SIGKILL residue lost private-file ownership'
done
rm -rf -- "$kill_capture_dir"
assert_clean_tmp
cp "$valid_df" "$fake_bin/df"
chmod +x "$fake_bin/df"

run_case 0 run_collector packages
expected_packages=$(
	printf 'schema\tajo.baseline.packages.v1\n'
	printf 'name\tversion\tinstalled_bytes\tdirect_dependencies\tprovided_capabilities\n'
	printf 'alpha\t1.0-r0\t512\t\tmusl\n'
	printf 'beta\t1.5-r0\t128\tmusl !openssh-client-krb5@edge\tso:libz.so.1\n'
	printf 'zeta\t2.0-r1\t2048\tmusl so:libz.so.1 !vlan>=1\tcmd:zeta=2.0-r1'
)
assert_output "$expected_packages"
assert_clean_tmp

run_case 0 run_collector package-closures
assert_output 'schema	ajo.baseline.package-closures.v1
name	version	installed_bytes	resolved_dependencies	dependency_closure_count	dependency_closure_installed_bytes
alpha	1.0-r0	512		0	0
beta	1.5-r0	128	alpha	1	512
zeta	2.0-r1	2048	alpha beta	2	640'
assert_clean_tmp

write_apk_graph "$vlan_node" "$openssh_node" \
	'  "ghost" [style=dashed, color=red, fontcolor=red, shape=octagon];'
run_case 1 run_collector package-closures
[ ! -s "$stdout_file" ] || fail 'unmatched unresolved node leaked closure output'
assert_clean_tmp

write_apk_graph "$vlan_node" "$vlan_node" "$openssh_node"
run_case 1 run_collector package-closures
[ ! -s "$stdout_file" ] || fail 'duplicate unresolved node leaked closure output'
assert_clean_tmp

write_apk_graph \
	'  "vlan" [style=dashed, color=red, fontcolor=red, shape=ellipse];' \
	"$openssh_node"
run_case 1 run_collector package-closures
[ ! -s "$stdout_file" ] || fail 'malformed unresolved node leaked closure output'
assert_clean_tmp

installed_conflict_db=$test_root/installed-conflict
sed 's/^D:musl !openssh-client-krb5@edge$/& !alpha/' \
	"$fixture_db" > "$installed_conflict_db"
write_apk_graph "$vlan_node" "$openssh_node" \
	'  "alpha" [style=dashed, color=red, fontcolor=red, shape=octagon];'
run_case 1 run_package_closures_with_db "$installed_conflict_db"
[ ! -s "$stdout_file" ] || fail 'installed unresolved node leaked closure output'
assert_clean_tmp

provided_conflict_db=$test_root/provided-conflict
sed 's/^D:musl !openssh-client-krb5@edge$/& !cmd:zeta>=1/' \
	"$fixture_db" > "$provided_conflict_db"
write_apk_graph "$vlan_node" "$openssh_node" \
	'  "cmd:zeta" [style=dashed, color=red, fontcolor=red, shape=octagon];'
run_case 1 run_package_closures_with_db "$provided_conflict_db"
[ ! -s "$stdout_file" ] || fail 'provided unresolved node leaked closure output'
assert_clean_tmp

cat > "$fake_bin/apk" <<'EOF'
#!/bin/sh
printf 'raw apk failure\n' >&2
exit 9
EOF
chmod +x "$fake_bin/apk"
run_case 1 run_collector package-closures
[ ! -s "$stdout_file" ] || fail 'failed APK graph leaked partial closure output'
if grep -Ev '^\[ajo\] \[error\] ' "$stderr_file" | grep -q .; then
	fail 'failed APK graph leaked an unprefixed diagnostic'
fi
assert_clean_tmp
cp "$valid_apk" "$fake_bin/apk"
chmod +x "$fake_bin/apk"
write_apk_graph "$vlan_node" "$openssh_node"

mv_called_marker=$test_root/mv-called
cat > "$fake_bin/mv" <<EOF
#!/bin/sh
: > '$mv_called_marker'
exit 9
EOF
chmod +x "$fake_bin/mv"
run_case 0 run_collector packages
assert_output "$expected_packages"
[ ! -e "$mv_called_marker" ] || fail 'collector replaced an owned capture file with mv'
assert_clean_tmp
rm -f "$fake_bin/mv"

run_case 0 run_collector world
assert_output 'alpha
beta
zeta'
assert_clean_tmp

real_awk=$(command -v awk)
process_attempt_log=$test_root/process-attempts
cat > "$fake_bin/awk" <<EOF
#!/bin/sh
awk_last_argument=
for awk_argument do
	awk_last_argument=\$awk_argument
done
if [ "\$awk_last_argument" = '$fixture_proc/50/status' ]; then
	printf 'attempt\n' >> '$process_attempt_log'
fi
exec '$real_awk' "\$@"
EOF
chmod +x "$fake_bin/awk"
run_case 0 run_collector processes
assert_output 'schema	ajo.baseline.processes.v2
pid	ppid	name	rss_kib	disposition	reason
3	1	init	100	sampled	idle
10	1	sshd	60	sampled	idle
20	10	sshd-session	12	excluded	session_ancestor
30	20	ash	8	excluded	collector
40	3	worker	42	sampled	idle
50	3	racing	unavailable	skipped	unavailable
60	3	unavailable	9	skipped	unavailable
70	3	kworker/0:0	0	sampled	kernel_thread
sampled_count	4
skipped_count	2
rss_sum_kib	202
excluded_count	2
excluded_rss_sum_kib	20'
[ "$(grep -c '^attempt$' "$process_attempt_log")" -eq 3 ] || \
	fail 'persistent process race did not stop after three attempts'
assert_clean_tmp
rm -f "$fake_bin/awk" "$process_attempt_log"

process_rss_retry_marker=$test_root/process-rss-retry
process_name_retry_marker=$test_root/process-name-retry
cat > "$fake_bin/awk" <<EOF
#!/bin/sh
awk_last_argument=
for awk_argument do
	awk_last_argument=\$awk_argument
done
if [ "\$awk_last_argument" = '$fixture_proc/50/status' ] && \
	[ ! -e '$process_rss_retry_marker' ]; then
	if '$real_awk' "\$@"; then
		awk_status=0
	else
		awk_status=\$?
	fi
	printf 'Name:\tracing\nPPid:\t3\nVmRSS:\t7 kB\n' > \
		'$fixture_proc/50/status'
	: > '$process_rss_retry_marker'
	exit "\$awk_status"
fi
if [ "\$awk_last_argument" = '$fixture_proc/60/comm' ] && \
	[ ! -e '$process_name_retry_marker' ]; then
	if '$real_awk' "\$@"; then
		awk_status=0
	else
		awk_status=\$?
	fi
	printf 'late-name\n' > '$fixture_proc/60/comm'
	: > '$process_name_retry_marker'
	exit "\$awk_status"
fi
exec '$real_awk' "\$@"
EOF
chmod +x "$fake_bin/awk"
run_case 0 run_collector processes
assert_output 'schema	ajo.baseline.processes.v2
pid	ppid	name	rss_kib	disposition	reason
3	1	init	100	sampled	idle
10	1	sshd	60	sampled	idle
20	10	sshd-session	12	excluded	session_ancestor
30	20	ash	8	excluded	collector
40	3	worker	42	sampled	idle
50	3	racing	7	sampled	idle
60	3	late-name	9	sampled	idle
70	3	kworker/0:0	0	sampled	kernel_thread
sampled_count	6
skipped_count	0
rss_sum_kib	218
excluded_count	2
excluded_rss_sum_kib	20'
assert_clean_tmp
rm -f "$fake_bin/awk" "$process_rss_retry_marker" \
	"$process_name_retry_marker" "$fixture_proc/60/comm"
printf 'Name:\tracing\nKthread:\t01\nPPid:\t3\n' > "$fixture_proc/50/status"

printf 'Name:\tash\nPPid:\t999\nVmRSS:\t8 kB\n' > "$fixture_proc/30/status"
run_case 1 run_collector processes
[ ! -s "$stdout_file" ] || fail 'unverifiable collector ancestry leaked partial stdout'
if ! grep -Fx '[ajo] [error] cannot identify guest process snapshot exclusions' \
	"$stderr_file" >/dev/null; then
	fail 'unverifiable collector ancestry did not fail closed'
fi
assert_clean_tmp
printf 'Name:\tash\nPPid:\t20\nVmRSS:\t8 kB\n' > "$fixture_proc/30/status"

run_case 1 run_process_collector_with_pid 12x
[ ! -s "$stdout_file" ] || fail 'malformed collector PID leaked partial stdout'
if grep -Ev '^\[ajo\] \[error\] ' "$stderr_file" | grep -q .; then
	fail 'malformed collector PID leaked an unprefixed diagnostic'
fi
assert_clean_tmp

run_case 0 run_collector services
assert_output 'schema	ajo.baseline.services.v1
runlevel	service	enabled	started
boot	sshd	true	false
default	nginx	true	true
sysinit	nginx	true	true
runlevel_link_count	3
enabled_service_count	2
started_service_count	1'
assert_clean_tmp

valid_rc_service=$test_root/valid-rc-service
cp "$fake_bin/rc-service" "$valid_rc_service"
service_status_log=$test_root/service-status-log
cat > "$fake_bin/rc-service" <<EOF
#!/bin/sh
[ "\$1" != --exists ] || exit 0
printf '%s\n' "\$1" >> '$service_status_log'
case \$1:\$2 in
	nginx:status)
		printf ' * status: started\n'
		exit 0
		;;
	sshd:status)
		printf ' * status: stopped\n'
		exit 3
		;;
	*) exit 1 ;;
esac
EOF
chmod +x "$fake_bin/rc-service"
run_case 0 run_collector services
[ "$(grep -c '^nginx$' "$service_status_log")" -eq 1 ] || \
	fail 'collector queried a duplicate OpenRC service more than once'
[ "$(grep -c '^sshd$' "$service_status_log")" -eq 1 ] || \
	fail 'collector did not query each unique OpenRC service exactly once'
assert_clean_tmp
rm -f "$service_status_log"

ln -s "$fixture_etc/init.d/syslog" "$fixture_etc/runlevels/boot/syslog"
cat > "$fake_bin/find" <<EOF
#!/bin/sh
printf '%s\n' \
	'$fixture_etc/runlevels/default/nginx' \
	'$fixture_etc/runlevels/boot/sshd' \
	'$fixture_etc/runlevels/sysinit/nginx' \
	'$fixture_etc/runlevels/boot/syslog'
EOF
cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
if [ "$1" = --exists ]; then
	case $2 in
		nginx|sshd) exit 0 ;;
		syslog) exit 9 ;;
		*) exit 2 ;;
	esac
fi
case $1:$2 in
	nginx:status)
		printf ' * status: started\n'
		exit 0
		;;
	sshd:status)
		printf ' * status: stopped\n'
		exit 3
		;;
	*) exit 9 ;;
esac
EOF
chmod +x "$fake_bin/find" "$fake_bin/rc-service"
run_case 0 run_collector services
assert_output 'schema	ajo.baseline.services.v1
runlevel	service	enabled	started
boot	sshd	true	false
boot	syslog	false	false
default	nginx	true	true
sysinit	nginx	true	true
runlevel_link_count	4
enabled_service_count	2
started_service_count	1'
assert_clean_tmp
rm -f "$fixture_etc/runlevels/boot/syslog"

ln -s "$fixture_etc/init.d/missing-nginx" \
	"$fixture_etc/runlevels/boot/nginx"
cat > "$fake_bin/find" <<EOF
#!/bin/sh
printf '%s\n' \
	'$fixture_etc/runlevels/default/nginx' \
	'$fixture_etc/runlevels/boot/nginx'
EOF
cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
[ "$1:$2" = nginx:status ] || exit 9
printf ' * status: started\n'
exit 0
EOF
chmod +x "$fake_bin/find" "$fake_bin/rc-service"
run_case 0 run_collector services
assert_output 'schema	ajo.baseline.services.v1
runlevel	service	enabled	started
boot	nginx	false	false
default	nginx	true	true
runlevel_link_count	2
enabled_service_count	1
started_service_count	1'
assert_clean_tmp
rm -f "$fixture_etc/runlevels/boot/nginx"

cat > "$fake_bin/find" <<EOF
#!/bin/sh
printf '%s\n' '$fixture_etc/runlevels/boot/sshd'
EOF
cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 1
exit 9
EOF
chmod +x "$fake_bin/find" "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'unresolved existing OpenRC service leaked output'
if ! grep -Fx '[ajo] [error] guest OpenRC service link does not resolve to a service' \
	"$stderr_file" >/dev/null; then
	fail 'unresolved existing OpenRC service did not fail closed'
fi
assert_clean_tmp

cat > "$fake_bin/rc-service" <<EOF
#!/bin/sh
if [ "\$1" = --exists ]; then
	rm -f -- '$fixture_etc/runlevels/boot/sshd'
	ln -s '$fixture_etc/init.d/nginx' '$fixture_etc/runlevels/boot/sshd'
	exit 0
fi
[ "\$1:\$2" = sshd:status ] || exit 9
printf ' * status: stopped\n'
exit 3
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'replaced OpenRC service link leaked output'
if ! grep -Fx '[ajo] [error] guest OpenRC service link changed during collection' \
	"$stderr_file" >/dev/null; then
	fail 'replaced OpenRC service link did not fail closed'
fi
assert_clean_tmp
rm -f "$fixture_etc/runlevels/boot/sshd"
ln -s "$fixture_etc/init.d/sshd" "$fixture_etc/runlevels/boot/sshd"

cp "$valid_find" "$fake_bin/find"
cp "$valid_rc_service" "$fake_bin/rc-service"
chmod +x "$fake_bin/find" "$fake_bin/rc-service"

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
printf ' * status: started with trailing data\n'
exit 0
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'non-exact OpenRC status leaked partial output'
if ! grep -Fx '[ajo] [error] guest OpenRC service status is invalid' \
	"$stderr_file" >/dev/null; then
	fail 'non-exact OpenRC status did not fail closed'
fi
assert_clean_tmp

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
printf ' * status: started\n * status: started\n'
exit 0
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'multi-line OpenRC status leaked partial output'
assert_clean_tmp

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
printf ' * status: started\n\n'
exit 0
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'OpenRC status with an empty extra line leaked output'
assert_clean_tmp

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
printf ' * status: failed\n'
exit 1
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'OpenRC status error leaked partial output'
if ! grep -Fx '[ajo] [error] guest OpenRC service status is invalid' \
	"$stderr_file" >/dev/null; then
	fail 'OpenRC status error did not fail closed'
fi
assert_clean_tmp

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
printf ' * status: unknown\n'
exit 3
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'unknown OpenRC state leaked partial output'
if ! grep -Fx '[ajo] [error] guest OpenRC service status is invalid' \
	"$stderr_file" >/dev/null; then
	fail 'unknown OpenRC state did not fail closed'
fi
assert_clean_tmp

cat > "$fake_bin/rc-service" <<'EOF'
#!/bin/sh
[ "$1" != --exists ] || exit 0
printf ' * status: stopped\n'
exit 0
EOF
chmod +x "$fake_bin/rc-service"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'mismatched OpenRC status leaked partial output'
assert_clean_tmp
cp "$valid_rc_service" "$fake_bin/rc-service"
chmod +x "$fake_bin/rc-service"

run_case 0 "$subject" --help
if ! grep -Fx '[ajo] usage: guest-baseline.sh filesystem|package-closures|packages|processes|services|world' \
	"$stdout_file" >/dev/null; then
	fail 'help output is not prefixed'
fi
[ ! -s "$stderr_file" ] || fail 'help wrote stderr'
run_case 2 "$subject" invalid
[ ! -s "$stdout_file" ] || fail 'invalid command wrote stdout'
if ! grep -Fx '[ajo] [error] usage: guest-baseline.sh filesystem|package-closures|packages|processes|services|world' \
	"$stderr_file" >/dev/null; then
	fail 'invalid command did not emit prefixed usage'
fi

cat > "$fixture_db" <<'EOF'
P:broken
V:1-r0
I:not-a-number
EOF
run_case 1 run_collector packages
[ ! -s "$stdout_file" ] || fail 'invalid APK database leaked partial stdout'
if grep -Ev '^\[ajo\] \[error\] ' "$stderr_file" | grep -q .; then
	fail 'invalid APK database leaked an unprefixed diagnostic'
fi
assert_clean_tmp

tab=$(printf '\tX')
tab=${tab%X}
cat > "$fixture_db" <<EOF
P:broken-provides
V:1-r0
I:1
p:valid${tab}forged
EOF
run_case 1 run_collector packages
[ ! -s "$stdout_file" ] || fail 'invalid APK provides leaked partial stdout'
assert_clean_tmp

printf 'duplicate\nduplicate\n' > "$fixture_etc/apk/world"
run_case 1 run_collector world
[ ! -s "$stdout_file" ] || fail 'duplicate world entries leaked partial stdout'
assert_clean_tmp

cat > "$fake_bin/find" <<EOF
#!/bin/sh
printf '%s\n' '$fixture_etc/runlevels/default/group/nginx'
EOF
chmod +x "$fake_bin/find"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'invalid OpenRC link depth leaked partial stdout'
assert_clean_tmp

cat > "$fake_bin/sort" <<'EOF'
#!/bin/sh
exit 9
EOF
chmod +x "$fake_bin/sort"
run_case 1 run_collector processes
[ ! -s "$stdout_file" ] || fail 'failed process sort leaked partial stdout'
if grep -Ev '^\[ajo\] \[error\] ' "$stderr_file" | grep -q .; then
	fail 'failed process sort leaked an unprefixed diagnostic'
fi
assert_clean_tmp
rm -f "$fake_bin/sort"

cat > "$fake_bin/find" <<EOF
#!/bin/sh
printf '%s\n' '$fixture_etc/runlevels/default/-nginx'
EOF
chmod +x "$fake_bin/find"
run_case 1 run_collector services
[ ! -s "$stdout_file" ] || fail 'option-like OpenRC service leaked partial stdout'
assert_clean_tmp

printf '[ajo] guest baseline tests passed\n'
