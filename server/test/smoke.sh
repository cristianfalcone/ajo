#!/bin/sh
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

session_dir=
session_identity=
serial_log=
qemu_pid=
qemu_identity=
qemu_running=false
qemu_wait_status=
boot_duration_ms=
boot_timeout_ms=60000

log() {
	printf '[ajo] %s\n' "$*"
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

usage_error() {
	error 'usage: ./test/smoke.sh RELEASE_DIR'
	exit 2
}

die() {
	error "$*"
	exit 1
}

path_identity() {
	identity_path=$1
	if [ ! -e "$identity_path" ] || [ -L "$identity_path" ]; then
		return 1
	fi
	stat -c '%d:%i:%F' -- "$identity_path" 2>/dev/null
}

monotonic_ms() {
	awk '
		NR == 1 && $1 ~ /^[0-9]+[.][0-9]+$/ {
			split($1, part, ".")
			fraction = substr(part[2] "000", 1, 3)
			print (part[1] * 1000) + fraction
			found = 1
		}
		END { exit found ? 0 : 1 }
	' /proc/uptime
}

qemu_is_owned() {
	[ "$qemu_running" = true ] || return 1
	current_qemu_identity=$(path_identity "/proc/$qemu_pid") || return 1
	[ "$current_qemu_identity" = "$qemu_identity" ]
}

qemu_is_zombie() {
	awk '
		$1 == "State:" && $2 == "Z" { found = 1 }
		END { exit found ? 0 : 1 }
	' "/proc/$qemu_pid/status" 2>/dev/null
}

reap_qemu() {
	qemu_wait_status=0
	if wait "$qemu_pid"; then
		qemu_wait_status=0
	else
		qemu_wait_status=$?
	fi
	qemu_running=false
	qemu_pid=
	qemu_identity=
}

stop_qemu() {
	[ "$qemu_running" = true ] || return 0
	if qemu_is_owned; then
		if ! kill "$qemu_pid" 2>/dev/null; then
			if qemu_is_owned; then
				return 1
			fi
		fi
	elif [ -e "/proc/$qemu_pid" ]; then
		return 1
	fi
	reap_qemu
}

remove_session() {
	[ -n "$session_dir" ] || return 0
	case $session_dir in
		/tmp/ajo-smoke.??????) ;;
		*) return 1 ;;
	esac
	current_session_identity=$(path_identity "$session_dir") || return 1
	[ "$current_session_identity" = "$session_identity" ] || return 1
	rm -rf -- "$session_dir" || return 1
	session_dir=
	session_identity=
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	if [ "$cleanup_status" -ne 0 ] &&
		[ -n "$serial_log" ] &&
		[ -f "$serial_log" ] &&
		[ ! -L "$serial_log" ]
	then
		error 'last 40 lines of the serial log follow'
		if serial_tail=$(tail -n 40 -- "$serial_log"); then
			if [ -n "$serial_tail" ]; then
				while IFS= read -r serial_line ||
					[ -n "$serial_line" ]
				do
					printf '[ajo] [error] [serial] %s\n' \
						"$serial_line" >&2
				done <<EOF
$serial_tail
EOF
			fi
		else
			error 'cannot read the serial log'
			cleanup_status=1
		fi
	fi
	stop_qemu || {
		error 'refusing to stop a process not proven to be the owned QEMU'
		cleanup_status=1
	}
	remove_session || {
		error 'cannot remove the owned smoke-test session'
		cleanup_status=1
	}
	exit "$cleanup_status"
}

require_commands() {
	missing_commands=
	for required_command in "$@"; do
		if ! command -v "$required_command" >/dev/null 2>&1; then
			missing_commands="$missing_commands $required_command"
		fi
	done
	[ -z "$missing_commands" ] ||
		die "required commands not found:$missing_commands"
}

assert_log_contains() {
	assertion_message=$1
	assertion_pattern=$2
	if ! grep -Fq -- "$assertion_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
}

assert_log_contains_both() {
	assertion_message=$1
	first_pattern=$2
	second_pattern=$3
	if ! grep -Fq -- "$first_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
	if ! grep -Fq -- "$second_pattern" "$serial_log"; then
		die "$assertion_message"
	fi
}

assert_service_not_started() {
	service_name=$1
	if awk -v service="$service_name" '
		{
			line = tolower($0)
			if (index(line, "starting") && index(line, service))
				found = 1
		}
		END { exit found ? 0 : 1 }
	' "$serial_log"
	then
		die "$service_name started unexpectedly"
	fi
}

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
	usage_error
