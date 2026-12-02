#!/bin/sh
# first-boot's file publication, host key pair, root growth target, metadata
# fetch and user-data grammar. Every tool call it makes is numbered so that
# each one can fail in turn.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
AJO_KEYGEN=$(command -v ssh-keygen) || fail 'required command not found: ssh-keygen'
export AJO_KEYGEN
# Everything first-boot defines before its main sequence starts.
awk '
	$0 == "if ! /bin/busybox timeout -k 5 30 /bin/busybox dd \\" { found = 1; exit }
	{ print }
	END { exit found ? 0 : 1 }
' "$root/src/guest/first-boot.sh" > "$work/first-boot" || fail 'cannot find the first-boot main sequence'
mkdir "$work/bin"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
# Appends each call to the world's call log, whose line number numbers it; call
# number $AJO_FAULT fails. The boot runs as root, so every file is root's. The
# storage tools answer for an ext4 root of 2621184 blocks of 4 KiB. wget
# answers a leaf as GNU wget does, from the world's imds-<leaf> (a status line,
# then the body): the body of a 200 on stdout, the status line of any other
# status on stderr with exit 8, and exit 4 for `down`, a network failure.
set -eu
world=$AJO_WORLD
tool=${0##*/}
[ "$tool" != busybox ] || { tool=$1; shift; }
call=$(printf '%s' "$tool $*" | tr '\n' ' ')
exec 7>> "$world/calls"
/bin/busybox flock 7
printf '%s\n' "$call" >&7
count=$(wc -l < "$world/calls")
exec 7>&-
if [ "$count" = "${AJO_FAULT:-0}" ]; then
	printf '%s\n' "$call" > "$world/fault"
	exit 1
fi
case $tool in
	ssh-keygen) "$AJO_KEYGEN" "$@" ;;
	chown | sfdisk | partx | resize2fs) ;;
	stat)
		[ "$3" != -- ] || set -- "$1" "$2" "$4"
		/bin/busybox stat -c "$(printf '%s' "$2" | sed 's/%u:%g/0:0/')" "$3" ;;
	wget)
		for url do :; done
		leaf=$world/imds-${url##*/}
		status=$(head -n 1 "$leaf")
		case $status in
			200) tail -n +2 "$leaf" ;;
			down) exit 4 ;;
			*) printf '  HTTP/1.1 %s Status\n  Connection: close\n' "$status" >&2; exit 8 ;;
		esac ;;
	mountpoint) printf '253:1\n' ;;
	dumpe2fs) printf 'Block count:              2621184\nBlock size:               4096\n' ;;
	*) /bin/busybox "$tool" "$@" ;;
esac
MOCK
chmod 0755 "$work/mock"
for tool in busybox ssh-keygen sfdisk partx resize2fs dumpe2fs wget; do ln -s "$work/mock" "$work/bin/$tool"; done

