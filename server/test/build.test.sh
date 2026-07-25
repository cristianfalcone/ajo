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
subject=$script_dir/../build.sh
image_subject=$script_dir/../digitalocean-image.sh

[ -f "$subject" ] || fail 'build.sh is missing'
[ -f "$image_subject" ] || fail 'digitalocean-image.sh is missing'
for required_command in \
	awk cat chmod chown cp find git grep ln mkdir mktemp mv pwd readlink rm \
	sed sh stat wc
do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

function_body() {
	awk -v declaration="$1() {" '
		$0 == declaration { capture = 1 }
		capture { print }
		capture && $0 == "}" { found = 1; exit }
		END { exit found ? 0 : 1 }
	' "$image_subject"
}

for contract_function in identify_builder_environment validate_preflight; do
	contract_body=$(function_body "$contract_function") ||
		fail "cannot inspect $contract_function"
	printf '%s\n' "$contract_body" |
		grep -Eq '(^|[[:space:]])git([[:space:]\\]|$)' ||
		fail "$contract_function omits Git from the builder contract"
done

identity_input=$(awk '
	/build_identity=\$\(/ { capture = 1 }
	capture { print }
	capture && /\) \|\| die '\''cannot derive build identity'\''/ {
		found = 1
		exit
	}
	END { exit found ? 0 : 1 }
' "$image_subject") ||
	fail 'cannot inspect HostImage build identity'
# The patterns below are source text to match literally, not expansions.
# shellcheck disable=SC2016
case $identity_input in
	*'$source_provenance'*)
		fail 'audit provenance changes the material HostImage identity'
		;;
esac

# shellcheck disable=SC2016
if ! grep -Fq 'MKE2FS_CONFIG="$mke2fs_config_path"' "$image_subject" ||
	! grep -Fq "printf 'builder_mke2fs_config_sha256" "$image_subject"; then
	fail 'the sealed mke2fs configuration is not part of the build receipt'
fi

umask 077
test_root=$(mktemp -d /tmp/ajo-build-interface.XXXXXX) ||
	fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-build-interface.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	case ${test_root:-} in
		/tmp/ajo-build-interface.*)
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

fixture=$test_root/source
outside=$test_root/outside
mkdir "$fixture" "$outside"
cp "$subject" "$fixture/build.sh"
chmod 0755 "$fixture/build.sh"

cat > "$fixture/digitalocean-image.sh" <<'EOF'
#!/bin/sh
set -eu
[ "${TAR_OPTIONS+x}" != x ]
[ "${BZIP2+x}" != x ]
[ "${MKE2FS_CONFIG+x}" != x ]
[ "${GIT_DIR+x}" != x ]
printf 'mode=%s\n' "$1"
printf 'output=%s\n' "$2"
printf 'commit=%s\n' "$AJO_SOURCE_COMMIT"
printf 'tree=%s\n' "$AJO_SOURCE_TREE"
printf 'epoch=%s\n' "$SOURCE_DATE_EPOCH"
printf 'provenance=%s\n' "$AJO_SOURCE_PROVENANCE"
EOF
chmod 0755 "$fixture/digitalocean-image.sh"

stdout_file=$test_root/stdout
stderr_file=$test_root/stderr

run_build() {
	set +e
	(
		CDPATH='' cd -- "$outside"
		"$fixture/build.sh" "$@"
	) > "$stdout_file" 2> "$stderr_file"
	build_status=$?
	set -e
}

run_build --help
[ "$build_status" -eq 0 ] || fail 'help failed'
[ ! -s "$stderr_file" ] || fail 'help wrote stderr'
grep -Fq 'digitalocean' "$stdout_file" ||
	fail 'help omitted the active profile'
log 'help passed'

run_build digitalocean
[ "$build_status" -eq 1 ] ||
	fail 'unsealed source did not fail'
[ ! -s "$stdout_file" ] ||
	fail 'unsealed source wrote stdout'
grep -Fq '[ajo] [error] source provenance is unavailable' "$stderr_file" ||
	fail 'unsealed source emitted the wrong error'
log 'unsealed source rejected'

