#!/bin/sh
set -eu

export LC_ALL=C

log() {
	printf '[ajo] %s\n' "$*"
}

fail() {
	printf '[ajo] [error] %s\n' "$*" >&2
	exit 1
}

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
	fail 'cannot resolve test directory'
subject=$script_dir/baseline.sh

[ -f "$subject" ] || fail 'baseline.sh is missing'
for required_command in find git grep ln mkdir mktemp rm sh; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d "${TMPDIR:-/tmp}/ajo-baseline-interface.XXXXXX") ||
	fail 'cannot create test directory'
case $test_root in
	*/ajo-baseline-interface.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		*/ajo-baseline-interface.*)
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

stdout_file=$test_root/stdout
stderr_file=$test_root/stderr

run_subject() {
	set +e
	sh "$subject" "$@" > "$stdout_file" 2> "$stderr_file"
	subject_status=$?
	set -e
}

expect_prefixed_stderr() {
	case_name=$1
	if grep -Ev '^\[ajo\]( |$)' "$stderr_file" >/dev/null; then
		fail "$case_name: found an unprefixed diagnostic"
	fi
}

expect_usage() {
	case_name=$1
	shift
	run_subject "$@"
	[ "$subject_status" -eq 2 ] ||
		fail "$case_name: expected status 2, got $subject_status"
	[ ! -s "$stdout_file" ] ||
		fail "$case_name: unexpected stdout"
	expect_prefixed_stderr "$case_name"
	grep -Fq '[ajo] [error] usage:' "$stderr_file" ||
		fail "$case_name: missing usage diagnostic"
	log "$case_name passed"
}

expect_operational_failure() {
	case_name=$1
	shift
	run_subject "$@"
	[ "$subject_status" -eq 1 ] ||
		fail "$case_name: expected status 1, got $subject_status"
	[ ! -s "$stdout_file" ] ||
		fail "$case_name: unexpected stdout"
	expect_prefixed_stderr "$case_name"
	grep -Fq '[ajo] [error]' "$stderr_file" ||
		fail "$case_name: missing operational diagnostic"
	log "$case_name passed"
}

run_subject --help
[ "$subject_status" -eq 0 ] || fail 'help: expected status 0'
[ ! -s "$stderr_file" ] || fail 'help: unexpected stderr'
grep -Fq 'baseline.sh digitalocean --output DIR' "$stdout_file" ||
	fail 'help: missing canonical interface'
for retired_name in verify aws azure gcp start status interactive; do
	! grep -Fq "$retired_name" "$stdout_file" ||
		fail "help: retired surface advertised: $retired_name"
done
log 'help passed'

expect_usage usage-missing
expect_usage usage-help-alias help
expect_usage usage-short-help -h
expect_usage usage-help-extra --help extra
expect_usage usage-provider-missing digitalocean
expect_usage usage-output-missing digitalocean --output
expect_usage usage-output-empty digitalocean --output ''
expect_usage usage-option digitalocean --destination evidence
expect_usage usage-extra digitalocean --output evidence extra
expect_usage usage-aws aws --output evidence
expect_usage usage-azure azure --output evidence
expect_usage usage-gcp gcp --output evidence
expect_usage usage-verify verify "$test_root/evidence"
log 'usage matrix passed'

existing_dir=$test_root/existing-dir
mkdir "$existing_dir"
printf 'sentinel\n' > "$existing_dir/sentinel"
expect_operational_failure existing-directory \
	digitalocean --output "$existing_dir"
[ "$(find "$existing_dir" -mindepth 1 -maxdepth 1 -print)" = \
	"$existing_dir/sentinel" ] ||
	fail 'existing-directory: existing content changed'
grep -Fqx 'sentinel' "$existing_dir/sentinel" ||
	fail 'existing-directory: sentinel changed'

existing_file=$test_root/existing-file
printf 'sentinel\n' > "$existing_file"
expect_operational_failure existing-file \
	digitalocean --output "$existing_file"
grep -Fqx 'sentinel' "$existing_file" ||
	fail 'existing-file: content changed'

expect_operational_failure unsafe-leaf \
	digitalocean --output "$test_root/unsafe leaf"
[ ! -e "$test_root/unsafe leaf" ] ||
	fail 'unsafe-leaf: output was created'

newline_parent="$test_root/unsafe
parent"
mkdir "$newline_parent"
expect_operational_failure unsafe-parent-newline \
	digitalocean --output "$newline_parent/evidence"
[ ! -e "$newline_parent/evidence" ] ||
	fail 'unsafe-parent-newline: output was created'

symlink_target=$test_root/symlink-target
symlink_output=$test_root/symlink-output
mkdir "$symlink_target"
if ln -s "$symlink_target" "$symlink_output" 2>/dev/null &&
	[ -L "$symlink_output" ]; then
	expect_operational_failure symlink-output \
		digitalocean --output "$symlink_output"
	[ ! -e "$symlink_target/commit.tsv" ] ||
		fail 'symlink-output: target was mutated'
else
	log 'symlink-output skipped: filesystem does not represent symlinks'
fi

repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null) ||
	fail 'cannot resolve repository root'
inside_output=$repo_root/ajo-baseline-interface-test-output
[ ! -e "$inside_output" ] && [ ! -L "$inside_output" ] ||
	fail 'inside-repository fixture already exists'
expect_operational_failure inside-repository \
	digitalocean --output "$inside_output"
[ ! -e "$inside_output" ] && [ ! -L "$inside_output" ] ||
	fail 'inside-repository: output was created'

outside_output=$test_root/new-output
expect_operational_failure no-root-publication \
	digitalocean --output "$outside_output"
[ ! -e "$outside_output" ] && [ ! -L "$outside_output" ] ||
	fail 'no-root-publication: incomplete output was published'

log 'baseline runner interface tests passed'
