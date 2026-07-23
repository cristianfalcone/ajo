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
subject=$script_dir/artifact-inspect.sh

[ -f "$subject" ] || fail 'artifact-inspect.sh is missing'
for required_command in grep ln mkdir mktemp rm; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d "${TMPDIR:-/tmp}/ajo-artifact-inspect.XXXXXX") ||
	fail 'cannot create test directory'
case $test_root in
	*/ajo-artifact-inspect.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		*/ajo-artifact-inspect.*)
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

artifact_root=$test_root/root
layout=$test_root/layout.tsv
stdout_file=$test_root/stdout
stderr_file=$test_root/stderr
mkdir -p "$artifact_root/etc/ssh"
mkdir -p \
	"$artifact_root/etc/conf.d" \
	"$artifact_root/etc/init.d" \
	"$artifact_root/etc/runlevels/boot" \
	"$artifact_root/etc/runlevels/default" \
	"$artifact_root/usr/local/share/ajo"
for required_service in seedrng networking ajo-first-boot sshd; do
	printf '#!/sbin/openrc-run\n' \
		>"$artifact_root/etc/init.d/$required_service"
done
ln -s /etc/init.d/seedrng \
	"$artifact_root/etc/runlevels/boot/seedrng"
ln -s /etc/init.d/networking \
	"$artifact_root/etc/runlevels/boot/networking"
ln -s /etc/init.d/ajo-first-boot \
	"$artifact_root/etc/runlevels/default/ajo-first-boot"
ln -s /etc/init.d/sshd \
	"$artifact_root/etc/runlevels/default/sshd"
{
	printf 'rc_need="ajo-first-boot"\n'
	printf 'sshd_disable_keygen="yes"\n'
} >"$artifact_root/etc/conf.d/sshd"

write_applets() {
	applets_with_flock=$1
	{
		printf '%s\n' \
			ash \
			awk \
			base64 \
			cat \
			chmod \
			chown \
			dd
		[ "$applets_with_flock" = yes ] && printf '%s\n' flock
		printf '%s\n' \
			grep \
			hostname \
			mkdir \
			mktemp \
			mv \
			readlink \
			rm \
			sed \
			sleep \
			stat \
			sync \
			timeout \
			wget
	} >"$artifact_root/usr/local/share/ajo/first-boot-applets-v1"
}

write_applets yes

write_layout() {
	layout_schema=$1
	layout_boot=$2
	layout_table=$3
	layout_count=$4
	layout_root_partition=$5
	layout_filesystem=$6
	layout_label=$7
	layout_clean=$8
	{
		printf 'schema\t%s\n' "$layout_schema"
		printf 'boot_mode\t%s\n' "$layout_boot"
		printf 'partition_table\t%s\n' "$layout_table"
		printf 'partition_count\t%s\n' "$layout_count"
		printf 'root_partition\t%s\n' "$layout_root_partition"
		printf 'root_filesystem\t%s\n' "$layout_filesystem"
		printf 'root_label\t%s\n' "$layout_label"
		printf 'filesystem_clean\t%s\n' "$layout_clean"
	} >"$layout"
}

write_layout ajo.host-image.artifact.v1 bios gpt 1 1 ext4 root yes

run_subject() {
	set +e
	"$subject" "$artifact_root" "$layout" \
		>"$stdout_file" 2>"$stderr_file"
	subject_status=$?
	set -e
}

run_subject
[ "$subject_status" -eq 0 ] ||
	fail "sealed root: expected status 0, got $subject_status"
[ ! -s "$stderr_file" ] ||
	fail 'sealed root: unexpected stderr'
grep -Fqx '[ajo] artifact contract passed' "$stdout_file" ||
	fail 'sealed root: missing success receipt'
log 'sealed root accepted'

printf 'fixture host key\n' \
	>"$artifact_root/etc/ssh/ssh_host_ed25519_key"
run_subject
[ "$subject_status" -eq 1 ] ||
	fail "baked host key: expected status 1, got $subject_status"
[ ! -s "$stdout_file" ] ||
	fail 'baked host key: unexpected stdout'
grep -Fqx '[ajo] [error] artifact contract failed: host_keys_present' \
	"$stderr_file" ||
	fail 'baked host key: missing rejection reason'
log 'baked host key rejected'
rm "$artifact_root/etc/ssh/ssh_host_ed25519_key"

for forbidden_state in \
	etc/machine-id \
	var/lib/seedrng/seed.credit \
	var/lib/misc/random-seed \
	var/lib/dhcp/dhclient.leases \
	var/lib/cloud/instance \
	var/lib/ajo/first-boot/receipt-v1 \
	var/lib/ajo/.bootstrapped