fi
release_input=$1
if [ ! -d "$release_input" ] || [ -L "$release_input" ]; then
	die "release directory is missing or unsafe: $release_input"
fi
if ! release_dir=$(CDPATH='' cd -- "$release_input" 2>/dev/null && pwd -P)
then
	die "cannot resolve release directory: $release_input"
fi

image_archive=$release_dir/image.qcow2.bz2
manifest=$release_dir/manifest.tsv
if [ ! -f "$image_archive" ] || [ -L "$image_archive" ]; then
	die "release image is missing or not a regular file: $image_archive"
fi
if [ ! -f "$manifest" ] || [ -L "$manifest" ]; then
	die "release manifest is missing or not a regular file: $manifest"
fi

tab=$(printf '\tX')
tab=${tab%X}
if ! grep -Fqx -- "host_contract_ready${tab}false" "$manifest"; then
	die 'release manifest does not declare host_contract_ready false'
fi

require_commands \
	awk bunzip2 grep kill mktemp qemu-system-x86_64 rm sleep stat tail

trap cleanup EXIT
trap 'error "smoke test interrupted"; exit 1' HUP INT TERM
umask 077
session_dir=$(mktemp -d /tmp/ajo-smoke.XXXXXX) ||
	die 'cannot create private smoke-test session'
case $session_dir in
	/tmp/ajo-smoke.??????) ;;
	*) die 'mktemp returned an unsafe smoke-test session path' ;;
esac
chmod 0700 "$session_dir" ||
	die 'cannot secure private smoke-test session'
session_identity=$(path_identity "$session_dir") ||
	die 'cannot identify private smoke-test session'

boot_image=$session_dir/image.qcow2
serial_log=$session_dir/serial.log
qemu_log=$session_dir/qemu.log
: > "$serial_log" ||
	die 'cannot initialize the serial log'
if ! bunzip2 -c "$image_archive" > "$boot_image"; then
	die 'cannot decompress the release image'
fi

boot_started=$(monotonic_ms) ||
	die 'cannot read the boot start clock'
qemu-system-x86_64 \
	-machine q35,accel=kvm \
	-cpu host \
	-m 512 \
	-smp 1 \
	-drive "file=$boot_image,format=qcow2,if=virtio" \
	-netdev user,id=n0 \
	-device virtio-net-pci,netdev=n0 \
	-nographic \
	-serial "file:$serial_log" \
	-monitor none \
	< /dev/null > "$qemu_log" 2>&1 &
qemu_pid=$!
qemu_running=true
if ! qemu_identity=$(path_identity "/proc/$qemu_pid"); then
	if ! kill "$qemu_pid" 2>/dev/null; then
		error 'QEMU exited before its process identity could be recorded'
	fi
	reap_qemu
	die "QEMU failed to start (status $qemu_wait_status)"
fi
boot_deadline=$((boot_started + boot_timeout_ms))

while :; do
	if ! qemu_is_owned || qemu_is_zombie; then
		reap_qemu
		die "QEMU exited before the smoke timeout (status $qemu_wait_status)"
	fi
	boot_now=$(monotonic_ms) ||
		die 'cannot read the boot clock'
	if [ -z "$boot_duration_ms" ] &&
		grep -Fq -- 'ajo-server login:' "$serial_log"
	then
		boot_duration_ms=$((boot_now - boot_started))
	fi
	if [ "$boot_now" -ge "$boot_deadline" ]; then
		break
	fi
	sleep 1
done

stop_qemu ||
	die 'cannot stop the owned QEMU at the smoke timeout'

assert_log_contains_both \
	'OpenRC did not start' \
	'OpenRC' \
	'is starting up'
assert_log_contains \
	'the root filesystem was not checked clean' \
	'root: clean'
assert_log_contains \
	'the ajo-server hostname was not applied' \
	'Setting hostname to ajo-server'
assert_log_contains \
	'loopback and eth0 networking did not start' \
	'Starting networking'
assert_log_contains_both \
	'a DHCP lease was not obtained' \
	'lease of' \
	'obtained from'
assert_log_contains \
	'the serial login prompt did not become ready' \
	'ajo-server login:'

assert_service_not_started sshd
assert_service_not_started nginx
assert_service_not_started podman

[ -n "$boot_duration_ms" ] ||
	die 'the serial login prompt had no observed boot duration'
log "observed boot duration: $boot_duration_ms ms"
log 'smoke boot passed'
