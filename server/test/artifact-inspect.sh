#!/bin/sh
set -u

export LC_ALL=C

log() {
	printf '[ajo] %s\n' "$*"
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

fail_contract() {
	error "artifact contract failed: $1"
	exit 1
}

[ "$#" -eq 2 ] || {
	error 'usage: artifact-inspect.sh ROOT LAYOUT_TSV'
	exit 2
}

artifact_root=$1
artifact_layout=$2

[ -d "$artifact_root" ] && [ ! -L "$artifact_root" ] ||
	fail_contract unsafe_root
[ -f "$artifact_layout" ] && [ ! -L "$artifact_layout" ] ||
	fail_contract unsafe_layout

layout_schema_seen=no
layout_boot_seen=no
layout_table_seen=no
layout_count_seen=no
layout_partition_seen=no
layout_filesystem_seen=no
layout_label_seen=no
layout_clean_seen=no
layout_line_count=0
layout_tab=$(printf '\t')

while IFS="$layout_tab" read -r layout_field layout_value layout_extra ||
	[ -n "$layout_field$layout_value$layout_extra" ]
do
	layout_line_count=$((layout_line_count + 1))
	[ -n "$layout_field" ] && [ -n "$layout_value" ] &&
		[ -z "$layout_extra" ] ||
		fail_contract layout_invalid
	case $layout_field in
		schema)
			[ "$layout_schema_seen" = no ] ||
				fail_contract layout_invalid
			layout_schema=$layout_value
			layout_schema_seen=yes
			;;
		boot_mode)
			[ "$layout_boot_seen" = no ] ||
				fail_contract layout_invalid
			layout_boot=$layout_value
			layout_boot_seen=yes
			;;
		partition_table)
			[ "$layout_table_seen" = no ] ||
				fail_contract layout_invalid
			layout_table=$layout_value
			layout_table_seen=yes
			;;
		partition_count)
			[ "$layout_count_seen" = no ] ||
				fail_contract layout_invalid
			layout_count=$layout_value
			layout_count_seen=yes
			;;
		root_partition)
			[ "$layout_partition_seen" = no ] ||
				fail_contract layout_invalid
			layout_partition=$layout_value
			layout_partition_seen=yes
			;;
		root_filesystem)
			[ "$layout_filesystem_seen" = no ] ||
				fail_contract layout_invalid
			layout_filesystem=$layout_value
			layout_filesystem_seen=yes
			;;
		root_label)
			[ "$layout_label_seen" = no ] ||
				fail_contract layout_invalid
			layout_label=$layout_value
			layout_label_seen=yes
			;;
		filesystem_clean)
			[ "$layout_clean_seen" = no ] ||
				fail_contract layout_invalid
			layout_clean=$layout_value
			layout_clean_seen=yes
			;;
		*) fail_contract layout_invalid ;;
	esac
done <"$artifact_layout"

[ "$layout_line_count" -eq 8 ] &&
	[ "$layout_schema_seen" = yes ] &&
	[ "$layout_boot_seen" = yes ] &&
	[ "$layout_table_seen" = yes ] &&
	[ "$layout_count_seen" = yes ] &&
	[ "$layout_partition_seen" = yes ] &&
	[ "$layout_filesystem_seen" = yes ] &&
	[ "$layout_label_seen" = yes ] &&
	[ "$layout_clean_seen" = yes ] &&
	[ "$layout_schema" = ajo.host-image.artifact.v1 ] &&
	[ "$layout_boot" = bios ] &&
	[ "$layout_table" = gpt ] &&
	[ "$layout_count" = 1 ] &&
	[ "$layout_partition" = 1 ] &&
	[ "$layout_filesystem" = ext4 ] &&
	[ "$layout_label" = root ] &&
	[ "$layout_clean" = yes ] ||
	fail_contract layout_invalid

for artifact_command in cat find grep readlink; do
	command -v "$artifact_command" >/dev/null 2>&1 ||
		fail_contract inspector_unavailable
done

for artifact_host_key in "$artifact_root"/etc/ssh/ssh_host_*; do
	[ -e "$artifact_host_key" ] || [ -L "$artifact_host_key" ] || continue
	fail_contract host_keys_present
done

[ ! -e "$artifact_root/etc/machine-id" ] &&
	[ ! -L "$artifact_root/etc/machine-id" ] ||
	fail_contract clonable_state_present

