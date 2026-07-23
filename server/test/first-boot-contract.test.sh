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
subject=$script_dir/first-boot-contract.sh

[ -f "$subject" ] || fail 'first-boot-contract.sh is missing'
for required_command in cp grep mkdir mktemp rm ssh-keygen; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d "${TMPDIR:-/tmp}/ajo-first-boot-contract.XXXXXX") ||
	fail 'cannot create test directory'
case $test_root in
	*/ajo-first-boot-contract.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		*/ajo-first-boot-contract.*)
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

clone_a=$test_root/clone-a
clone_b=$test_root/clone-b
stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
grow_evidence=$test_root/grow.tsv
mkdir -p "$clone_a/etc/ssh" "$clone_b/etc/ssh"

ssh-keygen -q -t ed25519 -N '' -C clone-a \
	-f "$clone_a/etc/ssh/ssh_host_ed25519_key" ||
	fail 'cannot create first ephemeral host identity'
cp "$clone_a/etc/ssh/ssh_host_ed25519_key" \
	"$clone_b/etc/ssh/ssh_host_ed25519_key"
cp "$clone_a/etc/ssh/ssh_host_ed25519_key.pub" \
	"$clone_b/etc/ssh/ssh_host_ed25519_key.pub"

run_subject() {
	set +e
	"$subject" identity "$clone_a" "$clone_b" \
		>"$stdout_file" 2>"$stderr_file"
	subject_status=$?
	set -e
}

run_subject
[ "$subject_status" -eq 1 ] ||
	fail "cloned identity: expected status 1, got $subject_status"
[ ! -s "$stdout_file" ] ||
	fail 'cloned identity: unexpected stdout'
grep -Fq '[ajo] [error] SSH host key is shared by both clones' \
	"$stderr_file" ||
	fail 'cloned identity: missing rejection diagnostic'
log 'cloned host identity rejected'

rm "$clone_b/etc/ssh/ssh_host_ed25519_key" \
	"$clone_b/etc/ssh/ssh_host_ed25519_key.pub"
ssh-keygen -q -t ed25519 -N '' -C clone-b \
	-f "$clone_b/etc/ssh/ssh_host_ed25519_key" ||
	fail 'cannot create second ephemeral host identity'

run_subject
[ "$subject_status" -eq 0 ] ||
	fail "unique identity: expected status 0, got $subject_status"
[ ! -s "$stderr_file" ] ||
	fail 'unique identity: unexpected stderr'
grep -Fqx '[ajo] first-boot identity contract passed' "$stdout_file" ||
	fail 'unique identity: missing success receipt'
log 'unique host identities accepted'

write_grow_evidence() {
	grow_disk_after=$1
	grow_partition_after=$2
	grow_filesystem_after=$3
	{
		printf 'schema\tajo.first-boot.grow.v1\n'
		printf 'disk_before_bytes\t2147483648\n'
		printf 'disk_after_bytes\t%s\n' "$grow_disk_after"
		printf 'partition_before_bytes\t2145386496\n'
		printf 'partition_after_bytes\t%s\n' "$grow_partition_after"
		printf 'filesystem_before_bytes\t2000000000\n'
		printf 'filesystem_after_bytes\t%s\n' "$grow_filesystem_after"
		printf 'expected_partition_bytes\t3219128320\n'
		printf 'expected_filesystem_min_bytes\t3000000000\n'
	} >"$grow_evidence"
}

run_grow_subject() {
	set +e
	"$subject" grow "$grow_evidence" >"$stdout_file" 2>"$stderr_file"
	subject_status=$?
	set -e
}

write_grow_evidence 2147483648 2145386496 2000000000
run_grow_subject
[ "$subject_status" -eq 1 ] ||
	fail "missing grow proof: expected status 1, got $subject_status"
[ ! -s "$stdout_file" ] ||
	fail 'missing grow proof: unexpected stdout'
grep -Fq '[ajo] [error] test disk was not enlarged before boot' \
	"$stderr_file" ||
	fail 'missing grow proof: missing rejection diagnostic'
log 'legacy no-grow evidence rejected'

write_grow_evidence 3221225472 3219128320 3000000000
run_grow_subject
[ "$subject_status" -eq 0 ] ||
	fail "verified grow: expected status 0, got $subject_status"
[ ! -s "$stderr_file" ] ||
	fail 'verified grow: unexpected stderr'
grep -Fqx '[ajo] first-boot grow contract passed' "$stdout_file" ||
	fail 'verified grow: missing success receipt'
log 'strict grow evidence accepted'

log 'first-boot contract tests passed'