source_commit=1111111111111111111111111111111111111111
source_tree=2222222222222222222222222222222222222222
set +e
(
	CDPATH='' cd -- "$outside"
	TAR_OPTIONS=poison \
	BZIP2=poison \
	MKE2FS_CONFIG=/nonexistent/poison \
	GIT_DIR=/nonexistent/poison \
	AJO_SOURCE_COMMIT=$source_commit \
	AJO_SOURCE_TREE=$source_tree \
	SOURCE_DATE_EPOCH=1234567890 \
		"$fixture/build.sh" digitalocean
) > "$stdout_file" 2> "$stderr_file"
build_status=$?
set -e

[ "$build_status" -eq 0 ] || fail 'sealed source dispatch failed'
[ ! -s "$stderr_file" ] || fail 'sealed source dispatch wrote stderr'
grep -Fqx 'mode=run' "$stdout_file" ||
	fail 'DigitalOcean module mode is wrong'
grep -Fqx "output=$outside" "$stdout_file" ||
	fail 'output parent did not preserve the caller directory'
grep -Fqx "commit=$source_commit" "$stdout_file" ||
	fail 'source commit was not forwarded'
grep -Fqx "tree=$source_tree" "$stdout_file" ||
	fail 'source tree was not forwarded'
grep -Fqx 'epoch=1234567890' "$stdout_file" ||
	fail 'source epoch was not forwarded'
grep -Fqx 'provenance=archive-declared' "$stdout_file" ||
	fail 'archive source provenance was not declared honestly'

log 'build interface tests passed'

image_library=$test_root/image-library.sh
awk '
	/^\[ "\$#" -eq 2 \] \|\| die / { found = 1; exit }
	{ print }
	END { exit found ? 0 : 1 }
' "$image_subject" > "$image_library" ||
	fail 'cannot load the sealed image function library'

inspect_root_body=$(function_body inspect_root) ||
	fail 'cannot inspect the sealed root assertion'
printf '%s\n' "$inspect_root_body" |
	grep -Fq 'inspect_guest_directories' ||
	fail 'sealed root inspection omits the guest directory assertion'

guest_root=$test_root/guest
mkdir -p \
	"$guest_root/etc/apk/keys" \
	"$guest_root/etc/conf.d" \
	"$guest_root/etc/doas.d" \
	"$guest_root/etc/init.d" \
	"$guest_root/etc/network" \
	"$guest_root/etc/runlevels/default" \
	"$guest_root/etc/ssh" \
	"$guest_root/home" \
	"$guest_root/root" \
	"$guest_root/usr/local" \
	"$guest_root/var/lib"
printf 'root:x:0:0:root:/root:/bin/ash\n' > "$guest_root/etc/passwd"
printf 'root:x:0:\n' > "$guest_root/etc/group"
printf 'root:!:::::::\n' > "$guest_root/etc/shadow"
printf 'console\nttyS0\nttyS0\n' > "$guest_root/etc/securetty"
printf '%s\n' \
	'::sysinit:/sbin/openrc sysinit' \
	'ttyS0::respawn:/sbin/getty -L ttyS0 9600 vt100' \
	'ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100' \
	> "$guest_root/etc/inittab"
printf '%s\n' \
	'#PermitRootLogin prohibit-password' \
	'PermitRootLogin yes' \
	'passwordauthentication yes' \
	'# KbdInteractiveAuthentication yes' \
	'ChallengeResponseAuthentication yes' \
	'Subsystem sftp internal-sftp' > "$guest_root/etc/ssh/sshd_config"
printf 'old=yes\n' > "$guest_root/etc/conf.d/sshd"
for service_name in \
	devfs mdev modules sysctl bootmisc syslog hostname networking \
	killprocs mount-ro sshd
do
	: > "$guest_root/etc/init.d/$service_name"
	chmod 0755 "$guest_root/etc/init.d/$service_name"
done
for prohibited_service in sshd nginx podman; do
	ln -s "/etc/init.d/$prohibited_service" \
		"$guest_root/etc/runlevels/default/$prohibited_service"
done

