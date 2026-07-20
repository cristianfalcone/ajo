#!/bin/sh
set -eu

export LC_ALL=C

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
build_subject=$repo_root/build.sh
make_subject=$repo_root/make.sh
common_subject=$repo_root/providers/common.sh
digitalocean_subject=$repo_root/providers/digitalocean.sh
harness_subject=$repo_root/test/test.sh
session_subject=$repo_root/test/session.sh

log() {
	printf '[ajo] %s\n' "$*"
}

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

for subject in "$build_subject" "$make_subject" "$common_subject" "$digitalocean_subject" "$harness_subject" "$session_subject"; do
	[ -f "$subject" ] || fail "missing subject: $subject"
done
for required_command in cat chmod cp dirname env grep ln mkdir mktemp rm; do
	command -v "$required_command" >/dev/null 2>&1 || fail "required command not found: $required_command"
done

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

case_root=$temp_root/case
fake_bin=$temp_root/bin
mkdir "$case_root" "$fake_bin"
cp "$build_subject" "$case_root/build.sh"
cp "$make_subject" "$case_root/make.sh"
mkdir "$case_root/test"
cp "$harness_subject" "$case_root/test/test.sh"
cp "$session_subject" "$case_root/test/session.sh"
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
for command_name in start test; do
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

run_case harness-help-arity 2 env PATH="$fake_bin" "$case_root/test/test.sh" help extra
assert_empty harness-help-arity "$stdout_file"
assert_error_lines harness-help-arity "$stderr_file"

for subject in "$build_subject" "$make_subject" "$common_subject" "$digitalocean_subject" "$harness_subject"; do
	if grep -Fq '==>' "$subject"; then
		fail "legacy build marker found: $subject"
	fi
done
for subject in "$build_subject" "$make_subject" "$common_subject" "$harness_subject"; do
	if grep -Eq 'ERROR:|WARN:|Warning:|\\033' "$subject"; then
		fail "legacy severity or ANSI decoration found: $subject"
	fi
done

log 'host logging contract tests passed'
