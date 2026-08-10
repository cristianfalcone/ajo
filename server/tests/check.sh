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
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null) ||
	fail 'cannot resolve repository root'
subject=$repo_root/check.sh

[ -f "$subject" ] || fail 'check.sh is missing'
for required_command in awk cat chmod cp env git grep ln mkdir mktemp rm sh sort; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE
unset GIT_TEMPLATE_DIR GIT_CEILING_DIRECTORIES GIT_CONFIG_COUNT
GIT_CONFIG_NOSYSTEM=1
GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL

umask 077
test_root=$(mktemp -d /tmp/ajo-check-contract.XXXXXX) ||
	fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-check-contract.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		/tmp/ajo-check-contract.*)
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

fixture_repo=$test_root/repo
fake_bin=$test_root/bin
stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
mkdir -p "$fixture_repo/tests" "$fake_bin"
cp "$subject" "$fixture_repo/check.sh"
chmod +x "$fixture_repo/check.sh"
printf 'clean\n' > "$fixture_repo/README.md"

# Read the list out of the subject instead of restating it. A hand-kept copy is
# exactly how this file stopped working: check.sh grew three contract tests, the
# fixture kept building eight, and the first case failed on a missing stub --
# invisibly, because nothing ran this file at all.
contract_tests=$(
	awk -v quote="'" '
		$0 == "contract_tests=" quote { collecting = 1; next }
		collecting {
			line = $0
			if (sub(quote "$", "", line)) {
				if (line != "") print line
				found = 1
				exit
			}
			print line
		}
		END { exit found ? 0 : 1 }
	' "$subject"
) || fail 'cannot read the contract test list out of check.sh'
[ -n "$contract_tests" ] || fail 'check.sh declares no contract tests'
for contract_test in $contract_tests; do
	case $contract_test in
		*/* | '' | .*) fail "check.sh declares an unsafe contract test: $contract_test" ;;
	esac
	printf '%s\n' '#!/bin/sh' 'exit 0' > "$fixture_repo/tests/$contract_test"
	chmod +x "$fixture_repo/tests/$contract_test"
done

git -C "$fixture_repo" init -q
git -C "$fixture_repo" config user.name ajo-check-test
git -C "$fixture_repo" config user.email ajo-check-test.invalid
git -C "$fixture_repo" config core.autocrlf false
git -C "$fixture_repo" add -A
git -C "$fixture_repo" commit -qm fixture

test_shell=$(command -v sh)
test_git=$(command -v git)
case $test_shell in
	/*) ;;
	*) fail 'test shell path is not absolute' ;;
esac
case $test_git in
	/*) ;;
	*) fail 'Git path is not absolute' ;;
esac

cat > "$fake_bin/git" <<'EOF'
#!/bin/sh
if [ "$#" -eq 4 ] && [ "$1" = -C ] && [ "$3" = rev-parse ] &&
	[ "$4" = --show-toplevel ]; then
	printf '%s\n' "$AJO_CHECK_TEST_REPO_ROOT"
	exit 0
fi
exec "$AJO_CHECK_TEST_GIT" "$@"
EOF

cat > "$fake_bin/ash" <<'EOF'
#!/bin/sh
case ${AJO_CHECK_TEST_ASH_STATUS:-0} in
	0) ;;
	*[!0-9]*|'') exit 125 ;;
	*) exit "$AJO_CHECK_TEST_ASH_STATUS" ;;
esac
exec "$AJO_CHECK_TEST_SHELL" "$@"
EOF

cat > "$fake_bin/shellcheck" <<'EOF'
#!/bin/sh
case ${AJO_CHECK_TEST_SHELLCHECK_STATUS:-0} in
	0) exit 0 ;;
	*[!0-9]*|'') exit 125 ;;
	*) exit "$AJO_CHECK_TEST_SHELLCHECK_STATUS" ;;
esac
EOF
chmod +x "$fake_bin/git" "$fake_bin/ash" "$fake_bin/shellcheck"
test_path=$fake_bin:$PATH

reset_fixture() {
	git -C "$fixture_repo" reset -q --hard HEAD ||
		fail 'cannot reset fixture repository'
	git -C "$fixture_repo" clean -q -fdx ||
		fail 'cannot clean fixture repository'
}

expect_check_status() {
	case_name=$1
	expected_status=$2
	ash_status=$3
	shellcheck_status=$4
	shift 4

	set +e
	env \
		PATH="$test_path" \
		AJO_CHECK_TEST_GIT="$test_git" \
		AJO_CHECK_TEST_REPO_ROOT="$fixture_repo" \
		AJO_CHECK_TEST_SHELL="$test_shell" \
		AJO_CHECK_TEST_ASH_STATUS="$ash_status" \
		AJO_CHECK_TEST_SHELLCHECK_STATUS="$shellcheck_status" \
		"$fixture_repo/check.sh" "$@" >"$stdout_file" 2>"$stderr_file"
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
	log "$case_name passed"
}

expect_runner_status() {
	runner_status=$1
	expected_status=$2
	reset_fixture
	cat > "$fixture_repo/tests/test.test.sh" <<EOF
#!/bin/sh
exit $runner_status
EOF
	chmod +x "$fixture_repo/tests/test.test.sh"
	expect_check_status "runner-$runner_status" "$expected_status" 0 0
}

# The clean repository proves the public zero-argument success path.
expect_check_status clean 0 0 0

# check.sh has no help mode; its only usage contract is rejection of arguments.
expect_check_status usage 2 0 0 unexpected

# Exercise the real scanner with credential-shaped publishable content.
reset_fixture
credential_name=api_token
credential_left=0123456789
credential_right=abcdefghijklmnop
printf '%s=%s%s\n' "$credential_name" "$credential_left" "$credential_right" \
	> "$fixture_repo/credential.txt"
expect_check_status secret 1 0 0

# ash and ShellCheck are external seams. Deterministic fakes prove propagation
# without coupling this contract to either tool's diagnostics.
reset_fixture
expect_check_status ash-failure 1 7 0
reset_fixture
expect_check_status shellcheck-failure 1 0 7

# Both repository diff surfaces must reject whitespace errors.
reset_fixture
printf 'trailing whitespace \n' > "$fixture_repo/README.md"
expect_check_status worktree-whitespace 1 0 0
reset_fixture
printf 'staged whitespace \n' > "$fixture_repo/README.md"
git -C "$fixture_repo" add README.md
expect_check_status index-whitespace 1 0 0

# One parameterized contract proves success and failure propagation from a
# discovered runner, without duplicating every runner name.
expect_runner_status 0 0
expect_runner_status 7 1

log 'check.sh interface tests passed'