artifact_seed_state=$(find "$artifact_root" -xdev \
	\( -name seed.credit -o -name seed.no-credit -o -name random-seed \) \
	-print -quit 2>/dev/null)
artifact_seed_status=$?
[ "$artifact_seed_status" -eq 0 ] ||
	fail_contract inspection_failed
[ -z "$artifact_seed_state" ] ||
	fail_contract clonable_state_present

for artifact_state_root in \
	"$artifact_root/var/lib/dhcp" \
	"$artifact_root/var/lib/dhcpcd" \
	"$artifact_root/var/lib/NetworkManager" \
	"$artifact_root/var/lib/udhcpc" \
	"$artifact_root/var/lib/cloud" \
	"$artifact_root/var/lib/ajo"
do
	if [ -L "$artifact_state_root" ] ||
		{ [ -e "$artifact_state_root" ] && [ ! -d "$artifact_state_root" ]; }
	then
		fail_contract clonable_state_present
	fi
	[ -d "$artifact_state_root" ] || continue
	artifact_runtime_state=$(find "$artifact_state_root" -mindepth 1 \
		-print -quit 2>/dev/null)
	artifact_runtime_status=$?
	[ "$artifact_runtime_status" -eq 0 ] ||
		fail_contract inspection_failed
	[ -z "$artifact_runtime_state" ] ||
		fail_contract clonable_state_present
done

verify_runlevel() {
	runlevel_name=$1
	runlevel_level=$2
	runlevel_expected=$artifact_root/etc/runlevels/$runlevel_level/$runlevel_name

	[ -L "$runlevel_expected" ] ||
		fail_contract runlevels_invalid
	runlevel_target=$(readlink "$runlevel_expected" 2>/dev/null)
	runlevel_status=$?
	[ "$runlevel_status" -eq 0 ] &&
		[ "$runlevel_target" = "/etc/init.d/$runlevel_name" ] ||
		fail_contract runlevels_invalid

	for runlevel_candidate in \
		"$artifact_root"/etc/runlevels/*/"$runlevel_name"
	do
		[ -e "$runlevel_candidate" ] || [ -L "$runlevel_candidate" ] ||
			continue
		[ "$runlevel_candidate" = "$runlevel_expected" ] ||
			fail_contract runlevels_invalid
	done
}

verify_runlevel seedrng boot
verify_runlevel networking boot
verify_runlevel ajo-first-boot default
verify_runlevel sshd default

for forbidden_service in machine-id firstboot nginx podman; do
	for forbidden_runlevel in \
		"$artifact_root"/etc/runlevels/*/"$forbidden_service"
	do
		[ -e "$forbidden_runlevel" ] || [ -L "$forbidden_runlevel" ] ||
			continue
		fail_contract runlevels_invalid
	done
done

sshd_conf=$artifact_root/etc/conf.d/sshd
[ -f "$sshd_conf" ] && [ ! -L "$sshd_conf" ] ||
	fail_contract sshd_contract_invalid
sshd_need_count=$(grep -Fxc 'rc_need="ajo-first-boot"' "$sshd_conf" 2>/dev/null)
sshd_need_status=$?
[ "$sshd_need_status" -eq 0 ] && [ "$sshd_need_count" -eq 1 ] ||
	fail_contract sshd_contract_invalid
sshd_keygen_count=$(grep -Fxc 'sshd_disable_keygen="yes"' \
	"$sshd_conf" 2>/dev/null)
sshd_keygen_status=$?
[ "$sshd_keygen_status" -eq 0 ] && [ "$sshd_keygen_count" -eq 1 ] ||
	fail_contract sshd_contract_invalid

artifact_applets_file=$artifact_root/usr/local/share/ajo/first-boot-applets-v1
[ -f "$artifact_applets_file" ] && [ ! -L "$artifact_applets_file" ] ||
	fail_contract applets_invalid
artifact_applets=$(cat "$artifact_applets_file" 2>/dev/null)
artifact_applets_status=$?
[ "$artifact_applets_status" -eq 0 ] ||
	fail_contract inspection_failed
required_applets='ash
awk
base64
cat
chmod
chown
dd
flock
grep
hostname
mkdir
mktemp
mv
readlink
rm
sed
sleep
stat
sync
timeout
wget'
[ "$artifact_applets" = "$required_applets" ] ||
	fail_contract applets_invalid

log 'artifact contract passed'
