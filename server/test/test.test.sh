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
subject=$script_dir/test.sh

[ -f "$subject" ] || fail 'test.sh is missing'
for required_command in cat chmod cmp cp env grep mkdir mktemp rm sh; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d /tmp/ajo-cli-contract.XXXXXX) ||
	fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-cli-contract.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		/tmp/ajo-cli-contract.*)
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
fixture_test=$fixture/test
cli=$fixture_test/test.sh
stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
expected_file=$test_root/expected
mkdir -p "$fixture_test"
cp "$subject" "$cli"
chmod +x "$cli"

write_fake() {
	fake_path=$1
	cat > "$fake_path" <<'EOF'
#!/bin/sh
printf 'target=%s\n' "${0##*/}"
printf 'pid=%s\n' "$$"
printf 'arg_count=%s\n' "$#"
argument_index=0
for argument in "$@"; do
	printf 'arg_%s=%s\n' "$argument_index" "$argument"
	argument_index=$((argument_index + 1))
done
exit "${AJO_CLI_TEST_TARGET_STATUS:-0}"
EOF
	chmod +x "$fake_path"
}

write_fake "$fixture/check.sh"
write_fake "$fixture_test/baseline.sh"
write_fake "$fixture_test/baseline-verify.sh"

run_cli() {
	case_name=$1
	expected_status=$2
	target_status=$3
	shift 3

	set +e
	env AJO_CLI_TEST_TARGET_STATUS="$target_status" \
		"$cli" "$@" >"$stdout_file" 2>"$stderr_file" &
	cli_pid=$!
	wait "$cli_pid"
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
	last_cli_pid=$cli_pid
}

expect_dispatch() {
	case_name=$1
	target_name=$2
	target_status=$3
	expected_argument_count=$4
	shift 4
	: > "$expected_file.args"
	expected_argument_index=0
	while [ "$expected_argument_index" -lt "$expected_argument_count" ]; do
		printf 'arg_%s=%s\n' "$expected_argument_index" "$1" \
			>> "$expected_file.args"
		expected_argument_index=$((expected_argument_index + 1))
		shift
	done
	[ "${1:-}" = -- ] || fail "$case_name: invalid test declaration"
	shift

	run_cli "$case_name" "$target_status" "$target_status" "$@"
	[ ! -s "$stderr_file" ] || fail "$case_name: unexpected stderr"
	{
		printf 'target=%s\n' "$target_name"
		printf 'pid=%s\n' "$last_cli_pid"
		printf 'arg_count=%s\n' "$expected_argument_count"
		cat "$expected_file.args"
	} > "$expected_file"
	cmp -s "$expected_file" "$stdout_file" ||
		fail "$case_name: dispatch or exec mismatch"
	log "$case_name passed"
}

expect_usage() {
	case_name=$1
	shift
	run_cli "$case_name" 2 0 "$@"
	[ ! -s "$stdout_file" ] || fail "$case_name: unexpected stdout"
	grep -Eq '^\[ajo\] \[error\] ' "$stderr_file" ||
		fail "$case_name: missing usage error"
}

expect_target_failure() {
	case_name=$1
	shift
	run_cli "$case_name" 1 0 "$@"
	[ ! -s "$stdout_file" ] || fail "$case_name: unexpected stdout"
	grep -Eq '^\[ajo\] \[error\] ' "$stderr_file" ||
		fail "$case_name: missing target error"
	log "$case_name passed"
}

run_cli help 0 0 --help
[ ! -s "$stderr_file" ] || fail 'help: unexpected stderr'
grep -Fq 'test/test.sh check' "$stdout_file" ||
	fail 'help: missing check command'
grep -Fq 'baseline digitalocean --output DIR' "$stdout_file" ||
	fail 'help: missing baseline command'
grep -Fq 'baseline verify DIR' "$stdout_file" ||
	fail 'help: missing verifier command'
for retired_name in start status aws azure gcp interactive; do
	! grep -Fq "$retired_name" "$stdout_file" ||
		fail "help: retired surface advertised: $retired_name"
done
! grep -Eq 'test/test[.]sh test( |$)' "$stdout_file" ||
	fail 'help: retired test command advertised'
log 'help passed'

expect_dispatch check check.sh 0 0 -- check
expect_dispatch baseline-run baseline.sh 0 3 \
	digitalocean --output "$test_root/evidence" -- \
	baseline digitalocean --output "$test_root/evidence"
expect_dispatch baseline-verify baseline-verify.sh 0 1 \
	"$test_root/evidence" -- baseline verify "$test_root/evidence"
expect_dispatch status-propagation check.sh 37 0 -- check

expect_usage usage-missing
expect_usage usage-help-alias help
expect_usage usage-short-help -h
expect_usage usage-help-extra --help extra
expect_usage usage-check-extra check extra
expect_usage usage-baseline-missing baseline
expect_usage usage-baseline-output-missing baseline digitalocean --output
expect_usage usage-baseline-output-empty baseline digitalocean --output ''
expect_usage usage-baseline-option baseline digitalocean --destination output
expect_usage usage-baseline-extra baseline digitalocean --output output extra
expect_usage usage-verify-missing baseline verify
expect_usage usage-verify-empty baseline verify ''
expect_usage usage-verify-extra baseline verify artifact extra
expect_usage usage-provider-aws baseline aws --output output
expect_usage usage-provider-azure baseline azure --output output
expect_usage usage-provider-gcp baseline gcp --output output
expect_usage usage-start start digitalocean
expect_usage usage-status status
expect_usage usage-test test digitalocean
expect_usage usage-unknown unknown
log 'usage matrix passed'

rm "$fixture_test/baseline.sh"
expect_target_failure missing-baseline \
	baseline digitalocean --output "$test_root/evidence"
write_fake "$fixture_test/baseline.sh"

if chmod -x "$fixture/check.sh" 2>/dev/null &&
	[ ! -x "$fixture/check.sh" ]; then
	expect_target_failure nonexecutable-check check
else
	log 'nonexecutable-check skipped: filesystem does not represent mode'
fi
chmod +x "$fixture/check.sh"

rm "$fixture_test/baseline-verify.sh"
mkdir "$fixture_test/baseline-verify.sh"
expect_target_failure nonregular-verifier baseline verify "$test_root/evidence"

log 'test CLI interface tests passed'