run_image_function() {
	image_function=$1
	shift
	(
		# shellcheck source=/dev/null
		. "$image_library"
		# Consumed by the sourced image library, not by this file.
		# shellcheck disable=SC2034
		mount_dir=$guest_root
		# shellcheck disable=SC2034
		work_dir=$test_root/work
		"$image_function" "$@"
	)
}

run_image_function normalize_materialized_directory_modes \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image directory mode normalization failed'

if ! run_image_function configure_boot_access \
	> "$stdout_file" 2> "$stderr_file"
then
	reason=$(cat "$stderr_file")
	fail "sealed image boot wiring failed: $reason"
fi
[ ! -s "$stdout_file" ] || fail 'sealed image boot wiring wrote stdout'
[ ! -s "$stderr_file" ] || fail 'sealed image boot wiring wrote stderr'

fixture_directory_owner=$(stat -c '%u:%g' -- "$guest_root/etc") ||
	fail 'cannot inspect fixture directory ownership'
chmod 0700 "$guest_root/etc" ||
	fail 'cannot corrupt the fixture directory mode'
set +e
run_image_function inspect_guest_directory \
	"$guest_root/etc" 0755 "$fixture_directory_owner" \
	> "$stdout_file" 2> "$stderr_file"
directory_inspect_status=$?
set -e
[ "$directory_inspect_status" -eq 1 ] ||
	fail 'sealed image directory inspection accepted mode 0700 for /etc'
grep -Fq \
	'guest directory mode is invalid: /etc (expected 0755, observed 0700)' \
	"$stderr_file" ||
	fail 'sealed image directory inspection emitted the wrong mode error'
chmod 0755 "$guest_root/etc" ||
	fail 'cannot restore the fixture directory mode'
run_image_function inspect_guest_directory \
	"$guest_root/etc" 0755 "$fixture_directory_owner" \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image directory inspection rejected the restored fixture'

assert_mode() {
	mode_path=$1
	expected_mode=$2
	observed_mode=$(stat -c '%a' -- "$mode_path") ||
		fail "cannot inspect fixture mode: $mode_path"
	[ "$observed_mode" = "$expected_mode" ] ||
		fail "fixture mode is invalid: $mode_path"
}

assert_mode "$guest_root" 755
assert_mode "$guest_root/etc" 755
assert_mode "$guest_root/etc/apk" 755
assert_mode "$guest_root/etc/apk/keys" 755
assert_mode "$guest_root/etc/ssh" 755
assert_mode "$guest_root/etc/init.d" 755
assert_mode "$guest_root/etc/conf.d" 755
assert_mode "$guest_root/etc/runlevels" 755
assert_mode "$guest_root/etc/doas.d" 755
assert_mode "$guest_root/usr/local/libexec" 755
assert_mode "$guest_root/usr/local/libexec/ajo" 755
assert_mode "$guest_root/var/lib/ajo" 700
assert_mode "$guest_root/root" 700
assert_mode "$guest_root/etc/network/interfaces" 644
assert_mode "$guest_root/etc/hostname" 644
assert_mode "$guest_root/etc/securetty" 644
assert_mode "$guest_root/etc/inittab" 644
assert_mode "$guest_root/etc/conf.d/sshd" 644
assert_mode "$guest_root/etc/ssh/sshd_config" 644
assert_mode "$guest_root/usr/local/libexec/ajo/first-boot" 755
assert_mode "$guest_root/etc/init.d/ajo-first-boot" 755
assert_mode "$guest_root/etc/passwd" 644
assert_mode "$guest_root/etc/group" 644
assert_mode "$guest_root/etc/shadow" 640
assert_mode "$guest_root/etc/doas.conf" 400
for growth_command in \
	/sbin/sfdisk \
	/usr/sbin/dumpe2fs \
	/usr/sbin/partx \
	/usr/sbin/resize2fs
do
	grep -Fq "$growth_command" \
		"$guest_root/usr/local/libexec/ajo/first-boot" ||
		fail "sealed image first boot omits growth command: $growth_command"