# world <name>: a host whose state, SSH and device directories are empty.
world() {
	w=$work/$1
	state=$w/var/lib/ajo-state/host.tsv
	key=$w/etc/ssh/ssh_host_ed25519_key
	AJO_WORLD=$w
	export AJO_WORLD
	mkdir -p "$w/lib" "$w/etc/ssh" "$w/var/lib/ajo-state" "$w/home/ajo-ops/.ssh" "$w/dev"
	for source in "$work/first-boot" "$root/src/guest/lib.sh"; do
		sed -e "s|/bin/busybox|$work/bin/busybox|g" -e "s|/usr/bin/ssh-keygen|$work/bin/ssh-keygen|g" \
			-e "s|/usr/bin/wget|$work/bin/wget|g" \
			-e "s|/usr/sbin/partx|$work/bin/partx|g" -e "s|/usr/sbin/resize2fs|$work/bin/resize2fs|g" \
			-e "s|/usr/sbin/dumpe2fs|$work/bin/dumpe2fs|g" -e "s|/sbin/sfdisk|$work/bin/sfdisk|g" \
			-e "s|/sys/dev/block/|$w/sys/dev/block/|g" -e "s|=/dev/\\\${|=$w/dev/\${|g" -e 's|\[ -b |[ -f |g' \
			-e "s|/usr/local/libexec/ajo/|$w/lib/|g" -e "s|/etc/|$w/etc/|g" \
			-e "s|/var/lib/|$w/var/lib/|g" -e "s|/home/|$w/home/|g" "$source" > "$w/lib/${source##*/}"
	done
}
# boot <fault> <command>...: runs first-boot functions in a fresh shell for a
# ready host, with call <fault> faulted (0: none).
boot() {
	: > "$w/calls"
	rm -f "$w/fault"
	# The sourced first-boot functions read these values.
	# shellcheck disable=SC2034
	(
		AJO_FAULT=$1
		export AJO_FAULT
		shift
		# shellcheck source=/dev/null
		. "$w/lib/first-boot"
		machine_id=0123456789abcdef0123456789abcdef
		host_key_fingerprint=SHA256:fixture
		applied_hostname=app.example
		authorized_key_count=1
		growth_occurred=yes
		filesystem_size_bytes=1048576
		"$@"
	)
}
owned() { "$work/bin/busybox" stat -c %u:%g:%a "$1"; }
# temps <label>: no temporary file is left beside the published ones.
temps() {
	[ -z "$(find "$w/etc" "$w/var/lib" "$w/home" -name '.ajo.*')" ] || fail "$1 left a temporary file"
}
# faulted <label>: the failure of the last boot followed an injected fault.
faulted() { [ -s "$w/fault" ] || fail "$1 failed without a fault"; }
# called <label> <pattern>: the calls of the last boot that match the pattern
# are the ones stdin lists, with world paths relative and temporary names TEMP.
called() {
	grep -E "$2" "$w/calls" | sed -e "s|$w||g" -e 's|/\.ajo\.[^ /]*\.[A-Za-z0-9]\{6\}|/TEMP|g' > "$work/sequence" || :
	cat > "$work/sequence-expected"
	cmp -s "$work/sequence" "$work/sequence-expected" || fail "$1 made other calls: $(cat "$work/sequence")"
}

# The public host state is the admin's contract: the nine documented fields and
# never the machine-id, synced before its rename and its directory after.
world publish
boot 0 publish_state degraded boot_interrupted || fail 'a degraded state was not published'
cp -p "$state" "$work/old.state"
boot 0 publish_state ready '' || fail 'a ready state was not published'
cp -p "$state" "$work/new.state"
printf '%s\n' 'schema	ajo.hostimage.state/v2' 'result	ready' 'host_key_type	ssh-ed25519' \
	'host_key_fingerprint	SHA256:fixture' 'hostname	app.example' 'authorized_key_count	1' \
	'growth_occurred	yes' 'filesystem_size_bytes	1048576' 'reason	' > "$work/expected.state"
cmp -s "$state" "$work/expected.state" || fail "the host state is not the admin's contract: $(cat "$state")"
[ "$(owned "$state")" = 0:0:644 ] || fail "the host state is not public: $(owned "$state")"
temps 'a clean publication'
called 'the publication' '^(sync|mv) ' <<'EOF'
sync /var/lib/ajo-state/TEMP
mv -fT -- /var/lib/ajo-state/TEMP /var/lib/ajo-state/host.tsv
sync /var/lib/ajo-state
EOF

# Every call failing in turn leaves the state old or new, never partial and
# never with another mode.
fault=1
: > "$work/faults"
while :; do
	cp -p "$work/old.state" "$state"
	if boot "$fault" publish_state ready '' 2>/dev/null; then
		[ ! -e "$w/fault" ] || fail "the publication ignored a failed call: $(cat "$w/fault")"
		break
	fi
	faulted 'the publication'
	cat "$w/fault" >> "$work/faults"
	at="call $fault ($(cut -c1-60 "$w/fault"))"
	cmp -s "$state" "$work/new.state" || cmp -s "$state" "$work/old.state" || fail "$at left a partial state"
	[ "$(owned "$state")" = 0:0:644 ] || fail "$at changed the published mode"
	temps "$at"
	fault=$((fault + 1))
