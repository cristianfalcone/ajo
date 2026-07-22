#!/bin/sh
set -eu

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
session_module=$repo_root/test/session.sh
metadata_key_helper=$repo_root/test/metadata/ssh-key.php

log() {
	printf '[ajo] %s\n' "$*"
}

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

[ -f "$session_module" ] || fail 'test/session.sh is missing'
[ -f "$metadata_key_helper" ] || fail 'test metadata SSH key helper is missing'

for required_command in awk kill setsid ssh-keygen stat; do
	command -v "$required_command" >/dev/null 2>&1 || \
		fail "required command not found: $required_command"
done
real_ssh_keygen=$(command -v ssh-keygen)

test_root=$(mktemp -d /tmp/ajo-server-session-test.XXXXXX)
case $test_root in
	/tmp/ajo-server-session-test.*) ;;
	*) fail "unexpected test directory: $test_root" ;;
esac
output=$test_root/output
sentinel=$test_root/sentinel
sibling_pid=
replacement_session_dir=
mode_session_dir=
signal_session_dir=
owned_pid=
printf '%s\n' keep > "$sentinel"

cleanup_test_run() {
	status=$?
	cleanup_failed=false
	trap - EXIT HUP INT TERM
	set +e
	if [ -n "$sibling_pid" ] && command kill -0 "$sibling_pid" 2>/dev/null; then
		command kill "$sibling_pid" 2>/dev/null || cleanup_failed=true
		command wait "$sibling_pid" 2>/dev/null || true
	fi
	if [ -n "$owned_pid" ] && command kill -0 "$owned_pid" 2>/dev/null; then
		command kill "$owned_pid" 2>/dev/null || cleanup_failed=true
		command wait "$owned_pid" 2>/dev/null || true
	fi
	if command -v remove_test_session >/dev/null 2>&1; then
		remove_test_session || cleanup_failed=true
	fi
	if [ -n "$replacement_session_dir" ]; then
		case $replacement_session_dir in
			/tmp/ajo-server-test.*)
				rm -rf -- "$replacement_session_dir" || cleanup_failed=true
				;;
		esac
	fi
	if [ -n "$mode_session_dir" ]; then
		case $mode_session_dir in
			/tmp/ajo-server-test.*)
				rm -rf -- "$mode_session_dir" || cleanup_failed=true
				;;
		esac
	fi
	if [ -n "$signal_session_dir" ]; then
		case $signal_session_dir in
			/tmp/ajo-server-test.*)
				rm -rf -- "$signal_session_dir" || cleanup_failed=true
				;;
		esac
	fi
	case $test_root in
		/tmp/ajo-server-session-test.*) rm -rf -- "$test_root" || cleanup_failed=true ;;
	esac
	if $cleanup_failed; then
		status=1
	fi
	exit "$status"
}

# The module path is resolved from this checkout at runtime.
test_session_dir=
test_ssh_private_key_file=
# shellcheck disable=SC1090,SC1091
. "$session_module"

AJO_TEST_SSH_PUBLIC_KEY=inherited-value-must-be-replaced
export AJO_TEST_SSH_PUBLIC_KEY
start_test_session

[ -d "$test_session_dir" ] || fail 'session directory was not created'
[ "$(stat -c '%a' "$test_session_dir")" = 700 ] || fail 'session directory mode is not 0700'
[ -f "$test_ssh_private_key_file" ] || fail 'private key was not created'
[ "$(stat -c '%a' "$test_ssh_private_key_file")" = 600 ] || fail 'private key mode is not 0600'
case $AJO_TEST_SSH_PUBLIC_KEY in
	'ssh-ed25519 '*) ;;
	*) fail 'generated public key is not Ed25519' ;;
esac
public_key_material=${AJO_TEST_SSH_PUBLIC_KEY#ssh-ed25519 }
case $public_key_material in
	''|*' '*) fail 'generated public key is not canonical two-field OpenSSH data' ;;