done
if grep -Fq -- '--list-free' \
	"$guest_root/usr/local/libexec/ajo/first-boot"
then
	fail 'sealed image incorrectly gates growth on reported free space'
fi
grep -Fq 'schema	ajo.firstboot.receipt/v3' \
	"$guest_root/usr/local/libexec/ajo/first-boot" ||
	fail 'sealed image first-boot receipt schema was not advanced'
# Source text to match literally in the generated guest module, not expansions.
# shellcheck disable=SC2016
if ! grep -Fq '"growth_occurred	$growth_occurred"' \
	"$guest_root/usr/local/libexec/ajo/first-boot"; then
	fail 'sealed image first-boot receipt omits the growth outcome'
fi
# shellcheck disable=SC2016
if ! grep -Fq '"filesystem_size_bytes	$filesystem_size_bytes"' \
	"$guest_root/usr/local/libexec/ajo/first-boot"; then
	fail 'sealed image first-boot receipt omits the filesystem size'
fi
first_boot_order=$(
	awk '
		index($0, "[ajo] access-ready") { access_ready = NR }
		$0 == "if ! grow_root_filesystem; then" { grow = NR }
		$0 == "if ! publish_receipt ready '\'''\''; then" { ready = NR }
		END {
			if (access_ready && grow && ready)
				print access_ready "|" grow "|" ready
			else
				exit 1
		}
	' "$guest_root/usr/local/libexec/ajo/first-boot"
) || fail 'cannot inspect sealed image first-boot ordering'
IFS='|' read -r access_ready_line grow_line ready_line <<EOF
$first_boot_order
EOF
if [ "$access_ready_line" -ge "$grow_line" ] ||
	[ "$grow_line" -ge "$ready_line" ]
then
	fail 'sealed image does not order access-ready before grow before host-ready'
fi
post_access_degrade_body=$(function_body degrade_after_access) ||
	fail 'cannot inspect sealed image post-access degradation'
printf '%s\n' "$post_access_degrade_body" |
	grep -Eq '^[[:space:]]*exit[[:space:]]+0$' ||
	fail 'sealed image storage degradation would prevent sshd from starting'
grep -Fqx 'iface eth0 inet dhcp' "$guest_root/etc/network/interfaces" ||
	fail 'sealed image omitted eth0 DHCP'
grep -Fqx 'ajo-server' "$guest_root/etc/hostname" ||
	fail 'sealed image hostname is invalid'
[ "$(grep -Fxc 'ttyS0' "$guest_root/etc/securetty")" -eq 1 ] ||
	fail 'sealed image securetty entry is not idempotent'
serial_getty='ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100'
if [ "$(grep -c '^ttyS0:' "$guest_root/etc/inittab")" -ne 1 ] ||
	! grep -Fqx "$serial_getty" "$guest_root/etc/inittab"
then
	fail 'sealed image serial getty is not idempotent'
fi
grep -Fqx 'sshd_disable_keygen=yes' "$guest_root/etc/conf.d/sshd" ||
	fail 'sealed image permits SSH host key generation'
grep -Fqx 'rc_need="ajo-first-boot"' "$guest_root/etc/conf.d/sshd" ||
	fail 'sealed image permits sshd to precede first boot'
for sshd_directive in \
	'PermitRootLogin no' \
	'PasswordAuthentication no' \
	'KbdInteractiveAuthentication no' \
	'ChallengeResponseAuthentication no' \
	'HostKey /etc/ssh/ssh_host_ed25519_key'
do
	[ "$(grep -Fxc "$sshd_directive" \
		"$guest_root/etc/ssh/sshd_config")" -eq 1 ] ||
		fail "sealed image SSH directive is invalid: $sshd_directive"
done
# net is required, not merely used: IMDS supplies the Owner key, so a boot
# without a lease must wait rather than reach access-ready with no key.
grep -Eq '^[[:space:]]*need[[:space:]]+root[[:space:]]+dev[[:space:]]+localmount[[:space:]]+net$' \
	"$guest_root/etc/init.d/ajo-first-boot" ||
	fail 'sealed image first-boot service has invalid required dependencies'