done
for step in mktemp chown chmod sync mv; do
	grep -q "^$step " "$work/faults" || fail "the fault walk did not fail $step"
done

# A publication never writes through a link: a linked target is replaced, a
# directory target is refused, and so is a linked directory, since the
# operator UID owns ~ajo-ops/.ssh.
mkdir "$w/elsewhere"
printf 'kept\n' > "$w/elsewhere/file"
ln -s ../elsewhere/file "$w/etc/hostname"
boot 0 install_file "$w/etc/hostname" 0644 0:0 printf 'app.example\n' || fail 'a linked target was refused'
[ -f "$w/etc/hostname" ] && [ ! -L "$w/etc/hostname" ] || fail 'a linked target was not replaced'
[ "$(cat "$w/elsewhere/file")" = kept ] || fail 'a publication wrote through a linked target'
mkdir "$w/etc/directory"
if boot 0 install_file "$w/etc/directory" 0644 0:0 printf 'x\n' 2>/dev/null; then fail 'a directory target was replaced'; fi
[ -z "$(ls -A "$w/etc/directory")" ] || fail 'a publication wrote into a directory target'
temps 'a refused target'
rmdir "$w/home/ajo-ops/.ssh"
ln -s ../../elsewhere "$w/home/ajo-ops/.ssh"
if boot 0 install_file "$w/home/ajo-ops/.ssh/authorized_keys" 0600 1000:1000 printf 'ssh-ed25519 AAAA\n' 2>/dev/null; then
	fail 'authorized_keys was published through a linked directory'
fi
[ "$(ls -A "$w/elsewhere")" = file ] || fail 'a linked ~ajo-ops/.ssh received a file'

# The host key pair appears whole, root's, private at 0600 and public at 0644:
# both halves are synced before the public one is renamed, and every call
# failing in turn leaves a whole pair or none.
world key
boot 0 generate_host_key || fail 'the host key pair was not generated'
[ "$(owned "$key") $(owned "$key.pub")" = '0:0:600 0:0:644' ] || fail 'the host key pair has other modes'
[ "$("$AJO_KEYGEN" -y -f "$key" | cut -d' ' -f1-2)" = "$(cut -d' ' -f1-2 "$key.pub")" ] ||
	fail 'the published host keys are not one pair'
temps 'a clean host key'
called 'the host key pair' '^(sync|mv) ' <<'EOF'
sync /etc/ssh/.ajo.ssh_host_ed25519_key /etc/ssh/.ajo.ssh_host_ed25519_key.pub
mv -fT -- /etc/ssh/.ajo.ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ed25519_key.pub
mv -fT -- /etc/ssh/.ajo.ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key
sync /etc/ssh
EOF
fault=1
: > "$work/faults"
while :; do
	rm -f "$key" "$key.pub"
	if boot "$fault" generate_host_key 2>/dev/null; then
		[ ! -e "$w/fault" ] || fail "the host key ignored a failed call: $(cat "$w/fault")"
		break
	fi
	faulted 'the host key'
	cat "$w/fault" >> "$work/faults"
	at="call $fault ($(cut -c1-60 "$w/fault"))"
	if [ -e "$key" ] || [ -e "$key.pub" ]; then
		[ "$("$AJO_KEYGEN" -y -f "$key" | cut -d' ' -f1-2)" = "$(cut -d' ' -f1-2 "$key.pub")" ] ||
			fail "$at left half a host key pair"
	fi
	temps "$at"
	fault=$((fault + 1))
done
for step in rm ssh-keygen chmod sync mv; do
	grep -q "^$step " "$work/faults" || fail "the fault walk did not fail $step for the host key"
done

