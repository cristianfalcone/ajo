#!/bin/sh
set -eu

export LC_ALL=C

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
gate_subject=$repo_root/check.sh
build_subject=$repo_root/build.sh
make_subject=$repo_root/make.sh
common_subject=$repo_root/providers/common.sh
digitalocean_subject=$repo_root/providers/digitalocean.sh
harness_subject=$repo_root/test/test.sh
session_subject=$repo_root/test/session.sh
baseline_subject=$repo_root/test/baseline.sh
baseline_run_subject=$repo_root/test/baseline-run.sh
readiness_subject=$repo_root/test/readiness.sh
guest_baseline_subject=$repo_root/test/guest-baseline.sh
php_log_subjects="
$repo_root/test/metadata/ssh-key.php
$repo_root/test/metadata/aws/index.php
$repo_root/test/metadata/azure/index.php
$repo_root/test/metadata/digitalocean/index.php
$repo_root/test/metadata/gcp/index.php
"

log() {
	printf '[ajo] %s\n' "$*"
}

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

for subject in "$gate_subject" "$build_subject" "$make_subject" "$common_subject" "$digitalocean_subject" "$harness_subject" "$session_subject" "$baseline_subject" "$baseline_run_subject" "$readiness_subject" "$guest_baseline_subject"; do
	[ -f "$subject" ] || fail "missing subject: $subject"
done
printf '%s\n' "$php_log_subjects" | while IFS= read -r subject; do
	[ -z "$subject" ] || [ -f "$subject" ] || fail "missing subject: $subject"
done
for required_command in awk cat chmod cp dirname env grep kill ln mkdir mktemp rm setsid; do
	command -v "$required_command" >/dev/null 2>&1 || fail "required command not found: $required_command"
done
real_setsid=$(command -v setsid) || fail 'cannot locate setsid'
real_rm=$(command -v rm) || fail 'cannot locate rm'

temp_parent=${TMPDIR:-/tmp}
temp_parent=$(CDPATH='' cd -- "$temp_parent" && pwd -P) || fail 'cannot resolve temporary directory'
temp_prefix=$temp_parent/ajo-logging-test.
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
escape=$(printf '\033')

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
	[ "$actual_status" -eq "$expected_status" ] || fail "$case_name: expected status $expected_status, got $actual_status"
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
			"[ajo] [error]"*|"[ajo] [warning]"*) fail "$case_name: severity emitted on stdout" ;;
			"[ajo]"|"[ajo] "*) ;;
			*) fail "$case_name: unprefixed stdout" ;;
		esac
		case $line in
			*"$escape"*|*'ERROR:'*|*'WARN:'*|*'Warning:'*|*'==>'*) fail "$case_name: legacy decoration leaked" ;;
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
			*) fail "$case_name: stderr is not an Ajo error" ;;
		esac
		case $line in
			*"$escape"*|*'ERROR:'*|*'WARN:'*|*'Warning:'*|*'==>'*) fail "$case_name: legacy decoration leaked" ;;
		esac
	done < "$file"
}

assert_warning_lines() {
	case_name=$1
	file=$2
	[ -s "$file" ] || fail "$case_name: expected warning output"
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
			"[ajo] [warning] "*) ;;
			*) fail "$case_name: stderr is not an Ajo warning" ;;
		esac
		case $line in
			*"$escape"*|*'ERROR:'*|*'WARN:'*|*'Warning:'*|*'==>'*) fail "$case_name: legacy decoration leaked" ;;
		esac
	done < "$file"
}

assert_php_log_file() {
	local subject=$1
	local grep_status php_log_line php_log_lines

	if php_log_lines=$(grep 'error_log' "$subject"); then
		while IFS= read -r php_log_line || [ -n "$php_log_line" ]; do
			case $php_log_line in
				*"error_log('[ajo]"*|*'error_log("[ajo]'*) ;;
				*) fail "unprefixed PHP log found: $subject" ;;
			esac
			case $php_log_line in
				*'$'*) fail "dynamic PHP log found: $subject" ;;
			esac
		done <<EOF
$php_log_lines
EOF
	else
		grep_status=$?
		[ "$grep_status" -eq 1 ] || fail "cannot inspect PHP logs: $subject"
	fi
}

case_root=$temp_root/case
fake_bin=$temp_root/bin
mkdir "$case_root" "$fake_bin"
cp "$build_subject" "$case_root/build.sh"
cp "$make_subject" "$case_root/make.sh"
mkdir "$case_root/test"
cp "$harness_subject" "$case_root/test/test.sh"
cp "$session_subject" "$case_root/test/session.sh"
cp "$baseline_subject" "$case_root/test/baseline.sh"
cp "$baseline_run_subject" "$case_root/test/baseline-run.sh"
cp "$readiness_subject" "$case_root/test/readiness.sh"
chmod +x "$case_root/build.sh" "$case_root/make.sh"
ln -s "$(command -v cat)" "$fake_bin/cat"
ln -s "$(command -v dirname)" "$fake_bin/dirname"

run_case build-help 0 env PATH="$fake_bin" "$case_root/build.sh" --help
assert_info_lines build-help "$stdout_file"
assert_empty build-help "$stderr_file"

invalid_provider=$(printf 'bad\nforged')
run_case build-invalid-provider 2 env PATH="$fake_bin" "$case_root/build.sh" "$invalid_provider"
assert_empty build-invalid-provider "$stdout_file"
assert_error_lines build-invalid-provider "$stderr_file"
if grep -Fq 'forged' "$stderr_file"; then
	fail 'build-invalid-provider: untrusted input leaked into diagnostics'
fi

run_case build-too-many-arguments 2 env PATH="$fake_bin" "$case_root/build.sh" one two
assert_empty build-too-many-arguments "$stdout_file"
assert_error_lines build-too-many-arguments "$stderr_file"

run_case make-missing-argument 2 "$case_root/make.sh"
assert_empty make-missing-argument "$stdout_file"
assert_error_lines make-missing-argument "$stderr_file"

run_case make-too-many-arguments 2 "$case_root/make.sh" one two three
assert_empty make-too-many-arguments "$stdout_file"
assert_error_lines make-too-many-arguments "$stderr_file"

run_case harness-help 0 env PATH="$fake_bin" "$case_root/test/test.sh" --help
assert_info_lines harness-help "$stdout_file"
assert_empty harness-help "$stderr_file"

run_case harness-status 0 env PATH="$fake_bin" "$case_root/test/test.sh" status
assert_info_lines harness-status "$stdout_file"
assert_warning_lines harness-status "$stderr_file"

run_case harness-missing-command 2 env PATH="$fake_bin" "$case_root/test/test.sh"
assert_empty harness-missing-command "$stdout_file"
assert_error_lines harness-missing-command "$stderr_file"

invalid_subcommand=$(printf 'bad\nforged')
run_case harness-invalid-command 2 env PATH="$fake_bin" "$case_root/test/test.sh" "$invalid_subcommand"
assert_empty harness-invalid-command "$stdout_file"
assert_error_lines harness-invalid-command "$stderr_file"
if grep -Fq 'forged' "$stderr_file"; then
	fail 'harness-invalid-command: untrusted input leaked into diagnostics'
fi

for command_name in check status; do
	run_case "harness-$command_name-arity" 2 env PATH="$fake_bin" "$case_root/test/test.sh" "$command_name" extra
	assert_empty "harness-$command_name-arity" "$stdout_file"
	assert_error_lines "harness-$command_name-arity" "$stderr_file"