esac
[ "$AJO_TEST_SSH_PUBLIC_KEY" != inherited-value-must-be-replaced ] || \
	fail 'inherited public key was not replaced'

derived_public_key=$(ssh-keygen -y -f "$test_ssh_private_key_file")
derived_key_material=${derived_public_key#ssh-ed25519 }
derived_key_material=${derived_key_material%% *}
[ "ssh-ed25519 $derived_key_material" = "$AJO_TEST_SSH_PUBLIC_KEY" ] || \
	fail 'public and private test keys do not match'
first_fingerprint=$(printf '%s\n' "$AJO_TEST_SSH_PUBLIC_KEY" | ssh-keygen -lf - | awk '{print $2}')

first_session_dir=$test_session_dir
first_private_key_file=$test_ssh_private_key_file
remove_test_session
[ ! -e "$first_session_dir" ] || fail 'session directory survived cleanup'
[ ! -e "$first_private_key_file" ] || fail 'private key survived cleanup'
[ -f "$sentinel" ] || fail 'cleanup removed a sibling file'

fake_bin=$test_root/fake-bin
failed_session_record=$test_root/failed-session
mkdir "$fake_bin"
cat > "$fake_bin/ssh-keygen" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
	if [ "$1" = -f ]; then
		shift
		printf '%s\n' "$1" > "$AJO_TEST_FAILED_SESSION_RECORD"
		break
	fi
	shift
done
exit 42
EOF
chmod +x "$fake_bin/ssh-keygen"
original_path=$PATH
AJO_TEST_FAILED_SESSION_RECORD=$failed_session_record
export AJO_TEST_FAILED_SESSION_RECORD
PATH=$fake_bin:$PATH
export PATH
if start_test_session; then
	fail 'failed ssh-keygen unexpectedly created a session'
fi
PATH=$original_path
export PATH
unset AJO_TEST_FAILED_SESSION_RECORD
failed_session_dir=$(cat "$failed_session_record")
[ ! -e "$failed_session_dir" ] || fail 'failed key generation left its session directory'
[ -z "${test_session_dir:-}" ] || fail 'failed key generation left active session state'

cat > "$fake_bin/ssh-keygen" <<EOF
#!/bin/sh
record_next=false
for argument in "\$@"; do
	if [ "\$record_next" = true ]; then
		printf '%s\n' "\$argument" > "\$AJO_TEST_FAILED_SESSION_RECORD"
		record_next=false
	fi
	[ "\$argument" = -f ] && record_next=true
	if [ "\$argument" = -y ]; then
		case \$AJO_TEST_DERIVATION_MODE in
			failure) exit 43 ;;
			wrong-type) printf '%s\n' 'ssh-rsa AAAA' ; exit 0 ;;
			invalid-data) printf '%s\n' 'ssh-ed25519 invalid! comment' ; exit 0 ;;
		esac
	fi
done
exec "$real_ssh_keygen" "\$@"
EOF
chmod +x "$fake_bin/ssh-keygen"

expect_derivation_failure() {
	failure_mode=$1
	: > "$failed_session_record"
	AJO_TEST_DERIVATION_MODE=$failure_mode
	export AJO_TEST_DERIVATION_MODE
	AJO_TEST_FAILED_SESSION_RECORD=$failed_session_record
	export AJO_TEST_FAILED_SESSION_RECORD
	PATH=$fake_bin:$original_path
	export PATH
	if start_test_session; then
		fail "$failure_mode: invalid public-key derivation unexpectedly created a session"
	fi
	PATH=$original_path
	export PATH
	unset AJO_TEST_DERIVATION_MODE AJO_TEST_FAILED_SESSION_RECORD
	[ -s "$failed_session_record" ] ||
		fail "$failure_mode: failed public-key derivation did not record its session"
	failed_session_dir=$(cat "$failed_session_record")
	[ ! -e "$failed_session_dir" ] ||
		fail "$failure_mode: failed public-key derivation left its session directory"
	[ -z "${test_session_dir:-}" ] ||
		fail "$failure_mode: failed public-key derivation left active session state"
	[ -z "${test_ssh_private_key_file:-}" ] ||
		fail "$failure_mode: failed public-key derivation left a private-key path"
	[ -z "${AJO_TEST_SSH_PUBLIC_KEY:-}" ] ||
		fail "$failure_mode: failed public-key derivation left exported public data"
}