grep -Eq '^[[:space:]]*before[[:space:]]+sshd$' \
	"$guest_root/etc/init.d/ajo-first-boot" ||
	fail 'sealed image first-boot service does not precede sshd'

for runlevel_service in \
	sysinit:devfs \
	sysinit:mdev \
	boot:modules \
	boot:sysctl \
	boot:bootmisc \
	boot:syslog \
	boot:hostname \
	default:networking \
	default:ajo-first-boot \
	default:sshd \
	shutdown:killprocs \
	shutdown:mount-ro
do
	runlevel_name=${runlevel_service%%:*}
	service_name=${runlevel_service#*:}
	service_link=$guest_root/etc/runlevels/$runlevel_name/$service_name
	[ "$(readlink "$service_link")" = "/etc/init.d/$service_name" ] ||
		fail "sealed image runlevel link is invalid: $runlevel_service"
done
link_count=$(find "$guest_root/etc/runlevels" -type l -print |
	wc -l | awk '{ print $1 }') ||
	fail 'cannot count sealed image runlevel links'
[ "$link_count" -eq 12 ] ||
	fail 'sealed image enabled an unexpected OpenRC service'
for prohibited_service in nginx podman; do
	prohibited_link=$guest_root/etc/runlevels/default/$prohibited_service
	if [ -e "$prohibited_link" ] || [ -L "$prohibited_link" ]; then
		fail "sealed image enabled prohibited service: $prohibited_service"
	fi
done

grep -Fqx 'ajo-ops:x:1000:1000::/home/ajo-ops:/bin/ash' \
	"$guest_root/etc/passwd" ||
	fail 'sealed image operator password record is invalid'
grep -Fqx 'ajo-ops:x:1000:' "$guest_root/etc/group" ||
	fail 'sealed image operator group record is invalid'
grep -Fqx 'ajo-ops:*:::::::' "$guest_root/etc/shadow" ||
	fail 'sealed image operator shadow record is invalid'
operator_home_state=$(stat -c '%u:%g:%a' \
	"$guest_root/home/ajo-ops") ||
	fail 'cannot inspect sealed image operator home'
[ "$operator_home_state" = '1000:1000:700' ] ||
	fail 'sealed image operator home is invalid'
operator_ssh_state=$(stat -c '%u:%g:%a' \
	"$guest_root/home/ajo-ops/.ssh") ||
	fail 'cannot inspect sealed image operator SSH directory'
[ "$operator_ssh_state" = '1000:1000:700' ] ||
	fail 'sealed image operator SSH directory is invalid'
[ -z "$(find "$guest_root/home/ajo-ops/.ssh" -mindepth 1 \
	-maxdepth 1 -print -quit)" ] ||
	fail 'sealed image operator SSH directory is not empty'
grep -Fqx 'permit nopass ajo-ops as root' "$guest_root/etc/doas.conf" ||
	fail 'sealed image operator doas rule is invalid'
run_image_function inspect_operator_account \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image operator inspection rejected the valid fixture'

: > "$guest_root/home/ajo-ops/.ssh/authorized_keys"
set +e
run_image_function inspect_operator_account \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed image operator inspection accepted baked authorized_keys'
grep -Fq 'guest ajo-ops account contains baked authorized_keys' \
	"$stderr_file" ||
	fail 'sealed image operator inspection emitted the wrong error'
rm "$guest_root/home/ajo-ops/.ssh/authorized_keys"

rm "$guest_root/etc/init.d/networking"
set +e
run_image_function configure_boot_access \
	> "$stdout_file" 2> "$stderr_file"
configure_status=$?
set -e
[ "$configure_status" -eq 1 ] ||
	fail 'sealed image boot wiring accepted a missing networking service'
grep -Fq 'required OpenRC service is missing: /etc/init.d/networking' \
	"$stderr_file" ||
	fail 'sealed image boot wiring emitted the wrong missing-service error'

grep -Fq "printf 'host_contract_ready\\ttrue\\n'" "$image_subject" ||
	fail 'sealed image changed the host contract readiness declaration'
log 'sealed image boot wiring tests passed'