# Growth targets only partition 1 of the whole disk that sysfs puts above the
# root mount's device number, and reports what it did.
# storage <world> <partition number> <disk sectors> <partition sectors> [disk]:
# a root on /dev/vda1, or on the disk itself when a fifth argument is given.
storage() {
	world "$1"
	disk_sys=$w/sys/devices/virtio/block/vda
	mkdir -p "$disk_sys/vda1" "$w/sys/dev/block"
	printf '253:0\n' > "$disk_sys/dev"
	printf '%s\n' "$3" > "$disk_sys/size"
	printf '%s\n' "$2" > "$disk_sys/vda1/partition"
	printf '2048\n' > "$disk_sys/vda1/start"
	printf '%s\n' "$4" > "$disk_sys/vda1/size"
	root_sys=../../devices/virtio/block/vda/vda1
	[ -z "${5-}" ] || root_sys=../../devices/virtio/block/vda
	ln -s "$root_sys" "$w/sys/dev/block/253:1"
	: > "$w/dev/vda"
	: > "$w/dev/vda1"
}
# grown: the growth status and reported fields, then the reason of a failure.
# shellcheck disable=SC2034,SC2154,SC2329
grown() {
	growth_occurred=unavailable
	filesystem_size_bytes=unavailable
	if grow_root_filesystem; then
		printf '%s\n' "ok $growth_occurred $filesystem_size_bytes"
	else
		printf '%s\n' "failed $growth_occurred $filesystem_size_bytes $grow_failure_reason"
	fi
}
storage_calls='^(sfdisk|partx|resize2fs) '

storage grow-room 1 16777216 2097152
[ "$(boot 0 grown)" = 'ok yes 10736369664' ] || fail "a disk with room did not grow: $(boot 0 grown)"
called 'a growth' "$storage_calls" <<'EOF'
sfdisk --lock=yes --no-reread --no-tell-kernel --relocate gpt-bak-std /dev/vda
sfdisk --lock=yes --no-reread --no-tell-kernel -N 1 /dev/vda
partx --update --nr 1 /dev/vda
resize2fs /dev/vda1
EOF
relocate=$(awk '$1 == "sfdisk" { print NR; exit }' "$w/calls")
[ "$(boot "$relocate" grown 2>/dev/null)" = 'failed unavailable unavailable gpt_backup_relocation_failed' ] ||
	fail 'a failed relocation was not reported'
if grep -Eq '^(partx|resize2fs) ' "$w/calls"; then fail 'growth continued after a failed relocation'; fi

storage grow-full 1 2099233 2097152
[ "$(boot 0 grown)" = 'ok no 10736369664' ] || fail "a full disk did not report a no-op: $(boot 0 grown)"
called 'a no-op growth' "$storage_calls" <<'EOF'
resize2fs /dev/vda1
EOF

storage grow-second 2 16777216 2097152
[ "$(boot 0 grown)" = 'failed unavailable unavailable root_storage_unrecognized' ] || fail 'growth accepted partition 2'
called 'a refused partition' "$storage_calls" </dev/null

storage grow-disk 1 16777216 2097152 disk
[ "$(boot 0 grown 2>/dev/null)" = 'failed unavailable unavailable root_storage_unrecognized' ] ||
	fail 'growth accepted a root on a whole disk'
called 'a refused disk' "$storage_calls" </dev/null