expect_derivation_failure failure
expect_derivation_failure wrong-type
expect_derivation_failure invalid-data

start_test_session
second_fingerprint=$(printf '%s\n' "$AJO_TEST_SSH_PUBLIC_KEY" | ssh-keygen -lf - | awk '{print $2}')
[ "$first_fingerprint" != "$second_fingerprint" ] || fail 'two sessions reused the same SSH identity'
second_session_dir=$test_session_dir
remove_test_session
[ ! -e "$second_session_dir" ] || fail 'second session survived explicit cleanup'

start_test_session
replacement_session_dir=$test_session_dir
preserved_session_dir=$test_root/replaced-session-original
mv -- "$replacement_session_dir" "$preserved_session_dir"
mkdir -m 0700 -- "$replacement_session_dir"
printf '%s\n' keep > "$replacement_session_dir/sentinel"
if remove_test_session; then
	fail 'cleanup removed a replacement at the owned session path'
fi
[ -f "$replacement_session_dir/sentinel" ] || \
	fail 'cleanup changed the replacement at the owned session path'
[ -f "$preserved_session_dir/id_ed25519" ] || \
	fail 'session replacement test lost the originally owned directory'
unset test_session_dir test_session_dir_identity
rm -rf -- "$replacement_session_dir"
replacement_session_dir=

mode_fake_bin=$test_root/mode-fake-bin
mkdir "$mode_fake_bin"
mode_session_dir=/tmp/ajo-server-test.mode-${test_root##*.}
cat > "$mode_fake_bin/mktemp" <<'EOF'
#!/bin/sh
mkdir -m 0755 -- "$AJO_TEST_MODE_SESSION_DIR" || exit
printf '%s\n' "$AJO_TEST_MODE_SESSION_DIR"
EOF
chmod +x "$mode_fake_bin/mktemp"
if PATH="$mode_fake_bin:$original_path" \
	AJO_TEST_MODE_SESSION_DIR="$mode_session_dir" \
	start_test_session; then
	fail 'session creation accepted a directory without mode 0700'
fi
[ -d "$mode_session_dir" ] || \
	fail 'unsafe-mode session creation removed a directory it did not own'
[ "$(stat -c '%a' "$mode_session_dir")" = 755 ] || \
	fail 'unsafe-mode session creation changed the returned directory'
unset test_session_dir test_session_dir_identity
rm -rf -- "$mode_session_dir"
mode_session_dir=

if read_test_process_identity "$$" >/dev/null 2>&1; then
	fail 'process ownership accepted a PID that is not a direct child'
fi

begin_test_process_launch
sleep 30 &
owned_pid=$!
finish_test_process_launch "$owned_pid"
sleep 30 &
sibling_pid=$!
if stop_test_session_process "$sibling_pid"; then
	fail 'process cleanup stopped a PID without captured ownership'
fi
kill -0 "$sibling_pid" 2>/dev/null || \
	fail 'process cleanup signaled a PID without captured ownership'
stop_test_session_process "$owned_pid"
if kill -0 "$owned_pid" 2>/dev/null; then
	fail 'owned child survived process cleanup'
fi
owned_pid=
kill -0 "$sibling_pid" 2>/dev/null || fail 'process cleanup stopped a sibling child'
kill "$sibling_pid"
wait "$sibling_pid" 2>/dev/null || true
sibling_pid=

begin_test_process_launch
sleep 30 &
owned_pid=$!
finish_test_process_launch "$owned_pid"
# Invoked indirectly by stop_test_session_process from the sourced module.
# shellcheck disable=SC2329
kill() {
	case $1 in
		-0) command kill "$@" ;;
		*) return 0 ;;
	esac
}
# Invoked indirectly by stop_test_session_process from the sourced module.
# shellcheck disable=SC2329
wait() { return 0; }
test_process_stop_result=unexpected
if stop_test_session_process "$owned_pid"; then
	fail 'process cleanup accepted a process that remained after KILL'