done
for command_name in start test baseline; do
	run_case "harness-$command_name-missing-provider" 2 env PATH="$fake_bin" "$case_root/test/test.sh" "$command_name"
	assert_empty "harness-$command_name-missing-provider" "$stdout_file"
	assert_error_lines "harness-$command_name-missing-provider" "$stderr_file"
done

invalid_provider=$(printf 'bad\nforged')
run_case harness-invalid-provider 2 env PATH="$fake_bin" "$case_root/test/test.sh" start "$invalid_provider"
assert_empty harness-invalid-provider "$stdout_file"
assert_error_lines harness-invalid-provider "$stderr_file"
if grep -Fq 'forged' "$stderr_file"; then
	fail 'harness-invalid-provider: untrusted input leaked into diagnostics'
fi

run_case harness-start-arity 2 env PATH="$fake_bin" "$case_root/test/test.sh" start digitalocean extra
assert_empty harness-start-arity "$stdout_file"
assert_error_lines harness-start-arity "$stderr_file"

run_case harness-test-arity 2 env PATH="$fake_bin" "$case_root/test/test.sh" test digitalocean one two
assert_empty harness-test-arity "$stdout_file"
assert_error_lines harness-test-arity "$stderr_file"

run_case harness-test-option 2 env PATH="$fake_bin" "$case_root/test/test.sh" test digitalocean --unknown
assert_empty harness-test-option "$stdout_file"
assert_error_lines harness-test-option "$stderr_file"

run_case harness-baseline-arity 2 env PATH="$fake_bin" "$case_root/test/test.sh" baseline digitalocean image
assert_empty harness-baseline-arity "$stdout_file"
assert_error_lines harness-baseline-arity "$stderr_file"

run_case harness-baseline-provider 2 env PATH="$fake_bin" "$case_root/test/test.sh" baseline aws image output
assert_empty harness-baseline-provider "$stdout_file"
assert_error_lines harness-baseline-provider "$stderr_file"

run_case harness-baseline-option 2 env PATH="$fake_bin" "$case_root/test/test.sh" baseline digitalocean image output
assert_empty harness-baseline-option "$stdout_file"
assert_error_lines harness-baseline-option "$stderr_file"

run_case harness-help-arity 2 env PATH="$fake_bin" "$case_root/test/test.sh" help extra
assert_empty harness-help-arity "$stdout_file"
assert_error_lines harness-help-arity "$stderr_file"

launch_fake_bin=$temp_root/launch-fake-bin
launch_harness=$temp_root/harness-launch.sh
launch_pid_file=$temp_root/launch.pid
launch_qemu_arguments=$temp_root/launch-qemu-arguments
mkdir "$launch_fake_bin"
cat > "$launch_fake_bin/signal-child" <<'EOF'
#!/bin/sh
trap '' HUP INT TERM
case ${0##*/} in
	qemu-system-x86_64) printf '%s\n' "$@" > "$AJO_TEST_LAUNCH_QEMU_ARGUMENTS" ;;
esac
printf '%s\n' "$$" > "$AJO_TEST_LAUNCH_PID_FILE"
case $AJO_TEST_LAUNCH_SIGNAL in
	hup) kill -HUP "-$AJO_TEST_LAUNCH_GROUP" || exit ;;
	int) kill -INT "-$AJO_TEST_LAUNCH_GROUP" || exit ;;
	term) kill -TERM "-$AJO_TEST_LAUNCH_GROUP" || exit ;;
	*) exit 2 ;;
esac
trap - HUP INT TERM
exec sleep 30
EOF
chmod +x "$launch_fake_bin/signal-child"
ln -s signal-child "$launch_fake_bin/php"
ln -s signal-child "$launch_fake_bin/qemu-system-x86_64"
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	cat "$session_subject"
	awk '
		/^start_metadata_service\(\) \{/ { capture = 1 }
		capture && /^cmd_start\(\) \{/ { capture = 0 }
		/^start_vm\(\) \{/ { capture = 1 }
		capture && /^# Main command routing/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
prefix_stream() {
	prefix=$1
	while IFS= read -r line || [ -n "$line" ]; do
		printf '%s%s\n' "$prefix" "$line"
	done
}
log() {
	printf '%s\n' "$@" | prefix_stream '[ajo] '
}
warning() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [warning] ' >&2
}
error() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}
cleanup_test_run() {
	cleanup_status=$? test_cleanup_active=true
	trap - EXIT HUP INT TERM
	set +e
	stop_test_session_process "$QEMU_PID"
	qemu_cleanup_status=$?
	QEMU_PID=
	stop_test_session_process "$PHP_PID"
	php_cleanup_status=$?
	PHP_PID=
	if [ "$cleanup_status" -eq 0 ] && \
		{ [ "$qemu_cleanup_status" -ne 0 ] || [ "$php_cleanup_status" -ne 0 ]; }; then
		cleanup_status=1
	fi
	exit "$cleanup_status"
}
SCRIPT_DIR=$AJO_TEST_LAUNCH_SCRIPT_DIR
test_session_dir=$AJO_TEST_LAUNCH_SESSION_DIR
QEMU_PID=
PHP_PID=
pending_test_signal_status=
test_cleanup_active=false
test_lifecycle_critical=false
AJO_TEST_LAUNCH_GROUP=$$
export AJO_TEST_LAUNCH_GROUP
install_test_run_traps
case $AJO_TEST_LAUNCH_MODE in
	php) start_metadata_service digitalocean ;;
	qemu) start_vm "$AJO_TEST_LAUNCH_IMAGE" digitalocean true ;;
	*) exit 2 ;;
esac
exit 99
EOF
} > "$launch_harness"
chmod +x "$launch_harness"