do
	forbidden_parent=${forbidden_state%/*}
	mkdir -p "$artifact_root/$forbidden_parent"
	printf 'fixture state\n' >"$artifact_root/$forbidden_state"
	run_subject
	[ "$subject_status" -eq 1 ] ||
		fail "$forbidden_state: expected status 1, got $subject_status"
	[ ! -s "$stdout_file" ] ||
		fail "$forbidden_state: unexpected stdout"
	grep -Fqx \
		'[ajo] [error] artifact contract failed: clonable_state_present' \
		"$stderr_file" ||
		fail "$forbidden_state: missing rejection reason"
	rm "$artifact_root/$forbidden_state"
done
rm -rf -- \
	"$artifact_root/var/lib/ajo" \
	"$artifact_root/var/lib/cloud" \
	"$artifact_root/var/lib/dhcp" \
	"$artifact_root/var/lib/misc" \
	"$artifact_root/var/lib/seedrng"
log 'clonable image state rejected'

for invalid_layout in \
	'schema ajo.host-image.artifact.v2 bios gpt 1 1 ext4 root yes' \
	'boot ajo.host-image.artifact.v1 uefi gpt 1 1 ext4 root yes' \
	'table ajo.host-image.artifact.v1 bios dos 1 1 ext4 root yes' \
	'count ajo.host-image.artifact.v1 bios gpt 2 1 ext4 root yes' \
	'partition ajo.host-image.artifact.v1 bios gpt 1 2 ext4 root yes' \
	'filesystem ajo.host-image.artifact.v1 bios gpt 1 1 xfs root yes' \
	'label ajo.host-image.artifact.v1 bios gpt 1 1 ext4 other yes' \
	'clean ajo.host-image.artifact.v1 bios gpt 1 1 ext4 root no'
do
	IFS=' ' read -r layout_case layout_schema layout_boot layout_table \
		layout_count layout_partition layout_filesystem layout_label \
		layout_clean <<EOF
$invalid_layout
EOF
	write_layout "$layout_schema" "$layout_boot" "$layout_table" \
		"$layout_count" "$layout_partition" "$layout_filesystem" \
		"$layout_label" "$layout_clean"
	run_subject
	[ "$subject_status" -eq 1 ] ||
		fail "$layout_case layout: expected status 1, got $subject_status"
	[ ! -s "$stdout_file" ] ||
		fail "$layout_case layout: unexpected stdout"
	grep -Fqx '[ajo] [error] artifact contract failed: layout_invalid' \
		"$stderr_file" ||
		fail "$layout_case layout: missing rejection reason"
done
write_layout ajo.host-image.artifact.v1 bios gpt 1 1 ext4 root yes
log 'non-DigitalOcean layouts rejected'

rm "$artifact_root/etc/runlevels/boot/seedrng"
run_subject
[ "$subject_status" -eq 1 ] ||
	fail "missing seedrng runlevel: expected status 1, got $subject_status"
grep -Fqx '[ajo] [error] artifact contract failed: runlevels_invalid' \
	"$stderr_file" ||
	fail 'missing seedrng runlevel: missing rejection reason'
ln -s /etc/init.d/seedrng \
	"$artifact_root/etc/runlevels/boot/seedrng"

ln -s /etc/init.d/nginx \
	"$artifact_root/etc/runlevels/default/nginx"
run_subject
[ "$subject_status" -eq 1 ] ||
	fail "enabled nginx: expected status 1, got $subject_status"
grep -Fqx '[ajo] [error] artifact contract failed: runlevels_invalid' \
	"$stderr_file" ||
	fail 'enabled nginx: missing rejection reason'
rm "$artifact_root/etc/runlevels/default/nginx"
log 'first-boot runlevels enforced'

printf 'sshd_disable_keygen="yes"\n' \
	>"$artifact_root/etc/conf.d/sshd"
run_subject
[ "$subject_status" -eq 1 ] ||
	fail "missing rc_need: expected status 1, got $subject_status"
grep -Fqx '[ajo] [error] artifact contract failed: sshd_contract_invalid' \
	"$stderr_file" ||
	fail 'missing rc_need: missing rejection reason'
{
	printf 'rc_need="ajo-first-boot"\n'
	printf 'sshd_disable_keygen="no"\n'
} >"$artifact_root/etc/conf.d/sshd"
run_subject
[ "$subject_status" -eq 1 ] ||
	fail "enabled sshd keygen: expected status 1, got $subject_status"
grep -Fqx '[ajo] [error] artifact contract failed: sshd_contract_invalid' \
	"$stderr_file" ||
	fail 'enabled sshd keygen: missing rejection reason'
{
	printf 'rc_need="ajo-first-boot"\n'
	printf 'sshd_disable_keygen="yes"\n'
} >"$artifact_root/etc/conf.d/sshd"
log 'sshd dependency contract enforced'

write_applets no
run_subject
[ "$subject_status" -eq 1 ] ||
	fail "missing BusyBox applet: expected status 1, got $subject_status"
grep -Fqx '[ajo] [error] artifact contract failed: applets_invalid' \
	"$stderr_file" ||
	fail 'missing BusyBox applet: missing rejection reason'
write_applets yes
log 'required BusyBox applets enforced'

log 'artifact inspection tests passed'