fi
[ "$test_process_stop_result" = fail ] || \
	fail 'process cleanup published success before process disappearance'
command kill -0 "$owned_pid" 2>/dev/null || \
	fail 'post-KILL guard fixture did not leave its owned child alive'
unset -f kill wait
stop_test_session_process "$owned_pid"
owned_pid=

probe=$test_root/session-probe.sh
cat > "$probe" <<'EOF'
#!/bin/sh
set -eu

session_module=$1
session_path_file=$2
mode=$3

cleanup_test_run() {
	status=$?
	trap - EXIT HUP INT TERM
	set +e
	remove_test_session
	exit "$status"
}

# shellcheck disable=SC1090,SC1091
. "$session_module"
start_test_session
printf '%s\n' "$test_session_dir" > "$session_path_file"

case $mode in
	exit) exit 23 ;;
	wait) while :; do sleep 1; done ;;
	*) exit 2 ;;
esac
EOF
chmod +x "$probe"

exit_session_path=$test_root/exit-session
if ash "$probe" "$session_module" "$exit_session_path" exit; then
	fail 'exit cleanup probe unexpectedly succeeded'
else
	probe_status=$?
fi
[ "$probe_status" -eq 23 ] || fail "exit cleanup changed status to $probe_status"
removed_session=$(cat "$exit_session_path")
[ ! -e "$removed_session" ] || fail 'EXIT left a test session directory'

term_session_path=$test_root/term-session
ash "$probe" "$session_module" "$term_session_path" wait &
probe_pid=$!
wait_count=0
while [ ! -s "$term_session_path" ]; do
	kill -0 "$probe_pid" 2>/dev/null || fail 'TERM cleanup probe exited before readiness'
	wait_count=$((wait_count + 1))
	[ "$wait_count" -lt 50 ] || fail 'TERM cleanup probe did not become ready'
	sleep 0.1
done
kill -TERM "$probe_pid"
if wait "$probe_pid"; then
	fail 'TERM cleanup probe unexpectedly succeeded'
else
	probe_status=$?
fi
[ "$probe_status" -eq 143 ] || fail "TERM cleanup changed status to $probe_status"
removed_session=$(cat "$term_session_path")
[ ! -e "$removed_session" ] || fail 'TERM left a test session directory'

signal_fake_bin=$test_root/signal-fake-bin
signal_probe=$test_root/session-signal-probe.sh
signal_namespace=${test_root##*.}
mkdir "$signal_fake_bin"
cat > "$signal_fake_bin/mktemp" <<'EOF'
#!/bin/sh
mkdir -m 0700 -- "$AJO_TEST_SIGNAL_SESSION_DIR" || exit
printf '%s\n' "$AJO_TEST_SIGNAL_SESSION_DIR" > "$AJO_TEST_SIGNAL_PATH_RECORD" || exit
case $AJO_TEST_SIGNAL_NAME in
	hup) kill -HUP "-$AJO_TEST_SIGNAL_GROUP" || exit ;;
	int) kill -INT "-$AJO_TEST_SIGNAL_GROUP" || exit ;;
	term) kill -TERM "-$AJO_TEST_SIGNAL_GROUP" || exit ;;
	*) exit 2 ;;