launch_script_dir=$temp_root/launch-script
launch_session_dir=$temp_root/launch-session
mkdir -p "$launch_script_dir/metadata/digitalocean" "$launch_session_dir"
printf '%s\n' image > "$temp_root/launch-image.raw"
for launch_case in \
	php-hup:php:hup:129 \
	php-int:php:int:130 \
	php-term:php:term:143 \
	qemu-hup:qemu:hup:129 \
	qemu-int:qemu:int:130 \
	qemu-term:qemu:term:143; do
	launch_name=${launch_case%%:*}
	launch_values=${launch_case#*:}
	launch_mode=${launch_values%%:*}
	launch_values=${launch_values#*:}
	launch_signal=${launch_values%%:*}
	launch_expected=${launch_values#*:}
	rm -f -- "$launch_pid_file"
	run_case "harness-launch-$launch_name" "$launch_expected" \
		"$real_setsid" env \
		PATH="$launch_fake_bin:$PATH" \
		AJO_TEST_LAUNCH_IMAGE="$temp_root/launch-image.raw" \
		AJO_TEST_LAUNCH_MODE="$launch_mode" \
		AJO_TEST_LAUNCH_PID_FILE="$launch_pid_file" \
		AJO_TEST_LAUNCH_QEMU_ARGUMENTS="$launch_qemu_arguments" \
		AJO_TEST_LAUNCH_SCRIPT_DIR="$launch_script_dir" \
		AJO_TEST_LAUNCH_SESSION_DIR="$launch_session_dir" \
		AJO_TEST_LAUNCH_SIGNAL="$launch_signal" \
		"$launch_harness"
	[ -s "$launch_pid_file" ] || fail "harness-launch-$launch_name: child PID was not recorded"
	launch_pid=$(cat "$launch_pid_file")
	if kill -0 "$launch_pid" 2>/dev/null; then
		fail "harness-launch-$launch_name: launched child survived cleanup"
	fi
	case $launch_mode in
		php)
			assert_empty "harness-launch-$launch_name" "$stdout_file"
			assert_empty "harness-launch-$launch_name" "$stderr_file"
			;;
		qemu)
			assert_info_lines "harness-launch-$launch_name" "$stdout_file"
			if [ -s "$stderr_file" ]; then
				assert_warning_lines "harness-launch-$launch_name" "$stderr_file"
			fi
			;;
	esac
done

expected_qemu_netdev='user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:8080-:80,hostfwd=tcp:127.0.0.1:8888-:8888'
[ "$(awk -v expected="$expected_qemu_netdev" '$0 == expected { count++ } END { print count + 0 }' "$launch_qemu_arguments")" -eq 1 ] || \
	fail 'background QEMU launch did not bind every forward to IPv4 loopback'
if grep -Fq 'hostfwd=tcp::' "$launch_qemu_arguments"; then
	fail 'background QEMU launch retained an all-interface forward'
fi

qemu_launch_begin_count=$(awk '
	/^start_vm\(\) \{/ { capture = 1 }
	capture && /^# Main command routing/ { capture = 0 }
	capture && /begin_test_process_launch/ { count++ }
	END { print count + 0 }
' "$harness_subject")
qemu_launch_finish_count=$(awk '
	/^start_vm\(\) \{/ { capture = 1 }
	capture && /^# Main command routing/ { capture = 0 }
	capture && /finish_test_process_launch/ { count++ }
	END { print count + 0 }
' "$harness_subject")
[ "$qemu_launch_begin_count" -eq 2 ] && [ "$qemu_launch_finish_count" -eq 2 ] || \
	fail 'both QEMU launch paths must use the owned-process launch protocol'
# The source contract intentionally matches the unexpanded variable references.
# shellcheck disable=SC2016
expected_qemu_netdev_source='hostfwd=tcp:127.0.0.1:${ssh_port}-:22,hostfwd=tcp:127.0.0.1:${http_port}-:80,hostfwd=tcp:127.0.0.1:${container_port}-:8888'
qemu_loopback_netdev_count=$(awk -v expected="$expected_qemu_netdev_source" '
	/^start_vm\(\) \{/ { capture = 1 }
	capture && /^# Main command routing/ { capture = 0 }
	capture && index($0, "-netdev \"") && index($0, expected) { count++ }
	END { print count + 0 }
' "$harness_subject")
[ "$qemu_loopback_netdev_count" -eq 2 ] || \
	fail 'both QEMU launch paths must use the same IPv4 loopback forwards'

ssh_fake_bin=$temp_root/ssh-fake-bin
ssh_harness=$temp_root/harness-ssh.sh
ssh_arguments=$temp_root/ssh-arguments
mkdir "$ssh_fake_bin"
cat > "$ssh_fake_bin/busybox" <<'EOF'
#!/bin/sh
[ "$1" = timeout ] && [ "$2" = -s ] && [ "$3" = KILL ] || exit 64
shift 4
exec "$@"
EOF
cat > "$ssh_fake_bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$AJO_TEST_SSH_ARGUMENTS"
EOF
chmod +x "$ssh_fake_bin/busybox" "$ssh_fake_bin/ssh"
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	awk '
		/^run_ssh_command\(\) \{/ { capture = 1 }
		capture && /^verify_vm_configuration\(\) \{/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
test_ssh_private_key_file=$AJO_TEST_SSH_KEY
run_ssh_command 2244 true 9
EOF
} > "$ssh_harness"
chmod +x "$ssh_harness"
: > "$temp_root/test-key"
run_case harness-ssh-loopback 0 env \
	PATH="$ssh_fake_bin:$PATH" \
	AJO_TEST_SSH_ARGUMENTS="$ssh_arguments" \
	AJO_TEST_SSH_KEY="$temp_root/test-key" \
	"$ssh_harness"
grep -Fqx 'ajo@127.0.0.1' "$ssh_arguments" || \
	fail 'harness SSH command did not use the IPv4 QEMU loopback target'
if grep -Fqx 'ajo@localhost' "$ssh_arguments"; then
	fail 'harness SSH command retained ambiguous localhost routing'
fi
assert_empty harness-ssh-loopback "$stdout_file"
assert_empty harness-ssh-loopback "$stderr_file"

network_fake_bin=$temp_root/network-fake-bin
mkdir "$network_fake_bin"
cat > "$network_fake_bin/ip" <<'EOF'
#!/bin/sh
case $* in
	'addr show lo')
		if [ -f "$AJO_TEST_NETWORK_PRESENT" ]; then
			cat "$AJO_TEST_NETWORK_PRESENT"
		fi
		exit 0
		;;
	'addr add 169.254.169.254/32 dev lo')
		printf '%s\n' add >> "$AJO_TEST_NETWORK_LOG"
		if [ "$AJO_TEST_IP_ADD_MUTATES" = true ]; then
			printf '%s\n' '    inet 169.254.169.254/32 scope global lo' > \
				"$AJO_TEST_NETWORK_PRESENT"
		fi
		case ${AJO_TEST_NETWORK_SIGNAL:-} in
			hup) kill -HUP "-$AJO_TEST_NETWORK_GROUP" || exit ;;
			int) kill -INT "-$AJO_TEST_NETWORK_GROUP" || exit ;;
			term) kill -TERM "-$AJO_TEST_NETWORK_GROUP" || exit ;;
			'') ;;
			*) exit 98 ;;
		esac
		exit "$AJO_TEST_IP_ADD_STATUS"
		;;
	'addr del 169.254.169.254/32 dev lo')
		printf '%s\n' del >> "$AJO_TEST_NETWORK_LOG"
		if [ "${AJO_TEST_IP_DEL_MUTATES:-true}" = true ]; then
			rm -f -- "$AJO_TEST_NETWORK_PRESENT"
		fi
		exit "${AJO_TEST_IP_DEL_STATUS:-0}"
		;;
	*) exit 99 ;;