# A leaf is fetched whole or not at all. Only the service's own 404 says the
# optional user-data leaf was not given; any other answer or a network failure
# is retried and then fails, and never reads as an absent leaf.
# shellcheck disable=SC2034,SC2154,SC2329
fetched() {
	IMDS_RETRY_DELAY_SECONDS=0
	prepare_metadata_work || return 1
	fetched_status=0
	fetch_metadata_leaf "$1" 64 "$metadata_work_dir/leaf" || fetched_status=$?
	printf '%s|%s\n' "$fetched_status" "$(cat "$metadata_work_dir/leaf" 2>/dev/null)"
	cleanup_metadata_work
}
# leaf <leaf> <status> [<body>]
leaf() { printf '%s\n%s' "$2" "${3-}" > "$w/imds-$1"; }
world fetch
leaf user-data 200 'acme_directory https://x'
[ "$(boot 0 fetched user-data)" = '0|acme_directory https://x' ] || fail 'user-data was not fetched'
leaf user-data 404
[ "$(boot 0 fetched user-data)" = '3|' ] || fail 'an absent user-data leaf was not reported as absent'
[ "$(grep -c '^wget ' "$w/calls")" = 1 ] || fail 'an absent user-data leaf was retried'
for failure in 500 403 down; do
	leaf user-data "$failure"
	[ "$(boot 0 fetched user-data)" = '1|' ] || fail "user-data answering $failure did not fail"
	[ "$(grep -c '^wget ' "$w/calls")" = 3 ] || fail "user-data answering $failure was not retried"
done
oversized=$(printf '%065d' 0)
leaf user-data 200 "$oversized"
[ "$(boot 0 fetched user-data)" = "2|$oversized" ] || fail 'oversized user-data was not refused'
leaf public-keys 404
[ "$(boot 0 fetched public-keys)" = '1|' ] || fail 'an absent required leaf did not fail'
[ "$(grep -c '^wget ' "$w/calls")" = 3 ] || fail 'an absent required leaf was not retried'

# user-data is one grammar: the directory line, then one PEM certificate. A
# script, a second certificate or a URL that could leave its quotes is refused.
world user-data
certificate=$(printf '%s\n' '-----BEGIN CERTIFICATE-----' \
	'MIIBszCCAVmgAwIBAgIUb2x2ZXIgdGhlIHNlYSwgYSBzbWFsbCBjYW1wZmlyZSBi' \
	'YmFzZTY0IGxpbmVzIG9mIGEgcm9vdA==' '-----END CERTIFICATE-----')
# shellcheck disable=SC2329
user_data() {
	printf '%s\n' "$1" > "$w/user-data"
	boot 0 validate_user_data "$w/user-data"
}
for directory in https://169.254.0.3/directory https://10.0.2.100:14000/dir https://ca.localhost/acme/directory; do
	user_data "acme_directory $directory
$certificate" || fail "valid user-data was refused: $directory"
done
# One refused document per line, `~` for a line break and CERT for the valid
# certificate above.
while IFS= read -r refused; do
	document=$(printf '%s\n' "$refused" | awk -v cert="$certificate" '{ gsub(/CERT/, cert); gsub(/~/, "\n"); print }')
	if user_data "$document"; then fail "invalid user-data was accepted: $refused"; fi
done <<'EOF'
#!/bin/sh~touch /root/owned
acme_directory http://169.254.0.3/directory~CERT
acme_directory https://169.254.0.3/"directory~CERT
acme_directory https://169.254.0.3/dir ectory~CERT
acme_directory https://169.254.0.3/directory
acme_directory https://~CERT
acme_directory https://169.254.0.3/directory~CERT~CERT
acme_directory https://169.254.0.3/directory~CERT~extra
acme_directory https://169.254.0.3/directory~-----BEGIN CERTIFICATE-----~-----END CERTIFICATE-----
acme_directory https://169.254.0.3/directory~-----BEGIN CERTIFICATE-----~MIIB
acme_directory https://169.254.0.3/directory~-----BEGIN CERTIFICATE-----~MIIB"x~-----END CERTIFICATE-----
acme_directory https://169.254.0.3/directory~-----BEGIN CERTIFICATE-----~AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA~-----END CERTIFICATE-----
acme_directory	https://169.254.0.3/directory~CERT
CERT
EOF
printf 'acme_directory https://169.254.0.3/directory\r\n%s\n' "$certificate" > "$w/user-data"
if boot 0 validate_user_data "$w/user-data"; then fail 'user-data with a CR was accepted'; fi
printf '[ajo] first-boot publication, growth, metadata and user-data contracts passed\n'