esac
printf '%s\n' "$AJO_TEST_SIGNAL_SESSION_DIR"
exit "${AJO_TEST_SIGNAL_MKTEMP_STATUS:-0}"
EOF
chmod +x "$signal_fake_bin/mktemp"
cat > "$signal_probe" <<'EOF'
#!/bin/sh
set -eu

session_module=$1

cleanup_test_run() {
	cleanup_status=$? test_cleanup_active=true
	trap - EXIT HUP INT TERM
	set +e
	remove_test_session || {
		[ "$cleanup_status" -ne 0 ] || cleanup_status=1
	}
	exit "$cleanup_status"
}

# shellcheck disable=SC1090,SC1091
. "$session_module"
AJO_TEST_SIGNAL_GROUP=$$
export AJO_TEST_SIGNAL_GROUP
start_test_session
exit 99
EOF
chmod +x "$signal_probe"

real_setsid=$(command -v setsid)
for signal_case in hup:129 int:130 term:143; do
	signal_name=${signal_case%%:*}
	expected_status=${signal_case#*:}
	signal_session_dir=/tmp/ajo-server-test.signal-$signal_name-$signal_namespace
	signal_path_record=$test_root/signal-session-path-$signal_name
	[ ! -e "$signal_session_dir" ] || \
		fail "$signal_name signal test collided with an existing unique session path"
	if PATH="$signal_fake_bin:$original_path" \
		AJO_TEST_SIGNAL_NAME="$signal_name" \
		AJO_TEST_SIGNAL_SESSION_DIR="$signal_session_dir" \
		AJO_TEST_SIGNAL_PATH_RECORD="$signal_path_record" \
		"$real_setsid" "$signal_probe" "$session_module"; then
		fail "$signal_name during session creation unexpectedly succeeded"
	else
		probe_status=$?
	fi
	[ "$probe_status" -eq "$expected_status" ] || \
		fail "$signal_name during session creation changed status to $probe_status"
	[ "$(cat "$signal_path_record")" = "$signal_session_dir" ] || \
		fail "$signal_name session creation did not publish its owned path"
	[ ! -e "$signal_session_dir" ] || \
		fail "$signal_name during session creation left an owned directory"
	signal_session_dir=
done

signal_session_dir=/tmp/ajo-server-test.signal-failure-$signal_namespace
signal_path_record=$test_root/signal-session-path-failure
[ ! -e "$signal_session_dir" ] || \
	fail 'failure signal test collided with an existing unique session path'
if PATH="$signal_fake_bin:$original_path" \
	AJO_TEST_SIGNAL_NAME=term \
	AJO_TEST_SIGNAL_MKTEMP_STATUS=17 \
	AJO_TEST_SIGNAL_SESSION_DIR="$signal_session_dir" \
	AJO_TEST_SIGNAL_PATH_RECORD="$signal_path_record" \
	"$real_setsid" "$signal_probe" "$session_module"; then
	fail 'failed session creation with concurrent TERM unexpectedly succeeded'
else
	probe_status=$?
fi
[ "$probe_status" -eq 17 ] || \
	fail "session creation failure lost to concurrent TERM: $probe_status"
[ ! -e "$signal_session_dir" ] || \
	fail 'failed session creation with concurrent TERM left an owned directory'
signal_session_dir=

for fixture in "$repo_root"/test/metadata/*/index.php; do
	if command -v php >/dev/null 2>&1; then
		php -l "$fixture" >/dev/null || fail "invalid PHP fixture: ${fixture#"$repo_root"/}"
	fi
done

if command -v php >/dev/null 2>&1; then
	php "$repo_root/test/metadata/ssh-key.test.php" > "$output"
	grep -F '[ajo] metadata SSH public key tests passed' "$output" >/dev/null || \
		fail 'PHP metadata key tests did not complete'
else
	log 'PHP fixture execution skipped: php is not installed'
fi

log 'ephemeral SSH session tests passed'