esac
EOF
chmod +x "$network_fake_bin/ip"
network_harness=$temp_root/harness-network.sh
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	printf '. %s\n' "\"\$AJO_TEST_SESSION_MODULE\""
	awk '
		/^capture_metadata_network_state\(\) \{/ { capture = 1 }
		capture && /^exit_on_final_test_cleanup_signal\(\) \{/ { capture = 0 }
		/^setup_metadata_network\(\) \{/ { capture = 1 }
		capture && /^start_metadata_service\(\) \{/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}
METADATA_ALIAS_CREATED=false
pending_test_signal_status=
test_cleanup_active=false
test_lifecycle_critical=false
if setup_metadata_network; then
	setup_status=0
else
	setup_status=$?
fi
printf 'after_setup\t%s\n' "$METADATA_ALIAS_CREATED" > "$AJO_TEST_NETWORK_STATE"
if remove_metadata_network; then
	cleanup_status=0
else
	cleanup_status=$?
fi
printf 'after_cleanup\t%s\n' "$METADATA_ALIAS_CREATED" >> "$AJO_TEST_NETWORK_STATE"
[ "$setup_status" -eq 0 ] || exit "$setup_status"
exit "$cleanup_status"
EOF
} > "$network_harness"
chmod +x "$network_harness"
network_log=$temp_root/network.log
network_state=$temp_root/network.state
network_present=$temp_root/network.present
: > "$network_log"
rm -f -- "$network_present"
run_case harness-network-add-failure 1 env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=17 \
	AJO_TEST_IP_ADD_MUTATES=false \
	"$network_harness"
[ "$(cat "$network_log")" = add ] || \
	fail 'harness-network-add-failure: cleanup touched an unowned metadata address'
[ "$(cat "$network_state")" = 'after_setup	false
after_cleanup	false' ] || \
	fail 'harness-network-add-failure: failed address creation retained ownership'
assert_empty harness-network-add-failure "$stdout_file"
assert_error_lines harness-network-add-failure "$stderr_file"

: > "$network_log"
rm -f -- "$network_present"
run_case harness-network-add-success 0 env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=0 \
	AJO_TEST_IP_ADD_MUTATES=true \
	"$network_harness"
[ "$(cat "$network_log")" = 'add
del' ] || fail 'harness-network-add-success: owned metadata address was not cleaned exactly once'
[ "$(cat "$network_state")" = 'after_setup	true
after_cleanup	false' ] || \
	fail 'harness-network-add-success: metadata address ownership lifecycle is incorrect'
assert_empty harness-network-add-success "$stdout_file"
assert_empty harness-network-add-success "$stderr_file"

: > "$network_log"
rm -f -- "$network_present"
run_case harness-network-add-failure-after-mutation 1 env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=17 \
	AJO_TEST_IP_ADD_MUTATES=true \
	"$network_harness"
[ "$(cat "$network_log")" = 'add
del' ] || fail 'harness-network-add-failure-after-mutation: owned address was not reconciled'
[ ! -e "$network_present" ] || \
	fail 'harness-network-add-failure-after-mutation: owned metadata address survived cleanup'
[ "$(cat "$network_state")" = "$(printf 'after_setup\ttrue\nafter_cleanup\tfalse')" ] || \
	fail 'harness-network-add-failure-after-mutation: ownership state was not reconciled'
assert_empty harness-network-add-failure-after-mutation "$stdout_file"
assert_error_lines harness-network-add-failure-after-mutation "$stderr_file"

: > "$network_log"
printf '%s\n' '    inet 169.254.169.254/32 scope global lo' > "$network_present"
run_case harness-network-preexisting 0 env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=0 \
	AJO_TEST_IP_ADD_MUTATES=true \
	"$network_harness"
[ ! -s "$network_log" ] || fail 'harness-network-preexisting: pre-existing address was mutated'
[ -f "$network_present" ] || fail 'harness-network-preexisting: pre-existing address was removed'
[ "$(cat "$network_state")" = "$(printf 'after_setup\tfalse\nafter_cleanup\tfalse')" ] || \
	fail 'harness-network-preexisting: pre-existing address was claimed'
assert_empty harness-network-preexisting "$stdout_file"
assert_empty harness-network-preexisting "$stderr_file"

: > "$network_log"
printf '%s\n' '    inet 169.254.169.2540/32 scope global lo' > "$network_present"
run_case harness-network-near-address 0 env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=0 \
	AJO_TEST_IP_ADD_MUTATES=true \
	"$network_harness"
[ "$(cat "$network_log")" = 'add
del' ] || fail 'harness-network-near-address: substring address was treated as exact'
[ ! -e "$network_present" ] || fail 'harness-network-near-address: owned address survived cleanup'
assert_empty harness-network-near-address "$stdout_file"
assert_empty harness-network-near-address "$stderr_file"

: > "$network_log"
rm -f -- "$network_present"
run_case harness-network-delete-nonzero-after-mutation 0 env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=0 \
	AJO_TEST_IP_ADD_MUTATES=true \
	AJO_TEST_IP_DEL_STATUS=18 \
	AJO_TEST_IP_DEL_MUTATES=true \
	"$network_harness"
[ "$(cat "$network_log")" = 'add
del' ] || fail 'harness-network-delete-nonzero-after-mutation: delete lifecycle was incomplete'
[ "$(cat "$network_state")" = "$(printf 'after_setup\ttrue\nafter_cleanup\tfalse')" ] || \
	fail 'harness-network-delete-nonzero-after-mutation: absent alias retained ownership'
[ ! -e "$network_present" ] || \
	fail 'harness-network-delete-nonzero-after-mutation: removed address still appears present'
assert_empty harness-network-delete-nonzero-after-mutation "$stdout_file"
assert_empty harness-network-delete-nonzero-after-mutation "$stderr_file"

network_signal_harness=$temp_root/harness-network-signal.sh
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	printf '. %s\n' "\"\$AJO_TEST_SESSION_MODULE\""
	awk '
		/^capture_metadata_network_state\(\) \{/ { capture = 1 }
		capture && /^exit_on_final_test_cleanup_signal\(\) \{/ { capture = 0 }
		/^setup_metadata_network\(\) \{/ { capture = 1 }
		capture && /^start_metadata_service\(\) \{/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}
cleanup_test_run() {
	cleanup_status=$? test_cleanup_active=true
	trap - EXIT HUP INT TERM
	set +e
	printf 'before_cleanup\t%s\n' "$METADATA_ALIAS_CREATED" > "$AJO_TEST_NETWORK_STATE"
	if ! remove_metadata_network; then
		[ "$cleanup_status" -ne 0 ] || cleanup_status=1
	fi
	printf 'after_cleanup\t%s\n' "$METADATA_ALIAS_CREATED" >> "$AJO_TEST_NETWORK_STATE"
	exit "$cleanup_status"
}
METADATA_ALIAS_CREATED=false
pending_test_signal_status=
test_cleanup_active=false
test_lifecycle_critical=false
AJO_TEST_NETWORK_GROUP=$$
export AJO_TEST_NETWORK_GROUP
install_test_run_traps
setup_metadata_network
exit 99
EOF
} > "$network_signal_harness"
chmod +x "$network_signal_harness"

for network_signal_case in hup:129 int:130 term:143; do
	network_signal_name=${network_signal_case%%:*}
	network_signal_status=${network_signal_case#*:}
	: > "$network_log"
	rm -f -- "$network_present"
	run_case "harness-network-signal-$network_signal_name" "$network_signal_status" \
		"$real_setsid" env \
		PATH="$network_fake_bin:$PATH" \
		AJO_TEST_SESSION_MODULE="$session_subject" \
		AJO_TEST_NETWORK_LOG="$network_log" \
		AJO_TEST_NETWORK_PRESENT="$network_present" \
		AJO_TEST_NETWORK_STATE="$network_state" \
		AJO_TEST_IP_ADD_STATUS=0 \
		AJO_TEST_IP_ADD_MUTATES=true \
		AJO_TEST_NETWORK_SIGNAL="$network_signal_name" \
		"$network_signal_harness"
	[ "$(cat "$network_log")" = 'add
del' ] || fail "harness-network-signal-$network_signal_name: owned address was not cleaned"
	[ "$(cat "$network_state")" = "$(printf 'before_cleanup\ttrue\nafter_cleanup\tfalse')" ] || \
		fail "harness-network-signal-$network_signal_name: ownership was not published before exit"
	[ ! -e "$network_present" ] || \
		fail "harness-network-signal-$network_signal_name: metadata address survived cleanup"
	assert_empty "harness-network-signal-$network_signal_name" "$stdout_file"
	assert_empty "harness-network-signal-$network_signal_name" "$stderr_file"
done

: > "$network_log"
rm -f -- "$network_present"
run_case harness-network-signal-operation-failure 1 \
	"$real_setsid" env \
	PATH="$network_fake_bin:$PATH" \
	AJO_TEST_SESSION_MODULE="$session_subject" \
	AJO_TEST_NETWORK_LOG="$network_log" \
	AJO_TEST_NETWORK_PRESENT="$network_present" \
	AJO_TEST_NETWORK_STATE="$network_state" \
	AJO_TEST_IP_ADD_STATUS=17 \
	AJO_TEST_IP_ADD_MUTATES=true \
	AJO_TEST_NETWORK_SIGNAL=term \
	"$network_signal_harness"
[ "$(cat "$network_log")" = 'add
del' ] || fail 'harness-network-signal-operation-failure: owned address was not cleaned'
[ "$(cat "$network_state")" = "$(printf 'before_cleanup\ttrue\nafter_cleanup\tfalse')" ] || \
	fail 'harness-network-signal-operation-failure: ownership was not reconciled'
[ ! -e "$network_present" ] || \
	fail 'harness-network-signal-operation-failure: metadata address survived cleanup'
assert_empty harness-network-signal-operation-failure "$stdout_file"
assert_error_lines harness-network-signal-operation-failure "$stderr_file"

prepare_fake_bin=$temp_root/prepare-fake-bin
mkdir "$prepare_fake_bin"
cat > "$prepare_fake_bin/qemu-img" <<'EOF'
#!/bin/sh
printf 'qemu-img %s\n' "$*" >> "$AJO_TEST_PREPARE_LOG"
prepare_output=
for prepare_argument do
	prepare_output=$prepare_argument
done
[ "${AJO_TEST_QEMU_CREATE_OUTPUT:-true}" = true ] || exit "${AJO_TEST_QEMU_STATUS:-0}"
printf '%s\n' partial > "$prepare_output"
exit "${AJO_TEST_QEMU_STATUS:-0}"
EOF
chmod +x "$prepare_fake_bin/qemu-img"
cat > "$prepare_fake_bin/bunzip2" <<'EOF'
#!/bin/sh
printf 'bunzip2 %s\n' "$*" >> "$AJO_TEST_PREPARE_LOG"
printf '%s\n' partial-qcow2
exit "${AJO_TEST_BUNZIP2_STATUS:-0}"
EOF
cat > "$prepare_fake_bin/tar" <<'EOF'
#!/bin/sh
printf 'tar %s\n' "$*" >> "$AJO_TEST_PREPARE_LOG"
printf '%s\n' partial-raw
exit "${AJO_TEST_TAR_STATUS:-0}"
EOF
cat > "$prepare_fake_bin/cp" <<'EOF'
#!/bin/sh
printf 'cp %s\n' "$*" >> "$AJO_TEST_PREPARE_LOG"
prepare_output=
for prepare_argument do
	prepare_output=$prepare_argument
done
printf '%s\n' partial-raw > "$prepare_output"
exit "${AJO_TEST_CP_STATUS:-0}"
EOF
cat > "$prepare_fake_bin/rm" <<'EOF'
#!/bin/sh
prepare_target=
for prepare_argument do
	prepare_target=$prepare_argument
done
printf 'rm %s\n' "$prepare_target" >> "$AJO_TEST_PREPARE_LOG"
case $prepare_target in
	*/temp-*.qcow2) prepare_rm_status=${AJO_TEST_RM_TEMP_STATUS:-0} ;;
	*) prepare_rm_status=${AJO_TEST_RM_OUTPUT_STATUS:-0} ;;
esac
[ "$prepare_rm_status" -eq 0 ] || exit "$prepare_rm_status"
exec "$AJO_TEST_REAL_RM" -f -- "$prepare_target"
EOF
chmod +x "$prepare_fake_bin/bunzip2" "$prepare_fake_bin/tar" \
	"$prepare_fake_bin/cp" "$prepare_fake_bin/rm"
prepare_harness=$temp_root/harness-prepare-image.sh
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	awk '
		/^prepare_image\(\) \{/ { capture = 1 }
		capture && /^test_metadata_service\(\) \{/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}
test_session_dir=$AJO_TEST_PREPARE_SESSION
if prepare_result=$(prepare_image "$AJO_TEST_PREPARE_SOURCE" digitalocean); then
	prepare_status=0
else
	prepare_status=$?
fi
printf '%s' "$prepare_result" > "$AJO_TEST_PREPARE_RESULT"
exit "$prepare_status"
EOF
} > "$prepare_harness"
chmod +x "$prepare_harness"
prepare_log=$temp_root/prepare.log
prepare_result=$temp_root/prepare.result
prepare_qcow2=$temp_root/source.qcow2
printf '%s\n' source > "$prepare_qcow2"
prepare_session=$temp_root/prepare-qcow2-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-qcow2-qemu-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_qcow2" \
	AJO_TEST_QEMU_STATUS=17 \
	"$prepare_harness"
[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-qcow2-qemu-failure: partial raw image survived'
assert_empty harness-prepare-qcow2-qemu-failure "$prepare_result"
assert_empty harness-prepare-qcow2-qemu-failure "$stdout_file"
assert_error_lines harness-prepare-qcow2-qemu-failure "$stderr_file"

prepare_bz2=$temp_root/source.qcow2.bz2
prepare_vhd=$temp_root/source.vhd
prepare_tar=$temp_root/source.raw.tar.gz
prepare_raw=$temp_root/source.raw
for prepare_source in "$prepare_bz2" "$prepare_vhd" "$prepare_tar" "$prepare_raw"; do
	printf '%s\n' source > "$prepare_source"
done

prepare_session=$temp_root/prepare-bz2-qemu-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-bz2-qemu-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_bz2" \
	AJO_TEST_QEMU_STATUS=17 \
	"$prepare_harness"
[ ! -e "$prepare_session/temp-digitalocean.qcow2" ] && \
	[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-bz2-qemu-failure: conversion residue survived'
assert_empty harness-prepare-bz2-qemu-failure "$prepare_result"
assert_empty harness-prepare-bz2-qemu-failure "$stdout_file"
assert_error_lines harness-prepare-bz2-qemu-failure "$stderr_file"

prepare_session=$temp_root/prepare-vhd-qemu-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-vhd-qemu-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_vhd" \
	AJO_TEST_QEMU_STATUS=17 \
	"$prepare_harness"
[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-vhd-qemu-failure: partial raw image survived'
assert_empty harness-prepare-vhd-qemu-failure "$prepare_result"
assert_empty harness-prepare-vhd-qemu-failure "$stdout_file"
assert_error_lines harness-prepare-vhd-qemu-failure "$stderr_file"

prepare_session=$temp_root/prepare-bunzip2-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-bunzip2-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_bz2" \
	AJO_TEST_BUNZIP2_STATUS=18 \
	"$prepare_harness"
if grep -Fq 'qemu-img ' "$prepare_log"; then
	fail 'harness-prepare-bunzip2-failure: conversion ran after decompression failed'
fi
[ ! -e "$prepare_session/temp-digitalocean.qcow2" ] && \
	[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-bunzip2-failure: decompression residue survived'
assert_empty harness-prepare-bunzip2-failure "$prepare_result"
assert_empty harness-prepare-bunzip2-failure "$stdout_file"
assert_error_lines harness-prepare-bunzip2-failure "$stderr_file"

prepare_session=$temp_root/prepare-tar-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-tar-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_tar" \
	AJO_TEST_TAR_STATUS=19 \
	"$prepare_harness"
[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-tar-failure: partial raw image survived'
assert_empty harness-prepare-tar-failure "$prepare_result"
assert_empty harness-prepare-tar-failure "$stdout_file"
assert_error_lines harness-prepare-tar-failure "$stderr_file"

prepare_session=$temp_root/prepare-copy-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-copy-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_raw" \
	AJO_TEST_CP_STATUS=20 \
	"$prepare_harness"
[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-copy-failure: partial raw image survived'
assert_empty harness-prepare-copy-failure "$prepare_result"
assert_empty harness-prepare-copy-failure "$stdout_file"
assert_error_lines harness-prepare-copy-failure "$stderr_file"

prepare_session=$temp_root/prepare-temp-cleanup-failure
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-temp-cleanup-failure 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_bz2" \
	AJO_TEST_RM_TEMP_STATUS=21 \
	"$prepare_harness"
[ -f "$prepare_session/temp-digitalocean.qcow2" ] || \
	fail 'harness-prepare-temp-cleanup-failure: failed cleanup lost its owned residue'
[ ! -e "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-temp-cleanup-failure: prepared raw survived failed cleanup'
assert_empty harness-prepare-temp-cleanup-failure "$prepare_result"
assert_empty harness-prepare-temp-cleanup-failure "$stdout_file"
assert_error_lines harness-prepare-temp-cleanup-failure "$stderr_file"

prepare_session=$temp_root/prepare-missing-output
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-missing-output 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_qcow2" \
	AJO_TEST_QEMU_CREATE_OUTPUT=false \
	"$prepare_harness"
assert_empty harness-prepare-missing-output "$prepare_result"
assert_empty harness-prepare-missing-output "$stdout_file"
assert_error_lines harness-prepare-missing-output "$stderr_file"

prepare_session=$temp_root/prepare-existing-output
mkdir "$prepare_session"
printf '%s\n' preserve > "$prepare_session/test-digitalocean.img"
: > "$prepare_log"
run_case harness-prepare-existing-output 1 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_raw" \
	"$prepare_harness"
[ "$(cat "$prepare_session/test-digitalocean.img")" = preserve ] || \
	fail 'harness-prepare-existing-output: pre-existing path was changed'
assert_empty harness-prepare-existing-output "$prepare_log"
assert_empty harness-prepare-existing-output "$prepare_result"
assert_empty harness-prepare-existing-output "$stdout_file"
assert_error_lines harness-prepare-existing-output "$stderr_file"

prepare_session=$temp_root/prepare-bz2-success
mkdir "$prepare_session"
: > "$prepare_log"
run_case harness-prepare-bz2-success 0 env \
	PATH="$prepare_fake_bin:$PATH" \
	AJO_TEST_REAL_RM="$real_rm" \
	AJO_TEST_PREPARE_LOG="$prepare_log" \
	AJO_TEST_PREPARE_RESULT="$prepare_result" \
	AJO_TEST_PREPARE_SESSION="$prepare_session" \
	AJO_TEST_PREPARE_SOURCE="$prepare_bz2" \
	"$prepare_harness"
[ -f "$prepare_session/test-digitalocean.img" ] && \
	[ ! -L "$prepare_session/test-digitalocean.img" ] && \
	[ ! -e "$prepare_session/temp-digitalocean.qcow2" ] || \
	fail 'harness-prepare-bz2-success: prepared raw lifecycle is invalid'
[ "$(cat "$prepare_result")" = "$prepare_session/test-digitalocean.img" ] || \
	fail 'harness-prepare-bz2-success: prepared raw path was not returned'
assert_empty harness-prepare-bz2-success "$stdout_file"
assert_empty harness-prepare-bz2-success "$stderr_file"

cleanup_harness=$temp_root/harness-cleanup.sh
cleanup_signal_helper=$temp_root/harness-cleanup-signal.sh
cleanup_entry_command=$(awk '
	/^cleanup_test_run\(\) \{/ {
		getline
		sub(/^[[:space:]]*/, "")
		print
		exit
	}
' "$harness_subject")
[ "$cleanup_entry_command" = 'test_status=$? test_cleanup_active=true' ] || \
	fail 'cleanup_test_run does not claim cleanup state in its first simple command'
cat > "$cleanup_signal_helper" <<'EOF'
#!/bin/sh
case $AJO_TEST_CLEANUP_SIGNAL_NAME in
	hup) kill -HUP "-$AJO_TEST_CLEANUP_SIGNAL_GROUP" || exit ;;
	int) kill -INT "-$AJO_TEST_CLEANUP_SIGNAL_GROUP" || exit ;;
	term) kill -TERM "-$AJO_TEST_CLEANUP_SIGNAL_GROUP" || exit ;;
	*) exit 2 ;;
esac
printf '%s\n' survived > "$AJO_TEST_CLEANUP_SIGNAL_MARKER"
exit "${AJO_TEST_CLEANUP_SIGNAL_HELPER_STATUS:-0}"
EOF
chmod +x "$cleanup_signal_helper"
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	cat "$session_subject"
	awk '
		/^exit_on_final_test_cleanup_signal\(\) \{/ { capture = 1 }
		capture && /^setup_metadata_network\(\) \{/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}
stop_test_session_process() {
	test_process_stop_result=fail
	printf 'stop:%s\n' "$1" >> "$AJO_TEST_CLEANUP_LOG"
	if [ "${AJO_TEST_CLEANUP_ENTRY_SIGNAL:-false}" = true ] && \
		[ "${AJO_TEST_CLEANUP_ENTRY_SIGNAL_DONE:-false}" = false ]; then
		AJO_TEST_CLEANUP_ENTRY_SIGNAL_DONE=true
		run_test_signal_isolated_command "$AJO_TEST_CLEANUP_SIGNAL_HELPER" || return 1
	fi
	test_process_stop_result=pass
}
remove_metadata_network() {
	printf '%s\n' network >> "$AJO_TEST_CLEANUP_LOG"
	if [ -n "${AJO_TEST_CLEANUP_SIGNAL_HELPER:-}" ] && \
		[ "${AJO_TEST_CLEANUP_ENTRY_SIGNAL:-false}" = false ]; then
		"$AJO_TEST_CLEANUP_SIGNAL_HELPER"
	fi
}
abandon_baseline_artifact() {
	printf '%s\n' artifact >> "$AJO_TEST_CLEANUP_LOG"
}
remove_baseline_build_receipt() {
	printf '%s\n' receipt >> "$AJO_TEST_CLEANUP_LOG"
}
cleanup_baseline_build_outputs() {
	printf '%s\n' outputs >> "$AJO_TEST_CLEANUP_LOG"
}
cleanup_baseline_source() {
	printf '%s\n' source >> "$AJO_TEST_CLEANUP_LOG"
}
remove_test_session() {
	printf '%s\n' session >> "$AJO_TEST_CLEANUP_LOG"
}
install_final_test_cleanup_signal_traps() {
	trap 'exit_on_final_test_cleanup_signal 129' HUP
	trap 'exit_on_final_test_cleanup_signal 130' INT
	trap 'exit_on_final_test_cleanup_signal 143' TERM
	case ${AJO_TEST_CLEANUP_FINAL_SIGNAL:-} in
		hup) kill -HUP "$$" ;;
		int) kill -INT "$$" ;;
		term) kill -TERM "$$" ;;
		'') ;;
		*) exit 98 ;;
	esac
}
fake_wait_count=0
if [ "${AJO_TEST_FAKE_WAIT_129_127:-false}" = true ]; then
	wait() {
		while ! grep -q '^session$' "$AJO_TEST_CLEANUP_LOG"; do
			sleep 0.01
		done
		fake_wait_count=$((fake_wait_count + 1))
		case $fake_wait_count in
			1)
				pending_test_signal_status=143
				return 129
				;;
			2) return 127 ;;
			*) return 98 ;;
		esac
	}
fi
if [ "${AJO_TEST_FAKE_WAIT_GENERATION_42_0:-false}" = true ]; then
	wait() {
		while ! grep -q '^session$' "$AJO_TEST_CLEANUP_LOG"; do
			sleep 0.01
		done
		fake_wait_count=$((fake_wait_count + 1))
		case $fake_wait_count in
			1)
				handle_test_signal 143
				handle_test_signal 129
				return 42
				;;
			2) return 0 ;;
			*) return 98 ;;
		esac
	}
fi
QEMU_PID=111
PHP_PID=222
pending_test_signal_status=
final_test_cleanup_status=0
test_cleanup_active=false
test_lifecycle_critical=false
AJO_TEST_CLEANUP_SIGNAL_GROUP=$$
export AJO_TEST_CLEANUP_SIGNAL_GROUP
install_test_run_traps
exit "$AJO_TEST_CLEANUP_INITIAL_STATUS"
EOF
} > "$cleanup_harness"
chmod +x "$cleanup_harness"
expected_cleanup_log='stop:111
stop:222
network
artifact
receipt
outputs
source
session'
cleanup_log=$temp_root/harness-cleanup.log
cleanup_signal_marker=$temp_root/harness-cleanup-signal-marker
for cleanup_case in \
	failure:term:42:42 \
	success-hup:hup:0:129 \
	success-int:int:0:130 \
	success-term:term:0:143; do
	cleanup_name=${cleanup_case%%:*}
	cleanup_values=${cleanup_case#*:}
	cleanup_signal_name=${cleanup_values%%:*}
	cleanup_values=${cleanup_values#*:}
	cleanup_initial_status=${cleanup_values%%:*}
	cleanup_expected_status=${cleanup_values#*:}
	: > "$cleanup_log"
	rm -f "$cleanup_signal_marker"
	run_case "harness-cleanup-$cleanup_name" "$cleanup_expected_status" \
		"$real_setsid" env \
		AJO_TEST_CLEANUP_INITIAL_STATUS="$cleanup_initial_status" \
		AJO_TEST_CLEANUP_LOG="$cleanup_log" \
		AJO_TEST_CLEANUP_SIGNAL_HELPER="$cleanup_signal_helper" \
		AJO_TEST_CLEANUP_SIGNAL_MARKER="$cleanup_signal_marker" \
		AJO_TEST_CLEANUP_SIGNAL_NAME="$cleanup_signal_name" \
		"$cleanup_harness"
	[ "$(cat "$cleanup_log")" = "$expected_cleanup_log" ] || \
		fail "harness-cleanup-$cleanup_name: signal skipped owned cleanup"
	[ "$(cat "$cleanup_signal_marker")" = survived ] || \
		fail "harness-cleanup-$cleanup_name: cleanup child did not ignore process-group TERM"
	assert_empty "harness-cleanup-$cleanup_name" "$stdout_file"
	assert_empty "harness-cleanup-$cleanup_name" "$stderr_file"
done

for cleanup_wait_case in success:0:1 failure:42:42; do
	cleanup_wait_name=${cleanup_wait_case%%:*}
	cleanup_wait_values=${cleanup_wait_case#*:}
	cleanup_wait_initial=${cleanup_wait_values%%:*}
	cleanup_wait_expected=${cleanup_wait_values#*:}
	: > "$cleanup_log"
	run_case "harness-cleanup-wait-129-127-$cleanup_wait_name" \
		"$cleanup_wait_expected" "$real_setsid" env \
		AJO_TEST_CLEANUP_INITIAL_STATUS="$cleanup_wait_initial" \
		AJO_TEST_CLEANUP_LOG="$cleanup_log" \
		AJO_TEST_FAKE_WAIT_129_127=true \
		"$cleanup_harness"
	[ "$(cat "$cleanup_log")" = "$expected_cleanup_log" ] || \
		fail "harness-cleanup-wait-129-127-$cleanup_wait_name: cleanup worker was relaunched"
	assert_empty "harness-cleanup-wait-129-127-$cleanup_wait_name" "$stdout_file"
	assert_error_lines "harness-cleanup-wait-129-127-$cleanup_wait_name" "$stderr_file"
done

for cleanup_generation_case in success:0:143 failure:42:42; do
	cleanup_generation_name=${cleanup_generation_case%%:*}
	cleanup_generation_values=${cleanup_generation_case#*:}
	cleanup_generation_initial=${cleanup_generation_values%%:*}
	cleanup_generation_expected=${cleanup_generation_values#*:}
	: > "$cleanup_log"
	run_case "harness-cleanup-wait-generation-$cleanup_generation_name" \
		"$cleanup_generation_expected" "$real_setsid" env \
		AJO_TEST_CLEANUP_INITIAL_STATUS="$cleanup_generation_initial" \
		AJO_TEST_CLEANUP_LOG="$cleanup_log" \
		AJO_TEST_FAKE_WAIT_GENERATION_42_0=true \
		"$cleanup_harness"
	[ "$(cat "$cleanup_log")" = "$expected_cleanup_log" ] || \
		fail "harness-cleanup-wait-generation-$cleanup_generation_name: cleanup worker was relaunched"
	assert_empty "harness-cleanup-wait-generation-$cleanup_generation_name" "$stdout_file"
	assert_empty "harness-cleanup-wait-generation-$cleanup_generation_name" "$stderr_file"
done

for cleanup_entry_case in hup:129 int:130 term:143 failure-term:42; do
	cleanup_entry_name=${cleanup_entry_case%%:*}
	cleanup_entry_expected=${cleanup_entry_case#*:}
	cleanup_entry_signal=${cleanup_entry_name#failure-}
	case $cleanup_entry_name in
		failure-*) cleanup_entry_initial=42 ;;
		*) cleanup_entry_initial=0 ;;
	esac
	: > "$cleanup_log"
	rm -f "$cleanup_signal_marker"
	run_case "harness-cleanup-entry-$cleanup_entry_name" "$cleanup_entry_expected" \
		"$real_setsid" env \
		AJO_TEST_CLEANUP_INITIAL_STATUS="$cleanup_entry_initial" \
		AJO_TEST_CLEANUP_LOG="$cleanup_log" \
		AJO_TEST_CLEANUP_SIGNAL_HELPER="$cleanup_signal_helper" \
		AJO_TEST_CLEANUP_SIGNAL_MARKER="$cleanup_signal_marker" \
		AJO_TEST_CLEANUP_SIGNAL_NAME="$cleanup_entry_signal" \
		AJO_TEST_CLEANUP_ENTRY_SIGNAL=true \
		"$cleanup_harness"
	[ "$(cat "$cleanup_log")" = "$expected_cleanup_log" ] || \
		fail "harness-cleanup-entry-$cleanup_entry_name: signal skipped owned cleanup"
	[ "$(cat "$cleanup_signal_marker")" = survived ] || \
		fail "harness-cleanup-entry-$cleanup_entry_name: signal worker did not survive"
	assert_empty "harness-cleanup-entry-$cleanup_entry_name" "$stdout_file"
	assert_empty "harness-cleanup-entry-$cleanup_entry_name" "$stderr_file"
done

: > "$cleanup_log"
rm -f "$cleanup_signal_marker"
run_case harness-cleanup-entry-operation-failure-term 1 \
	"$real_setsid" env \
	AJO_TEST_CLEANUP_INITIAL_STATUS=0 \
	AJO_TEST_CLEANUP_LOG="$cleanup_log" \
	AJO_TEST_CLEANUP_SIGNAL_HELPER="$cleanup_signal_helper" \
	AJO_TEST_CLEANUP_SIGNAL_HELPER_STATUS=17 \
	AJO_TEST_CLEANUP_SIGNAL_MARKER="$cleanup_signal_marker" \
	AJO_TEST_CLEANUP_SIGNAL_NAME=term \
	AJO_TEST_CLEANUP_ENTRY_SIGNAL=true \
	"$cleanup_harness"
[ "$(cat "$cleanup_log")" = "$expected_cleanup_log" ] || \
	fail 'harness-cleanup-entry-operation-failure-term: failure skipped owned cleanup'
[ "$(cat "$cleanup_signal_marker")" = survived ] || \
	fail 'harness-cleanup-entry-operation-failure-term: failing signal worker did not survive'
assert_empty harness-cleanup-entry-operation-failure-term "$stdout_file"
assert_error_lines harness-cleanup-entry-operation-failure-term "$stderr_file"

for cleanup_transition_signal in hup:129 int:130 term:143; do
	cleanup_transition_name=${cleanup_transition_signal%%:*}
	cleanup_transition_status=${cleanup_transition_signal#*:}
	for cleanup_transition_result in success:0:"$cleanup_transition_status" failure:42:42; do
		cleanup_transition_result_name=${cleanup_transition_result%%:*}
		cleanup_transition_values=${cleanup_transition_result#*:}
		cleanup_transition_initial=${cleanup_transition_values%%:*}
		cleanup_transition_expected=${cleanup_transition_values#*:}
		: > "$cleanup_log"
		run_case "harness-cleanup-final-transition-$cleanup_transition_name-$cleanup_transition_result_name" \
			"$cleanup_transition_expected" "$real_setsid" env \
			AJO_TEST_CLEANUP_INITIAL_STATUS="$cleanup_transition_initial" \
			AJO_TEST_CLEANUP_LOG="$cleanup_log" \
			AJO_TEST_CLEANUP_FINAL_SIGNAL="$cleanup_transition_name" \
			"$cleanup_harness"
		[ "$(cat "$cleanup_log")" = "$expected_cleanup_log" ] || \
			fail "harness-cleanup-final-transition-$cleanup_transition_name-$cleanup_transition_result_name: signal interrupted owned cleanup"
		assert_empty \
			"harness-cleanup-final-transition-$cleanup_transition_name-$cleanup_transition_result_name" \
			"$stdout_file"
		assert_empty \
			"harness-cleanup-final-transition-$cleanup_transition_name-$cleanup_transition_result_name" \
			"$stderr_file"
	done
done

final_signal_harness=$temp_root/harness-final-signal.sh
{
	printf '%s\n' '#!/bin/sh' 'set -eu'
	cat "$session_subject"
	awk '
		/^exit_on_final_test_cleanup_signal\(\) \{/ { capture = 1 }
		capture && /^setup_metadata_network\(\) \{/ { capture = 0 }
		capture { print }
	' "$harness_subject"
	cat <<'EOF'
pending_test_signal_status=
final_test_cleanup_status=$AJO_TEST_FINAL_INITIAL_STATUS
install_final_test_cleanup_signal_traps
case $AJO_TEST_FINAL_SIGNAL in
	hup) kill -HUP "$$" ;;
	int) kill -INT "$$" ;;
	term) kill -TERM "$$" ;;
	*) exit 2 ;;
esac
exit 99
EOF
} > "$final_signal_harness"
chmod +x "$final_signal_harness"
for final_signal_case in \
	success-hup:hup:0:129 \
	success-int:int:0:130 \
	success-term:term:0:143 \
	failure-hup:hup:42:42 \
	failure-int:int:42:42 \
	failure-term:term:42:42; do
	final_signal_name=${final_signal_case%%:*}
	final_signal_values=${final_signal_case#*:}
	final_signal_kind=${final_signal_values%%:*}
	final_signal_values=${final_signal_values#*:}
	final_signal_initial_status=${final_signal_values%%:*}
	final_signal_expected_status=${final_signal_values#*:}
	run_case "harness-final-signal-$final_signal_name" \
		"$final_signal_expected_status" env \
		AJO_TEST_FINAL_INITIAL_STATUS="$final_signal_initial_status" \
		AJO_TEST_FINAL_SIGNAL="$final_signal_kind" \
		"$final_signal_harness"
	assert_empty "harness-final-signal-$final_signal_name" "$stdout_file"
	assert_empty "harness-final-signal-$final_signal_name" "$stderr_file"
done

php_log_fixture=$temp_root/php-log.php
printf '%s\n' "<?php error_log('[ajo] fixed message');" > "$php_log_fixture"
assert_php_log_file "$php_log_fixture"
printf '%s\n' '<?php error_log("[provider] request");' > "$php_log_fixture"
if (assert_php_log_file "$php_log_fixture" >/dev/null 2>&1); then
	fail 'unprefixed PHP log was accepted'
fi
dollar='$'
printf '%s' '<?php error_log("[ajo] request: ' > "$php_log_fixture"
printf '%s' "$dollar" >> "$php_log_fixture"
printf '%s\n' 'path");' >> "$php_log_fixture"
if (assert_php_log_file "$php_log_fixture" >/dev/null 2>&1); then
	fail 'dynamic PHP log was accepted'
fi

for subject in "$gate_subject" "$build_subject" "$make_subject" "$common_subject" "$digitalocean_subject" "$harness_subject" "$session_subject" "$baseline_subject" "$baseline_run_subject" "$readiness_subject" "$guest_baseline_subject"; do
	if grep -Fq '==>' "$subject"; then
		fail "legacy build marker found: $subject"
	fi
done
for subject in "$gate_subject" "$build_subject" "$make_subject" "$common_subject" "$harness_subject" "$session_subject" "$baseline_subject" "$baseline_run_subject" "$readiness_subject" "$guest_baseline_subject"; do
	if grep -Eq 'ERROR:|WARN:|Warning:|\\033' "$subject"; then
		fail "legacy severity or ANSI decoration found: $subject"
	fi
done

printf '%s\n' "$php_log_subjects" | while IFS= read -r subject; do
	[ -n "$subject" ] || continue
	assert_php_log_file "$subject"
done

log 'host logging contract tests passed'
