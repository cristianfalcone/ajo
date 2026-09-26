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
subject=$script_dir/../src/build.sh
image_subject=$script_dir/../src/providers/digitalocean.sh
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P)
guest_subject=$repo_root/src/guest/first-boot.sh

[ -f "$subject" ] || fail 'build.sh is missing'
[ -f "$image_subject" ] || fail 'src/providers/digitalocean.sh is missing'
for required_command in \
	awk cat chmod chown chroot cp cpio find flock git grep gzip ln mkdir mkfifo mktemp mv pwd \
	readlink rm sed sh sort stat wc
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
	' "${2:-$image_subject}"
}

for contract_function in identify_builder_environment validate_preflight; do
	contract_body=$(function_body "$contract_function") ||
		fail "cannot inspect $contract_function"
	printf '%s\n' "$contract_body" |
		grep -Eq '(^|[[:space:]])git([[:space:]\\]|$)' ||
		fail "$contract_function omits Git from the builder contract"
done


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
mkdir -p "$fixture/src" "$outside"
cp "$subject" "$fixture/src/build.sh"
chmod 0755 "$fixture/src/build.sh"

mkdir -p "$fixture/src/providers"
cat > "$fixture/src/image.sh" <<'EOF'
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
chmod 0755 "$fixture/src/image.sh"

stdout_file=$test_root/stdout
stderr_file=$test_root/stderr

run_build() {
	set +e
	(
		CDPATH='' cd -- "$outside"
		"$fixture/src/build.sh" "$@"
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

# The frozen AWS, Azure and GCP profiles were removed rather than repaired: they
# fetched provider user-data and executed it as root, and baked reusable SSH host
# keys into every image, which are floor rows A1 and A2 respectively. Nothing
# tested them and only build.sh reached them.
#
# This is here so they cannot come back by accident. A second profile is welcome
# when L13 fires; it will be written against the sealed builder, not restored
# from what used to be under providers/.
for retired_provider in aws azure gcp all; do
	run_build "$retired_provider"
	[ "$build_status" -eq 2 ] ||
		fail "build.sh accepted a retired provider: $retired_provider"
	grep -Fq '[ajo] [error] unknown provider: expected digitalocean' \
		"$stderr_file" ||
		fail "build.sh rejected $retired_provider for the wrong reason"
done
grep -Eq 'aws|azure|gcp' "$fixture/src/build.sh" &&
	fail 'build.sh still names a retired provider'
log 'retired providers rejected'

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
		"$fixture/src/build.sh" digitalocean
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

# Provenance from git: with the source root committed clean, the build derives
# commit, tree, and epoch from HEAD. The source root is the parent of src/,
# not src/ itself -- the distinction a flat-layout assumption gets wrong, and
# nothing below exercises it if this block goes quiet.
git -C "$fixture" init -q
git -C "$fixture" add -A
git -C "$fixture" -c user.email=fixture@test -c user.name=fixture \
	commit -qm fixture
fixture_commit=$(git -C "$fixture" rev-parse HEAD)
fixture_tree=$(git -C "$fixture" rev-parse 'HEAD^{tree}')
fixture_epoch=$(git -C "$fixture" show -s --format=%ct HEAD)
run_build digitalocean
[ "$build_status" -eq 0 ] || fail 'git-verified build failed'
grep -Fqx 'provenance=git-verified' "$stdout_file" ||
	fail 'committed source was not verified from git'
grep -Fqx "commit=$fixture_commit" "$stdout_file" ||
	fail 'git-verified commit was not derived from HEAD'
grep -Fqx "tree=$fixture_tree" "$stdout_file" ||
	fail 'git-verified tree was not derived from HEAD'
grep -Fqx "epoch=$fixture_epoch" "$stdout_file" ||
	fail 'git-verified epoch was not derived from the commit'

printf 'dirt\n' > "$fixture/dirty"
run_build digitalocean
[ "$build_status" -eq 1 ] || fail 'dirty source did not fail'
grep -Fq 'source must be fully committed' "$stderr_file" ||
	fail 'dirty source emitted the wrong error'
rm -f "$fixture/dirty"

log 'git provenance tests passed'

image_library=$image_subject

inspect_root_body=$(function_body inspect_root) ||
	fail 'cannot inspect the sealed root assertion'
printf '%s\n' "$inspect_root_body" |
	grep -Fq 'inspect_guest_directories' ||
	fail 'sealed root inspection omits the guest directory assertion'
for root_assertion in \
	inspect_rootless_id_maps \
	inspect_guest_modules \
	inspect_metadata_route \
	inspect_ingress \
	inspect_openrc_cgroup_mode \
	inspect_shared_root_mount \
	inspect_root_quota \
	inspect_initramfs_quota
do
	printf '%s\n' "$inspect_root_body" |
		grep -Fq "$root_assertion" ||
		fail "sealed root inspection omits $root_assertion"
done
printf '%s\n' "$inspect_root_body" |
	grep -Fq 'usr/local/libexec/ajo/security-update' ||
	fail 'sealed root inspection omits the security update helper'
configure_root_body=$(function_body configure_root) ||
	fail 'cannot inspect the sealed root configurator'
printf '%s\n' "$configure_root_body" |
	grep -Fq 'configure_root_initramfs' ||
	fail 'sealed root configuration does not regenerate a quota-aware initramfs'

guest_root=$test_root/guest
mkdir -p \
	"$test_root/work" \
	"$guest_root/boot" \
	"$guest_root/etc/apk/keys" \
	"$guest_root/etc/conf.d" \
	"$guest_root/etc/crontabs" \
	"$guest_root/etc/doas.d" \
	"$guest_root/etc/init.d" \
	"$guest_root/etc/local.d" \
	"$guest_root/etc/network" \
	"$guest_root/etc/nginx/http.d" \
	"$guest_root/etc/periodic/daily" \
	"$guest_root/etc/runlevels/default" \
	"$guest_root/etc/ssh" \
	"$guest_root/home" \
	"$guest_root/root" \
	"$guest_root/usr/local" \
	"$guest_root/usr/sbin" \
	"$guest_root/var/lib"
# Alpine's nginx package owns the main-context and events-context skeleton.
# The sealed image keeps that skeleton but pins the shared ingress FD budget,
# so the fixture has to carry the two shipped seams the configurator edits.
printf '%s\n' \
	'user nginx;' \
	'worker_processes auto;' \
	'events {' \
	'	worker_connections 1024;' \
	'}' \
	'http {' \
	'	include /etc/nginx/http.d/*.conf;' \
	'}' > "$guest_root/etc/nginx/nginx.conf"
chmod 0644 "$guest_root/etc/nginx/nginx.conf"
# The seal refuses to build unless these exist, because the only symptom of a
# wrong path was a booted host degrading with metadata_route_seal_failed.
for seal_binary in iptables iptables-save nginx; do
	: > "$guest_root/usr/sbin/$seal_binary"
	chmod 0755 "$guest_root/usr/sbin/$seal_binary"
done
mkdir -p "$guest_root/usr/bin" "$guest_root/usr/local/libexec/ajo"
: > "$guest_root/usr/bin/acme-client"
chmod 0755 "$guest_root/usr/bin/acme-client"
printf 'root:x:0:0:root:/root:/bin/ash\n' > "$guest_root/etc/passwd"
printf 'root:x:0:\n' > "$guest_root/etc/group"
printf 'root:!:::::::\n' > "$guest_root/etc/shadow"
printf '' > "$guest_root/etc/subuid"
printf '' > "$guest_root/etc/subgid"
printf '%s\n' \
	'#rc_cgroup_mode="unified"' \
	'rc_cgroup_mode="legacy"' \
	' rc_cgroup_mode = "hybrid"' > "$guest_root/etc/rc.conf"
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
	'AllowTcpForwarding no' \
	'Subsystem sftp internal-sftp' > "$guest_root/etc/ssh/sshd_config"
printf 'old=yes\n' > "$guest_root/etc/conf.d/sshd"
for service_name in \
	devfs mdev cgroups modules sysctl bootmisc syslog hostname local networking \
	iptables killprocs mount-ro sshd nginx crond ntpd
do
	: > "$guest_root/etc/init.d/$service_name"
	chmod 0755 "$guest_root/etc/init.d/$service_name"
done
for prohibited_service in sshd nginx podman; do
	ln -s "/etc/init.d/$prohibited_service" \
		"$guest_root/etc/runlevels/default/$prohibited_service"
done

deployment_ownership=$test_root/deployment-ownership.tsv
: > "$deployment_ownership"

real_chown=$(command -v chown) ||
	fail 'cannot locate the real chown command'
real_chroot=$(command -v chroot) ||
	fail 'cannot locate the real chroot command'
real_stat=$(command -v stat) ||
	fail 'cannot locate the real stat command'
chown() {
	# Wiring runs without root. Record the new ownership requests so omitting
	# or changing chown cannot pass merely because the fixture already has UID1000.
	if [ "$#" -eq 2 ]; then
		case $2 in
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/domains")
				case $1 in 0:0 | 1000:1000) ;; *) return 1 ;; esac
				printf '%s\t%s\n' "$1" "$2" >> "$deployment_ownership" || return 1
				return 0
				;;
			"$AJO_TEST_GUEST_ROOT/etc/nginx/ajo-admin-uploads.conf" | \
			"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-deploy" | \
			"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-env" | \
			"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-import" | \
			"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-domain" | \
			"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/domain" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-domains" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-origins" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/domains/results" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-state/domains")
				[ "$1" = '0:0' ] || return 1
				printf '%s\t%s\n' "$1" "$2" >> "$deployment_ownership" || return 1
				return 0
				;;
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/deploy" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/deploy/journals" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/deploy/results" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/deploy/env" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/config" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/config/private" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/config/requests" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/config/views" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-ops/config/results" | \
			"$AJO_TEST_GUEST_ROOT/var/lib/ajo-deploy")
				[ "$1" = '1000:1000' ] || return 1
				printf '%s\t%s\n' "$1" "$2" >> "$deployment_ownership" || return 1
				# Same-UID directory ownership remains a real operation below.
				;;
		esac
	fi
	if [ "$#" -eq 2 ] && [ "$1" = '0:0' ]; then
		case $2 in
			"$AJO_TEST_GUEST_ROOT/etc/nginx/nginx.conf.ajo" | \
			"$AJO_TEST_GUEST_ROOT/etc/mkinitfs/features.d/ajo-root.modules" | \
			"$AJO_TEST_GUEST_ROOT/etc/mkinitfs/.mkinitfs.conf.ajo" | \
				"$AJO_TEST_GUEST_ROOT/etc/ajo-resource-limits.conf" | \
			"$AJO_TEST_GUEST_ROOT/etc/subuid" | \
				"$AJO_TEST_GUEST_ROOT/etc/subgid" | \
				"$AJO_TEST_GUEST_ROOT/etc/local.d/mount-rshared.start" | \
				"$AJO_TEST_GUEST_ROOT/etc/local.d/podman-run.start" | \
				"$AJO_TEST_GUEST_ROOT/etc/local.d/restart-apps.start" | \
				"$AJO_TEST_GUEST_ROOT/etc/modules" | \
				"$AJO_TEST_GUEST_ROOT/etc/iptables/rules-save" | \
				"$AJO_TEST_GUEST_ROOT/etc/nginx/http.d/00-default.conf" | \
				"$AJO_TEST_GUEST_ROOT/etc/nginx/http.d/01-connection-limits.conf" | \
				"$AJO_TEST_GUEST_ROOT/etc/conf.d/nginx" | \
				"$AJO_TEST_GUEST_ROOT/etc/conf.d/ntpd" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/renew-cert" | \
				"$AJO_TEST_GUEST_ROOT/etc/periodic/daily/ajo-renew-cert" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/security-check" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/security-update" | \
				"$AJO_TEST_GUEST_ROOT/etc/periodic/daily/ajo-security-check" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/apps-projection" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/projection.sh" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/boot-record.sh" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/data-projection" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/images-projection" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/port-claim" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-vhost" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-launch" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-resume" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/backup-connect" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/backup-kit" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-boundary" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/ops-agent" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/contain-apps" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/backup-apps" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/app-restore" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/port-release" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/preview-sweep" | \
				"$AJO_TEST_GUEST_ROOT/etc/periodic/daily/ajo-preview-sweep" | \
				"$AJO_TEST_GUEST_ROOT/etc/crontabs/root" | \
				"$AJO_TEST_GUEST_ROOT/etc/crontabs/ajo-ops")
				return 0
				;;
		esac
	fi
	"$real_chown" "$@"
}

chroot() {
	if [ "$AJO_TEST_MKINITFS" = true ]; then
		[ "$#" -eq 3 ] &&
			[ "$1" = "$AJO_TEST_GUEST_ROOT" ] &&
			[ "$2" = /sbin/mkinitfs ] || return 1
		printf '%s\n' "$3" > "$test_root/mkinitfs.kernel"
		return 0
	fi
	"$real_chroot" "$@"
}

stat() {
	if [ "$#" -eq 4 ] &&
		[ "$1" = '-c' ] &&
		[ "$2" = '%u:%g:%a' ] &&
		[ "$3" = '--' ]; then
		case $4 in
			"$AJO_TEST_GUEST_ROOT/etc/nginx/ajo-admin-uploads.conf" | \
			"$AJO_TEST_GUEST_ROOT/etc/nginx/nginx.conf" | \
			"$AJO_TEST_GUEST_ROOT/etc/mkinitfs/features.d/ajo-root.modules" | \
			"$AJO_TEST_GUEST_ROOT/etc/mkinitfs/mkinitfs.conf" | \
			"$AJO_TEST_GUEST_ROOT/etc/subuid" | \
				"$AJO_TEST_GUEST_ROOT/etc/subgid" | \
				"$AJO_TEST_GUEST_ROOT/etc/local.d/mount-rshared.start" | \
				"$AJO_TEST_GUEST_ROOT/etc/local.d/podman-run.start" | \
				"$AJO_TEST_GUEST_ROOT/etc/local.d/restart-apps.start" | \
				"$AJO_TEST_GUEST_ROOT/etc/modules" | \
				"$AJO_TEST_GUEST_ROOT/etc/iptables/rules-save" | \
				"$AJO_TEST_GUEST_ROOT/etc/nginx/http.d/00-default.conf" | \
				"$AJO_TEST_GUEST_ROOT/etc/nginx/http.d/01-connection-limits.conf" | \
				"$AJO_TEST_GUEST_ROOT/etc/conf.d/nginx" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/renew-cert" | \
				"$AJO_TEST_GUEST_ROOT/etc/periodic/daily/ajo-renew-cert" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/security-check" | \
				"$AJO_TEST_GUEST_ROOT/usr/local/libexec/ajo/security-update" | \
				"$AJO_TEST_GUEST_ROOT/etc/periodic/daily/ajo-security-check")
				file_mode=$("$real_stat" -c '%a' -- "$4") ||
					return 1
				printf '%s:%s\n' "$AJO_TEST_FILE_OWNER" "$file_mode"
				return 0
				;;
		esac
	fi
	"$real_stat" "$@"
}

AJO_TEST_GUEST_ROOT=$guest_root
AJO_TEST_FILE_OWNER=0:0
AJO_TEST_MKINITFS=false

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
		# shellcheck disable=SC2034
		source_date_epoch=1234567890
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

assert_owner() {
	owner_path=$1
	expected_owner=$2
	observed_owner=$(stat -c '%u:%g' -- "$owner_path") ||
		fail "cannot inspect fixture ownership: $owner_path"
	[ "$observed_owner" = "$expected_owner" ] ||
		fail "fixture ownership is invalid: $owner_path"
}

assert_mode "$guest_root" 755
assert_mode "$guest_root/etc" 755
assert_mode "$guest_root/etc/apk" 755
assert_mode "$guest_root/etc/apk/keys" 755
assert_mode "$guest_root/etc/ssh" 755
assert_mode "$guest_root/etc/init.d" 755
assert_mode "$guest_root/etc/conf.d" 755
assert_mode "$guest_root/etc/local.d" 755
assert_mode "$guest_root/etc/runlevels" 755
assert_mode "$guest_root/etc/doas.d" 755
assert_mode "$guest_root/usr/local/libexec" 755
assert_mode "$guest_root/usr/local/libexec/ajo" 755
assert_mode "$guest_root/var/lib/ajo" 700
assert_mode "$guest_root/var/lib/ajo-state" 755
assert_mode "$guest_root/var/lib/ajo-state/apps" 755
assert_mode "$guest_root/var/lib/ajo-state/bkp" 755
assert_mode "$guest_root/var/lib/ajo-data" 755
assert_mode "$guest_root/var/lib/ajo-bkp" 700
assert_mode "$guest_root/var/lib/ajo-logs" 755
assert_owner "$guest_root/var/lib/ajo-state/bkp" 1000:1000
assert_owner "$guest_root/var/lib/ajo-bkp" 1000:1000
assert_mode "$guest_root/usr/local/libexec/ajo/apps-projection" 755
assert_mode "$guest_root/usr/local/libexec/ajo/projection.sh" 644
cmp -s "$repo_root/src/guest/projection.sh" "$guest_root/usr/local/libexec/ajo/projection.sh" ||
	fail 'installed projection library differs from source'
assert_mode "$guest_root/etc/crontabs/ajo-ops" 600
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
assert_mode "$guest_root/etc/subuid" 644
assert_mode "$guest_root/etc/subgid" 644
assert_mode "$guest_root/etc/modules" 644
assert_mode "$guest_root/etc/iptables/rules-save" 644
assert_mode "$guest_root/etc/rc.conf" 644
assert_mode "$guest_root/etc/local.d/mount-rshared.start" 755
assert_mode "$guest_root/etc/doas.conf" 400
# The ACME client renews certificates over HTTP-01 against the nginx that is
# already running -- it opens no listener of its own, which is what keeps
# "only nginx listens publicly" literally true. Its three dependencies (musl,
# libcrypto3, libssl3) were already pinned when it entered the closure.
grep -Fq 'usr/bin/acme-client' "$image_subject" ||
	fail 'sealed image does not require the ACME client to be present'
grep -Fqx 'acme-client' "$script_dir/../src/providers/digitalocean.conf" ||
	fail 'the profile roots no longer declare the ACME client as a direct package'
grep -Fq 'root	acme-client	' "$script_dir/../src/inputs.lock" ||
	fail 'inputs.lock no longer pins the ACME client'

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
state_contract_library=$guest_root/usr/local/libexec/ajo/boot-record.sh
[ -s "$state_contract_library" ] || fail 'installed boot record module is missing'
state_fixture=$test_root/host.tsv
(
	# shellcheck source=/dev/null
	. "$state_contract_library"
	receipt_result=ready
	host_key_fingerprint=SHA256:test
	dmi_vendor=DigitalOcean
	applied_hostname=app.example
	authorized_key_count=2
	growth_occurred=yes
	filesystem_size_bytes=1048576
	receipt_reason=
	: "$receipt_result" "$host_key_fingerprint" "$dmi_vendor" \
		"$applied_hostname" "$authorized_key_count" "$growth_occurred" \
		"$filesystem_size_bytes" "$receipt_reason"
	write_state_content > "$state_fixture"
	validate_state "$state_fixture"
) || fail 'sealed image host-state contract rejected a valid projection'
awk '
	NR == 1 { valid = $0 == "schema\tajo.hostimage.state/v1" }
	NR == 2 { valid = valid && $0 == "result\tready" }
	NR == 3 { valid = valid && $0 == "host_key_type\tssh-ed25519" }
	NR == 4 {
		valid = valid && $0 == "host_key_fingerprint\tSHA256:test"
	}
	NR == 5 { valid = valid && $0 == "dmi_vendor\tDigitalOcean" }
	NR == 6 { valid = valid && $0 == "hostname\tapp.example" }
	NR == 7 { valid = valid && $0 == "authorized_key_count\t2" }
	NR == 8 { valid = valid && $0 == "growth_occurred\tyes" }
	NR == 9 {
		valid = valid && $0 == "filesystem_size_bytes\t1048576"
	}
	NR == 10 { valid = valid && $0 == "reason\t" }
	END { exit NR == 10 && valid ? 0 : 1 }
' "$state_fixture" ||
	fail 'sealed image host-state projection does not match its ten-line schema'
if grep -Eq '^(machine_id|instance_id)	' "$state_fixture"; then
	fail 'sealed image host-state projection contains private identity'
fi
set +e
(
	# shellcheck source=/dev/null
	. "$state_contract_library"
	receipt_result=ready
	host_key_fingerprint=SHA256:test
	dmi_vendor=DigitalOcean
	applied_hostname=app.example
	authorized_key_count=2
	growth_occurred=unavailable
	filesystem_size_bytes=unavailable
	receipt_reason=
	: "$receipt_result" "$host_key_fingerprint" "$dmi_vendor" \
		"$applied_hostname" "$authorized_key_count" "$growth_occurred" \
		"$filesystem_size_bytes" "$receipt_reason"
	write_state_content > "$state_fixture"
	validate_state "$state_fixture"
)
state_validation_status=$?
set -e
[ "$state_validation_status" -eq 1 ] ||
	fail 'sealed image host-state validator accepted unavailable ready storage'
atomic_write_body=$(function_body atomic_write "$guest_subject") ||
	fail 'cannot inspect sealed image atomic host-state publication'
# Source tokens, matched literally against the shipped function body. The single
# quotes are the point: these must reach grep -F unexpanded.
# shellcheck disable=SC2016
for state_atomic_contract in \
	'atomic_target=$state_path' \
	'atomic_parent=/var/lib/ajo-state' \
	'atomic_mode=0644' \
	'atomic_owner=0:0' \
	"atomic_parent_state='0:0:755:directory'" \
	'write_state_content > "$atomic_temp"' \
	'validate_state "$atomic_temp"' \
	'state) validate_state "$atomic_target" ;;'
do
	printf '%s\n' "$atomic_write_body" |
		grep -Fq "$state_atomic_contract" ||
		fail "sealed image atomic host-state contract omits: $state_atomic_contract"
done
# Floor row B3, the eight steps. It says outright that rename atomicity comes
# from the kernel and not from this code, so what is verifiable here is the
# structure plus a digest round-trip -- and that is what follows.
#
# The primitive is one prologue and TWO bodies: host_key branches off and returns
# before the common tail, with its own keygen, two files and a rollback. A test
# written from the eight steps alone would cover five kinds and skip the riskiest
# one, so both are checked.
atomic_case_labels() {
	printf '%s\n' "$atomic_write_body" | awk -v want="$1" '
		$0 == "\tcase $atomic_kind in" { block++; inside = 1; next }
		inside && $0 == "\tesac" { inside = 0; next }
		inside && block == want && /^\t\t[a-z_*|]+\)/ {
			label = $0
			sub(/^\t\t/, "", label)
			sub(/\).*/, "", label)
			printf "%s%s", separator, label
			separator = " "
		}
		END { printf "\n" }
	'
}
# The dispatcher decides everything a kind gets. The other three blocks are where
# a seventh kind would silently lose its content writer or -- worse -- its
# validator and publish unchecked, which is the one mistake here that no runtime
# check downstream would catch.
[ "$(atomic_case_labels 1)" = \
	'machine_id host_key hostname authorized_keys receipt state *' ] ||
	fail 'sealed image atomic primitive dispatches an unexpected set of kinds'
for atomic_block in 2 3 4; do
	[ "$(atomic_case_labels "$atomic_block")" = \
		'machine_id hostname authorized_keys receipt state' ] ||
		fail "sealed image atomic primitive case block $atomic_block does not cover every kind"
done

atomic_tail_start=$(printf '%s\n' "$atomic_write_body" |
	awk '$0 == "\t\treturn 0" { print NR + 1; exit }') ||
	fail 'cannot locate the sealed image atomic common tail'
[ -n "$atomic_tail_start" ] ||
	fail 'sealed image atomic primitive has no host-key early return'

atomic_marker() {
	atomic_marker_line=$(printf '%s\n' "$atomic_write_body" |
		awk -v marker="$1" -v from="$2" -v upto="$3" '
			NR >= from && (upto == 0 || NR < upto) &&
				index($0, marker) { print NR; exit }
		')
	[ -n "$atomic_marker_line" ] ||
		fail "sealed image atomic primitive omits: $1"
	printf '%s\n' "$atomic_marker_line"
}

# The common tail, in the order the eight steps require. Ordering is the whole
# point: a digest taken after the rename proves nothing, and a rename that
# precedes the validator publishes whatever was written.
# shellcheck disable=SC2016
atomic_step_digest=$(atomic_marker 'atomic_digest=$(file_digest "$atomic_temp")' \
	"$atomic_tail_start" 0)
# shellcheck disable=SC2016
atomic_step_state=$(atomic_marker '[ "$atomic_state" = "$atomic_owner:${atomic_mode#0}:regular file" ]' \
	"$atomic_tail_start" 0)
# shellcheck disable=SC2016
atomic_step_sync_temp=$(atomic_marker 'busybox sync "$atomic_temp"' \
	"$atomic_tail_start" 0)
# shellcheck disable=SC2016
atomic_step_rename=$(atomic_marker 'busybox mv -f -- "$atomic_temp" "$atomic_target"' \
	"$atomic_tail_start" 0)
# shellcheck disable=SC2016
atomic_step_sync_parent=$(atomic_marker 'busybox sync "$atomic_parent"' \
	"$atomic_step_rename" 0)
# shellcheck disable=SC2016
atomic_step_reread=$(atomic_marker 'published_digest=$(file_digest "$atomic_target")' \
	"$atomic_tail_start" 0)
# shellcheck disable=SC2016
atomic_step_compare=$(atomic_marker '[ "$published_digest" = "$atomic_digest" ]' \
	"$atomic_tail_start" 0)
[ "$atomic_step_digest" -lt "$atomic_step_state" ] &&
	[ "$atomic_step_state" -lt "$atomic_step_sync_temp" ] &&
	[ "$atomic_step_sync_temp" -lt "$atomic_step_rename" ] &&
	[ "$atomic_step_rename" -lt "$atomic_step_sync_parent" ] &&
	[ "$atomic_step_sync_parent" -lt "$atomic_step_reread" ] &&
	[ "$atomic_step_reread" -lt "$atomic_step_compare" ] ||
	fail 'sealed image atomic primitive performs the eight steps out of order'

# The host-key body. It publishes the public half first on purpose: an interrupted
# publish then leaves a public key with no private one, and the prologue refuses
# to run again while either exists, so the host fails closed instead of booting
# with a key nobody can prove it owns.
# shellcheck disable=SC2016
atomic_key_validate=$(atomic_marker 'validate_host_key_pair "$atomic_temp" "$atomic_public_temp"' \
	1 "$atomic_tail_start")
# shellcheck disable=SC2016
atomic_key_publish_public=$(atomic_marker 'busybox mv -f -- "$atomic_public_temp" "$host_public_path"' \
	1 "$atomic_tail_start")
# shellcheck disable=SC2016
atomic_key_publish_private=$(atomic_marker 'busybox mv -f -- "$atomic_temp" "$host_key_path"' \
	1 "$atomic_tail_start")
# shellcheck disable=SC2016
atomic_key_compare=$(atomic_marker '[ "$published_private_digest" != "$new_private_digest" ]' \
	1 "$atomic_tail_start")
[ "$atomic_key_validate" -lt "$atomic_key_publish_public" ] &&
	[ "$atomic_key_publish_public" -lt "$atomic_key_publish_private" ] &&
	[ "$atomic_key_publish_private" -lt "$atomic_key_compare" ] ||
	fail 'sealed image atomic host-key body publishes before it validates'

# Once the public half is on disk, every failure has to undo it. A bare return
# there is how a host ends up with a public key whose private half was thrown
# away -- and the prologue would then refuse to ever regenerate it.
#
# The region starts at the assignment that clears the temp, not at the rename:
# the rename's own failure branch discards temps and returns, correctly, because
# nothing was published yet.
# shellcheck disable=SC2016
atomic_key_published=$(atomic_marker 'atomic_public_temp=' \
	"$atomic_key_publish_public" "$atomic_tail_start")
printf '%s\n' "$atomic_write_body" |
	awk -v from="$atomic_key_published" -v upto="$atomic_tail_start" '
		NR < from || NR >= upto { next }
		index($0, "remove_new_host_key") { rolled_back = NR }
		$0 ~ /^[\t ]*return 1$/ {
			if (rolled_back < NR - 3) {
				bare = NR
				exit
			}
		}
		END { exit bare ? 1 : 0 }
	' ||
	fail 'sealed image atomic host-key body can fail after publishing without rolling back'

publish_receipt_body=$(function_body publish_receipt "$guest_subject") ||
	fail 'cannot inspect sealed image receipt publication'
printf '%s\n' "$publish_receipt_body" |
	awk '
		index($0, "atomic_write receipt || return 1") {
			receipt_line = NR
			receipt_count++
		}
		index($0, "atomic_write state") {
			state_line = NR
			state_count++
		}
		END {
			exit receipt_count == 1 && state_count == 1 &&
				receipt_line < state_line ? 0 : 1
		}
	' || fail 'sealed image does not publish the private receipt before host state'
guest_directory_body=$(function_body inspect_guest_directories) ||
	fail 'cannot inspect sealed image guest directory contract'
# Another literal source token; it must not expand here either.
# shellcheck disable=SC2016
printf '%s\n' "$guest_directory_body" |
	grep -Fq \
		'inspect_guest_directory "$mount_dir/var/lib/ajo-state" 0755 0:0' ||
	fail 'sealed image inspection omits the public host-state directory'
for backup_coordinator_directory_contract in \
	"inspect_guest_directory \"\$mount_dir/var/lib/ajo-state/bkp\" 0755 1000:1000" \
	"inspect_guest_directory \"\$mount_dir/var/lib/ajo-bkp\" 0700 1000:1000"
do
	printf '%s\n' "$guest_directory_body" |
		grep -Fq "$backup_coordinator_directory_contract" ||
		fail "sealed image inspection omits: $backup_coordinator_directory_contract"
done
first_boot_order=$(
	awk '
		index($0, "[ajo] access-ready") { access_ready = NR }
		$0 == "if ! grow_root_filesystem; then" { grow = NR }
		index($0, "app-boundary initialize") { boundaries = NR }
		$0 == "if ! publish_receipt ready '\'''\''; then" { ready = NR }
		END {
			if (access_ready && grow && boundaries && ready)
				print access_ready "|" grow "|" boundaries "|" ready
			else
				exit 1
		}
	' "$guest_root/usr/local/libexec/ajo/first-boot"
) || fail 'cannot inspect sealed image first-boot ordering'
IFS='|' read -r access_ready_line grow_line boundaries_line ready_line <<EOF
$first_boot_order
EOF
if [ "$access_ready_line" -ge "$grow_line" ] ||
	[ "$grow_line" -ge "$boundaries_line" ] ||
	[ "$boundaries_line" -ge "$ready_line" ]
then
	fail 'sealed image does not order access-ready before grow, boundaries and host-ready'
fi
post_access_degrade_body=$(function_body degrade_after_access "$guest_subject") ||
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
grep -Fqx '#rc_cgroup_mode="unified"' "$guest_root/etc/rc.conf" ||
	fail 'sealed image discarded the commented OpenRC cgroup sample'
[ "$(grep -Ec '^[[:space:]]*rc_cgroup_mode[[:space:]]*=' \
	"$guest_root/etc/rc.conf")" -eq 1 ] ||
	fail 'sealed image left duplicate OpenRC cgroup mode directives'
grep -Fqx 'rc_cgroup_mode="unified"' "$guest_root/etc/rc.conf" ||
	fail 'sealed image did not select unified cgroups'
# AllowTcpForwarding is in the fixture as Alpine ships it -- `no` -- because
# that inherited line is exactly what a live session found deciding access
# policy on a real Droplet: the tunnel the admin documents was refused until
# the build started owning the directive. `local` is the tunnel direction and
# nothing else; PermitOpen pins its one destination to the proxied App port.
for sshd_directive in \
	'PermitRootLogin no' \
	'PasswordAuthentication no' \
	'KbdInteractiveAuthentication no' \
	'ChallengeResponseAuthentication no' \
	'HostKey /etc/ssh/ssh_host_ed25519_key' \
	'AllowTcpForwarding local' \
	'PermitOpen 127.0.0.1:8080'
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
	sysinit:cgroups \
	boot:modules \
	boot:sysctl \
	boot:bootmisc \
	boot:syslog \
	boot:hostname \
	boot:iptables \
	default:local \
	default:networking \
	default:ajo-first-boot \
	default:sshd \
	default:nginx \
	default:crond \
	default:ntpd \
	default:ajo-ops-agent \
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
[ "$link_count" -eq 19 ] ||
	fail 'sealed image enabled an unexpected OpenRC service'
# nginx is no longer prohibited: it is enabled behind rc_need="ajo-first-boot",
# so OpenRC starts it only after first boot rendered a vhost and `nginx -t`
# passed. Podman stays out -- it is used daemonless.
grep -Fqx 'rc_need="ajo-first-boot"' "$guest_root/etc/conf.d/nginx" ||
	fail 'sealed image starts nginx without waiting for first boot'
prohibited_link=$guest_root/etc/runlevels/default/podman
if [ -e "$prohibited_link" ] || [ -L "$prohibited_link" ]; then
	fail 'sealed image enabled prohibited service: podman'
fi

# The apps projection: crond runs it as ajo-ops once a minute, and it must
# publish atomically, guard against overlap, and declare its schema. It adds
# no OpenRC service, which is why the link count above did not move.
apps_projection=$guest_root/usr/local/libexec/ajo/apps-projection
grep -Fqx '* * * * * /usr/local/libexec/ajo/apps-projection' \
	"$guest_root/etc/crontabs/ajo-ops" ||
	fail 'the operator crontab does not schedule the apps projection'
grep -Fq 'schema	ajo.apps.state/v2' "$apps_projection" ||
	fail 'the apps projection does not declare its schema'
# The v2 measurement's honesty rules, pinned: what cannot be measured is `-`
# (a stopped container has pid 0 and gets no number), and the walk starts
# from the pid podman knows, never from a name match over all of /proc.
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq "podman inspect --format '{{.State.Pid}}' \"\$1\"" "$apps_projection" ||
		fail 'the apps projection does not take the container pid from podman'
	grep -Fq 'measured_rss=-' "$apps_projection" ||
		fail 'the apps projection does not spell unmeasurable RSS as absence'
	grep -Fq "'' | 0 | *[!0-9]*) return 0 ;;" "$apps_projection" ||
		fail 'the apps projection does not treat pid 0 as unmeasurable'
}
grep -Fq 'flock -n 9' "$apps_projection" ||
	fail 'the apps projection does not guard against overlapping runs'
grep -Fq 'degrade podman_unavailable' "$apps_projection" ||
	fail 'the apps projection does not fail closed when podman is unavailable'

# The data projection: du over each App's data leaf, every five minutes, as
# ajo-ops -- the group-read walk grant deploy.sh already made for backups.
# Same publication discipline as every projection, plus the honesty rules
# du forces: what could not be measured is `-` (never a zero), and a name
# TSV cannot carry is skipped from the breakdown while the totals still
# count it -- coverage says `partial` whenever either happened.
data_projection=$guest_root/usr/local/libexec/ajo/data-projection
[ -f "$data_projection" ] && [ -x "$data_projection" ] ||
	fail 'sealed image data projection is missing or not executable'
assert_mode "$guest_root/var/lib/ajo-state/data" 755
grep -Fqx '*/5 * * * * /usr/local/libexec/ajo/data-projection' \
	"$guest_root/etc/crontabs/ajo-ops" ||
	fail 'the operator crontab does not schedule the data projection'
grep -Fq 'schema	ajo.data.state/v1' "$data_projection" ||
	fail 'the data projection does not declare its schema'
grep -Fq 'flock -n 9' "$data_projection" ||
	fail 'the data projection does not guard against overlapping runs'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'du -sk -- "$1"' "$data_projection" ||
		fail 'the data projection does not measure with du'
	grep -Fq 'measured_kib=- ; measured_coverage=partial' "$data_projection" ||
		fail 'the data projection does not spell unmeasurable as absence'
}
grep -Fq 'degrade data_root_missing' "$data_projection" ||
	fail 'the data projection does not fail closed without its data root'
grep -Fq "*[!A-Za-z0-9._-]*" "$data_projection" ||
	fail 'the data projection does not guard entry names for TSV'
grep -Fq "'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*" "$data_projection" ||
	fail 'the data projection does not hold app leaves to the deploy pattern'
grep -Fq 'eval' "$data_projection" &&
	fail 'the data projection contains an eval' || :

# The images projection: what versions ever arrived, published verbatim.
# The read half of the Deploy tab, built before any activate/rollback write
# half exists to lean on it. A replaced load's predecessor is unnamed, and
# the projection must say so instead of guessing an owner for it.
images_projection=$guest_root/usr/local/libexec/ajo/images-projection
[ -f "$images_projection" ] && [ -x "$images_projection" ] ||
	fail 'sealed image images projection is missing or not executable'
assert_mode "$guest_root/var/lib/ajo-state/images" 755
grep -Fqx '* * * * * /usr/local/libexec/ajo/images-projection' \
	"$guest_root/etc/crontabs/ajo-ops" ||
	fail 'the operator crontab does not schedule the images projection'
grep -Fq 'schema	ajo.images.state/v1' "$images_projection" ||
	fail 'the images projection does not declare its schema'
grep -Fq 'flock -n 9' "$images_projection" ||
	fail 'the images projection does not guard against overlapping runs'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'print "dangling\t" $3' "$images_projection" ||
		fail 'the images projection does not publish unnamed images as dangling'
}
grep -Fq 'degrade podman_unavailable' "$images_projection" ||
	fail 'the images projection does not fail closed when podman is unavailable'
grep -Fq 'eval' "$images_projection" &&
	fail 'the images projection contains an eval' || :

# The typed operations agent: the write half of the admin channel. These
# contracts pin what makes it safe -- the closed verb set, the strict
# patterns in front of every podman argument, the rename-published result,
# and above all that it never runs as root.
ops_agent=$guest_root/usr/local/libexec/ajo/ops-agent
[ -f "$ops_agent" ] && [ -x "$ops_agent" ] ||
	fail 'sealed image ops agent is missing or not executable'
assert_mode "$guest_root/var/lib/ajo-ops" 700

# Validate the installed deployment boundary, including ownership intent for
# root-owned helpers, which the unprivileged wiring fixture cannot apply.
assert_requested_owner() {
	requested_path=$1
	requested_owner=$2
	requested_row=$(printf '%s\t%s' "$requested_owner" "$requested_path")
	[ "$(grep -Fxc "$requested_row" "$deployment_ownership")" = 1 ] ||
		fail "deployment ownership request is missing or repeated: $requested_path"
}
for deployment_helper in app-deploy app-import app-domain domain app-env; do
	installed_helper=$guest_root/usr/local/libexec/ajo/$deployment_helper
	[ -f "$installed_helper" ] && [ ! -L "$installed_helper" ] ||
		fail "deployment helper is not a regular file: $deployment_helper"
	assert_requested_owner "$installed_helper" 0:0
	assert_mode "$installed_helper" 755
	cmp -s "$repo_root/src/guest/$deployment_helper.sh" "$installed_helper" ||
		fail "installed deployment helper differs from source: $deployment_helper"
done
for deployment_directory in \
	var/lib/ajo-ops/deploy \
	var/lib/ajo-ops/deploy/journals \
	var/lib/ajo-ops/deploy/results \
	var/lib/ajo-ops/deploy/env \
	var/lib/ajo-ops/config \
	var/lib/ajo-ops/config/private \
	var/lib/ajo-ops/config/requests \
	var/lib/ajo-ops/config/views \
	var/lib/ajo-ops/config/results \
	var/lib/ajo-deploy
do
	installed_directory=$guest_root/$deployment_directory
	[ -d "$installed_directory" ] && [ ! -L "$installed_directory" ] ||
		fail "deployment directory is not a directory: $deployment_directory"
	assert_requested_owner "$installed_directory" 1000:1000
	assert_owner "$installed_directory" 1000:1000
	case $deployment_directory in
		var/lib/ajo-ops/deploy/results | var/lib/ajo-ops/config/views | var/lib/ajo-ops/config/results) assert_mode "$installed_directory" 755 ;;
		*) assert_mode "$installed_directory" 700 ;;
	esac
done

for domain_directory in var/lib/ajo-domains var/lib/ajo-origins var/lib/ajo-ops/domains var/lib/ajo-ops/domains/results var/lib/ajo-state/domains; do
	assert_requested_owner "$guest_root/$domain_directory" 0:0
	case $domain_directory in
		var/lib/ajo-ops/domains) assert_requested_owner "$guest_root/$domain_directory" 1000:1000; assert_mode "$guest_root/$domain_directory" 700 ;;
		var/lib/ajo-domains) assert_mode "$guest_root/$domain_directory" 700 ;;
		*) assert_mode "$guest_root/$domain_directory" 755 ;;
	esac
done
assert_mode "$guest_root/var/lib/ajo-state/ops" 755
grep -Fq 'ajo.ops.request/v1' "$ops_agent" ||
	fail 'the ops agent does not pin its request schema'
grep -Fq 'ajo.ops.result/v1' "$ops_agent" ||
	fail 'the ops agent does not publish the versioned result schema'
grep -Eq '^[[:space:]]*start \| stop \| restart \| remove \| activate \| update\) ;;$' "$ops_agent" ||
	fail 'the ops agent verb set is not the closed six'
grep -Fq 'refused verb_unknown' "$ops_agent" ||
	fail 'the ops agent does not refuse unknown verbs by name'
grep -Fq 'refused app_invalid' "$ops_agent" ||
	fail 'the ops agent does not refuse malformed app names by name'
grep -Fq 'refused container_unknown' "$ops_agent" ||
	fail 'the ops agent does not refuse absent containers by name'
grep -Fq 'refused host_only' "$ops_agent" ||
	fail 'the ops agent does not confine host updates to the host literal'
grep -Fq "*[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*" "$ops_agent" ||
	fail 'the ops agent does not hold app names to the deploy pattern'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'mktemp "$state_dir/.ajo.ops.XXXXXX"' "$ops_agent" ||
		fail 'the ops agent does not stage its result in the state directory'
	grep -Fq 'mv -f -- "$result_temp" "$result_path"' "$ops_agent" ||
		fail 'the ops agent does not publish its result by rename'
	grep -Fq 'mkfifo -m 0666 "$fifo"' "$ops_agent" ||
		fail 'the ops agent does not create its FIFO with the bounded mode'
}
grep -Fq '/usr/local/libexec/ajo/apps-projection || true' "$ops_agent" ||
	fail 'the ops agent does not refresh the apps projection after a verb'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'timeout 60 podman rm "$app"' "$ops_agent" ||
		fail 'the ops agent does not map remove to bare podman rm'
	grep -Fq 'timeout 60 podman stop "$app"' "$ops_agent" ||
		fail 'the ops agent does not stop before a typed restart'
	[ "$(grep -Fc '/usr/local/libexec/ajo/app-resume "$app"' "$ops_agent")" -eq 2 ] ||
		fail 'typed start and restart do not both cross the seeded resume entry point'
}
# Never a forced verb: force-removing a running container is a stop the
# caller never asked for, and the stop-first requirement is what keeps the
# admin from removing itself out from under its own panel.
grep -Eq 'podman[^|]*[[:space:]]-f' "$ops_agent" &&
	fail 'the ops agent passes a force flag to podman' || :
grep -Fq 'eval' "$ops_agent" &&
	fail 'the ops agent contains an eval' || :

# activate: the one verb with an argument, and the argument is a minted
# version tag held to exactly that shape before any podman line sees it.
# The relaunch goes through the image's one launcher; the ops capability is
# COPIED from the running container's own mounts, never granted here.
grep -Fq 'refused arg_missing' "$ops_agent" ||
	fail 'the ops agent does not refuse an activate without its tag'
grep -Fq 'refused arg_invalid' "$ops_agent" ||
	fail 'the ops agent does not refuse a malformed version tag by name'
# The shape itself, pinned: v plus a no-leading-zero number. `refused
# arg_invalid` appears on more than one branch, so its presence alone
# cannot prove the guard survived -- this line is the guard.
grep -Fq "'' | *[!0-9]* | 0*)" "$ops_agent" ||
	fail 'the ops agent does not hold the version tag to its minted shape'
grep -Fq 'refused image_unknown' "$ops_agent" ||
	fail 'the ops agent does not refuse an absent version image by name'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'timeout 120 /usr/local/libexec/ajo/app-launch' "$ops_agent" ||
		fail 'the ops agent activate does not relaunch through the one launcher'
	grep -Fq 'podman image exists "localhost/$app:$arg"' "$ops_agent" ||
		fail 'the ops agent activate does not pin the image to the app own repository'
	grep -Fq "*'/var/lib/ajo-ops/requests'*) ops_flag=--ops ;;" "$ops_agent" ||
		fail 'the ops agent activate does not copy the capability from the mounts'
	grep -Fq '$ops_flag --unverified' "$ops_agent" ||
		fail 'activate can claim an unverified configuration revision'
	grep -Fq 'if [ "$verified" = true ]; then revision=' \
		"$guest_root/usr/local/libexec/ajo/app-launch" ||
		fail 'the launcher does not suppress revisions for unverified activation'
	grep -Fq 'command_output=$(timeout 300 doas' "$ops_agent" ||
		fail 'the ops agent does not bound the root security update'
	grep -Fq '/usr/local/libexec/ajo/security-update)' "$ops_agent" ||
		fail 'the ops agent does not execute the closed security update helper'
	grep -Fq 'failed outcome_missing' "$ops_agent" ||
		fail 'the ops agent does not reject an absent update outcome'
}

# Exercise startup recovery and the real request handler without the endless FIFO
# loop. Only fixed fixture state and app-deploy paths are relocated; root update
# still has to cross the exact production helper through the existing PATH fakes.
ops_handle_library=$test_root/ops-handle.sh
ops_fake_bin=$test_root/ops-bin
ops_fake_calls=$test_root/ops-calls
ops_published=$test_root/ops-published
ops_expected=$test_root/ops-expected
ops_private=$test_root/ops-private
ops_state=$test_root/ops-state
ops_lock=$ops_private/deploy/lock
mkdir -m 0700 "$ops_fake_bin" "$ops_private" "$ops_state"
mkdir -m 0700 "$ops_private/deploy"
awk -v private="$ops_private" -v state="$ops_state" \
	-v deploy="$ops_fake_bin/app-deploy" '
	$0 == "while :; do" { found = 1; exit }
	{
		gsub("/var/lib/ajo-ops", private)
		gsub("/var/lib/ajo-state/ops", state)
		gsub("/usr/local/libexec/ajo/app-deploy", deploy)
		print
	}
	END { exit found ? 0 : 1 }
' "$ops_agent" > "$ops_handle_library" ||
	fail 'cannot extract the ops agent startup and request handler'
cat > "$ops_fake_bin/app-deploy" <<'AJO_FAKE_APP_DEPLOY'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = recover ] || exit 96
case $AJO_FAKE_OPS_PHASE in
	startup)
		[ ! -e /proc/self/fd/9 ] || exit 96
		;;
	handler)
		[ "$(readlink /proc/self/fd/9)" = "$AJO_FAKE_OPS_LOCK" ] || exit 96
		lock_status=0
		(exec 8> "$AJO_FAKE_OPS_LOCK"; flock -n 8) || lock_status=$?
		[ "$lock_status" = 1 ] || exit 96
		;;
	*) exit 96 ;;
esac
printf 'app-deploy recover %s\n' "$AJO_FAKE_OPS_PHASE" >> "$AJO_FAKE_OPS_CALLS"
[ "$AJO_FAKE_RECOVERY_FAIL" != "$AJO_FAKE_OPS_PHASE" ] || exit 7
AJO_FAKE_APP_DEPLOY
cat > "$ops_fake_bin/timeout" <<'AJO_FAKE_TIMEOUT'
#!/bin/sh
[ "$#" -ge 2 ] && [ ! -e /proc/self/fd/9 ] || exit 98
printf 'timeout %s\n' "$*" >> "$AJO_FAKE_OPS_CALLS"
[ "$1" = 300 ] || exit 98
shift
exec "$@"
AJO_FAKE_TIMEOUT
cat > "$ops_fake_bin/doas" <<'AJO_FAKE_DOAS'
#!/bin/sh
printf 'doas %s\n' "$*" >> "$AJO_FAKE_OPS_CALLS"
if [ "$1" = /usr/local/libexec/ajo/app-domain ]; then
	[ ! -e /proc/self/fd/9 ] || exit 97
	case $#:$2 in 2:recover | 2:project | 6:request) exit 0 ;; *) exit 97 ;; esac
fi
[ "$#" -eq 1 ] &&
	[ "$1" = /usr/local/libexec/ajo/security-update ] || exit 97
exec security-update
AJO_FAKE_DOAS
cat > "$ops_fake_bin/security-update" <<'AJO_FAKE_SECURITY_UPDATE'
#!/bin/sh
printf 'security-update\n' >> "$AJO_FAKE_OPS_CALLS"
if [ "${AJO_FAKE_UPDATE_OUTPUT+x}" = x ]; then
	printf '%s\n' "$AJO_FAKE_UPDATE_OUTPUT"
fi
exit "${AJO_FAKE_UPDATE_STATUS:-0}"
AJO_FAKE_SECURITY_UPDATE
chmod 0755 \
	"$ops_fake_bin/app-deploy" \
	"$ops_fake_bin/timeout" \
	"$ops_fake_bin/doas" \
	"$ops_fake_bin/security-update"

assert_ops_calls() {
	printf '%s\n' "$@" > "$ops_expected"
	cmp -s "$ops_expected" "$ops_fake_calls" ||
		fail 'ops recovery/update call order differs'
}

run_ops_update() {
	request_line=$1
	expected_ops_status=${2:-0}
	: > "$ops_fake_calls"
	: > "$ops_published"
	set +e
	(
		PATH=$ops_fake_bin:$PATH
		export PATH
		AJO_FAKE_OPS_CALLS=$ops_fake_calls
		AJO_FAKE_OPS_LOCK=$ops_lock
		AJO_FAKE_OPS_PHASE=startup
		export AJO_FAKE_OPS_CALLS AJO_FAKE_OPS_LOCK AJO_FAKE_OPS_PHASE
		export AJO_FAKE_UPDATE_OUTPUT AJO_FAKE_UPDATE_STATUS AJO_FAKE_RECOVERY_FAIL
		# shellcheck source=/dev/null
		. "$ops_handle_library"
		AJO_FAKE_OPS_PHASE=handler
		# Used by the sourced request handler.
		# shellcheck disable=SC2034
		tab=$(printf '\t')
		# Called by the sourced request handler.
		# shellcheck disable=SC2329
		publish() {
			printf 'id\t%s\nverb\t%s\napp\t%s\nstatus\t%s\ndetail\t%s\n' \
				"$1" "$2" "$3" "$4" "$5" > "$ops_published"
		}
		handle "$request_line"
	) > "$test_root/ops-out" 2> "$test_root/ops-err"
	ops_handle_status=$?
	set -e
	[ "$ops_handle_status" -eq "$expected_ops_status" ] ||
		fail "ops update handler exited $ops_handle_status; expected $expected_ops_status"
}

AJO_FAKE_RECOVERY_FAIL=none
AJO_FAKE_UPDATE_OUTPUT=unused
AJO_FAKE_UPDATE_STATUS=0
request_line=$(printf 'ajo.ops.request/v1\tupdate-app-grammar\tupdate\tHost')
run_ops_update "$request_line"
grep -Fqx "$(printf 'status\trefused')" "$ops_published" ||
	fail 'the update verb did not publish refused for a malformed App'
grep -Fqx "$(printf 'detail\tapp_invalid')" "$ops_published" ||
	fail 'the update verb bypassed the common App grammar'
assert_ops_calls 'app-deploy recover startup' 'doas /usr/local/libexec/ajo/app-domain recover'

request_line=$(printf 'ajo.ops.request/v1\tupdate-host-only\tupdate\tadmin')
run_ops_update "$request_line"
grep -Fqx "$(printf 'status\trefused')" "$ops_published" ||
	fail 'the update verb did not publish refused for an App'
grep -Fqx "$(printf 'detail\thost_only')" "$ops_published" ||
	fail 'the update verb refused an App with the wrong message'
assert_ops_calls 'app-deploy recover startup' 'doas /usr/local/libexec/ajo/app-domain recover' 'app-deploy recover handler'

request_line=$(printf 'ajo.ops.request/v1\tupdate-arity\tupdate\thost\textra')
run_ops_update "$request_line"
grep -Fqx "$(printf 'status\trefused')" "$ops_published" ||
	fail 'the update verb did not publish refused for an argument'
grep -Fqx "$(printf 'detail\textra_fields')" "$ops_published" ||
	fail 'the update verb refused its argument with the wrong message'
assert_ops_calls 'app-deploy recover startup' 'doas /usr/local/libexec/ajo/app-domain recover'

AJO_FAKE_UPDATE_OUTPUT='[ajo] security-update: applied two packages
applied_2_reboot_recommended'
AJO_FAKE_UPDATE_STATUS=0
request_line=$(printf 'ajo.ops.request/v1\tupdate-ok\tupdate\thost')
run_ops_update "$request_line"
grep -Fqx "$(printf 'status\tok')" "$ops_published" ||
	fail 'a successful security update did not publish ok'
grep -Fqx "$(printf 'detail\tapplied_2_reboot_recommended')" "$ops_published" ||
	fail 'a successful security update did not publish its last stdout token'
grep -Fqx 'timeout 300 doas /usr/local/libexec/ajo/security-update' \
	"$ops_fake_calls" ||
	fail 'the update verb did not cross the bounded root helper exactly'
grep -Fqx 'security-update' "$ops_fake_calls" ||
	fail 'the fake root crossing did not reach security-update'
assert_ops_calls \
	'app-deploy recover startup' \
	'doas /usr/local/libexec/ajo/app-domain recover' \
	'app-deploy recover handler' \
	'timeout 300 doas /usr/local/libexec/ajo/security-update' \
	'doas /usr/local/libexec/ajo/security-update' \
	'security-update'

AJO_FAKE_RECOVERY_FAIL=startup
run_ops_update "$request_line" 1
assert_ops_calls 'app-deploy recover startup'
[ ! -s "$ops_published" ] ||
	fail 'failed startup recovery published an update result'
AJO_FAKE_RECOVERY_FAIL=handler
run_ops_update "$request_line" 1
assert_ops_calls 'app-deploy recover startup' 'doas /usr/local/libexec/ajo/app-domain recover' 'app-deploy recover handler'
[ ! -s "$ops_published" ] ||
	fail 'failed locked recovery published an update result'
AJO_FAKE_RECOVERY_FAIL=none

AJO_FAKE_UPDATE_OUTPUT=failed_podman
AJO_FAKE_UPDATE_STATUS=7
request_line=$(printf 'ajo.ops.request/v1\tupdate-failed\tupdate\thost')
run_ops_update "$request_line"
grep -Fqx "$(printf 'status\tfailed')" "$ops_published" ||
	fail 'a failed security update did not publish failed'
grep -Fqx "$(printf 'detail\tfailed_podman')" "$ops_published" ||
	fail 'a failed security update did not publish its last stdout token'

AJO_FAKE_UPDATE_OUTPUT=
AJO_FAKE_UPDATE_STATUS=0
request_line=$(printf 'ajo.ops.request/v1\tupdate-empty\tupdate\thost')
run_ops_update "$request_line"
grep -Fqx "$(printf 'status\tfailed')" "$ops_published" ||
	fail 'an empty security update outcome did not publish failed'
grep -Fqx "$(printf 'detail\toutcome_missing')" "$ops_published" ||
	fail 'an empty security update outcome was not refused by name'

# Domain requests cross the root boundary before the legacy deployment lock.
request_line=$(printf 'ajo.domain.request/v1\tdomain-add\tadd\tdemo\tproduct.test')
run_ops_update "$request_line"
assert_ops_calls 'app-deploy recover startup' 'doas /usr/local/libexec/ajo/app-domain recover' \
	'doas /usr/local/libexec/ajo/app-domain request domain-add add demo product.test'
for request_line in \
	"$(printf 'ajo.domain.request/v1\tdomain-add\tadd\tdemo')" \
	"$(printf 'ajo.domain.request/v1\tdomain-add\tadd\t\tdemo\tproduct.test')" \
	"$(printf 'ajo.domain.request/v1\tdomain-add\tadd\tdemo\tproduct.test\textra')"; do
	run_ops_update "$request_line"
	assert_ops_calls 'app-deploy recover startup' 'doas /usr/local/libexec/ajo/app-domain recover'
done

# The one launcher itself: exists, executable, and the ONLY run line in the
# image -- the agent and deploy.sh both exec it, so a second podman run
# anywhere here would be a second security posture.
app_launcher=$guest_root/usr/local/libexec/ajo/app-launch
[ -f "$app_launcher" ] && [ -x "$app_launcher" ] ||
	fail 'sealed image app launcher is missing or not executable'
grep -Fq 'podman run' "$ops_agent" &&
	fail 'the ops agent runs containers beside the one launcher' || :

expected_bkp_mount="bkp_mount='--mount type=bind,src=/var/lib/ajo-data,dst=/ajo/data --mount type=bind,src=/var/lib/ajo-bkp,dst=/ajo/bkp --mount type=bind,src=/var/lib/ajo-state/bkp,dst=/ajo/state/bkp '"
[ "$(grep -Fc "$expected_bkp_mount" "$app_launcher")" -eq 1 ] ||
	fail 'the backup coordinator capability does not grant exactly its three mounts'
bkp_branch=$(awk '
	$0 == "elif [ \"$bkp\" = true ]; then" { capture = 1 }
	capture { print }
	capture && $0 == "fi" { found = 1; exit }
	END { exit found ? 0 : 1 }
' "$app_launcher") || fail 'cannot inspect the backup coordinator launcher capability'
for cleared_mount in state_mount data_mount; do
	printf '%s\n' "$bkp_branch" | grep -Eq "^[[:space:]]*$cleared_mount=$" ||
		fail "the backup coordinator capability retains the default $cleared_mount"
done

set +e
"$app_launcher" demo localhost/demo:v1 --ops --bkp \
	> "$stdout_file" 2> "$stderr_file"
bkp_combined_status=$?
set -e
[ "$bkp_combined_status" -eq 1 ] ||
	fail 'the launcher accepts --bkp together with --ops'
grep -Fqx 'app-launch: capability flags are mutually exclusive' "$stderr_file" ||
	fail 'the launcher names the mutually exclusive backup capability'

set +e
"$app_launcher" demo localhost/demo:v1 --bkp=write-data \
	> "$stdout_file" 2> "$stderr_file"
bkp_malformed_status=$?
set -e
[ "$bkp_malformed_status" -eq 1 ] ||
	fail 'the launcher accepts a malformed --bkp capability'
grep -Fqx 'app-launch: invalid optional flag' "$stderr_file" ||
	fail 'the launcher rejects a malformed backup capability for the wrong reason'

set +e
"$app_launcher" demo.ajo-legacy-prod localhost/demo:v1 --invalid-control \
	> "$stdout_file" 2> "$stderr_file"
legacy_valid_status=$?
set -e
[ "$legacy_valid_status" -eq 1 ] || fail 'valid legacy-like app control unexpectedly launched'
grep -Fqx 'app-launch: invalid optional flag' "$stderr_file" ||
	fail 'a non-hold legacy-like app name was rejected'

set +e
"$app_launcher" demo.ajo-legacy-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa localhost/demo:v1 --invalid-control \
	> "$stdout_file" 2> "$stderr_file"
legacy_hold_status=$?
set -e
[ "$legacy_hold_status" -eq 1 ] || fail 'reserved legacy hold name unexpectedly launched'
grep -Fqx 'app-launch: refusing an invalid app name' "$stderr_file" ||
	fail 'the exact legacy hold namespace was not reserved'
for validator in "$app_launcher" "$guest_root/usr/local/libexec/ajo/app-env" "$guest_root/usr/local/libexec/ajo/app-deploy" "$ops_agent"; do
# Static source expressions must remain literal.
# shellcheck disable=SC2016
	grep -Fq '[ "${#hold_suffix}" -eq 32 ]' "$validator" || fail 'legacy hold validation does not require exact id length'
	grep -Fq '*[!0-9a-f]*' "$validator" || fail 'legacy hold validation does not require lowercase hex id'
done

# The connect ceremony is the one deliberate podman run beside the launcher:
# a one-shot, foreground, owner-invoked entry with a narrower posture than
# any workload -- these contracts pin that posture.
backup_connect=$guest_root/usr/local/libexec/ajo/backup-connect
[ -f "$backup_connect" ] && [ -x "$backup_connect" ] ||
	fail 'sealed image backup connect ceremony is missing or not executable'
grep -Fq -- '--mount type=bind,src=/var/lib/ajo-bkp,dst=/ajo/bkp' "$backup_connect" ||
	fail 'the connect ceremony does not mount the private backup root'
grep -Fq 'src=/var/lib/ajo-data' "$backup_connect" &&
	fail 'the connect ceremony mounts tenant data' || :
grep -Fq 'src=/var/lib/ajo-state' "$backup_connect" &&
	fail 'the connect ceremony mounts shared state' || :
grep -Fq -- '--entrypoint /bin/ajo-engine' "$backup_connect" ||
	fail 'the connect ceremony does not override the image entrypoint with the engine'
# Literal script text under test, not an expansion here.
# shellcheck disable=SC2016
grep -Fq '"$image" /connect' "$backup_connect" ||
	fail 'the connect ceremony does not run the sealed connect entry'
for connect_hardening in '--read-only' '--cap-drop=ALL' 'no-new-privileges'; do
	grep -Fq -- "$connect_hardening" "$backup_connect" ||
		fail "the connect ceremony drops $connect_hardening from its posture"
done
set +e
"$backup_connect" localhost/bkp:v1 > "$stdout_file" 2> "$stderr_file"
connect_no_env_status=$?
set -e
[ "$connect_no_env_status" -eq 1 ] ||
	fail 'the connect ceremony runs without the operator identity env file'
grep -q 'AJO_BKP_CLIENT_ID' "$stderr_file" ||
	fail 'the connect ceremony does not name the missing client identity'
set +e
"$backup_connect" 'bad image' > "$stdout_file" 2> "$stderr_file"
connect_bad_image_status=$?
set -e
[ "$connect_bad_image_status" -eq 1 ] ||
	fail 'the connect ceremony accepts an invalid image reference'
grep -Fqx 'backup-connect: refusing an invalid image reference' "$stderr_file" ||
	fail 'the connect ceremony rejects an invalid image for the wrong reason'

# The kit is the offline recovery identity. Its one hard contract: no host
# credential ever enters it -- a kit is stored outside every boundary the
# host enforces, and the refresh token dies with the host by design.
backup_kit=$guest_root/usr/local/libexec/ajo/backup-kit
[ -f "$backup_kit" ] && [ -x "$backup_kit" ] ||
	fail 'sealed image backup kit generator is missing or not executable'
grep -Fq 'refresh_token' "$backup_kit" &&
	fail 'the recovery kit carries a host credential' || :
grep -Fq 'ajo.bkp.kit/v1' "$backup_kit" ||
	fail 'the recovery kit does not declare its schema'
for kit_field in client_id client_secret permission_id root_id \
	writer_public_key_ed25519 age_recipient; do
	grep -Fq "$kit_field" "$backup_kit" ||
		fail "the recovery kit omits $kit_field"
done
set +e
"$backup_kit" > "$stdout_file" 2> "$stderr_file"
kit_no_record_status=$?
set -e
[ "$kit_no_record_status" -eq 1 ] ||
	fail 'the kit generator runs without a sealed connection'
grep -Fq 'run backup-connect first' "$stderr_file" ||
	fail 'the kit generator does not name the missing sealed connection'
[ ! -s "$stdout_file" ] ||
	fail 'a refused kit generation wrote to stdout'

backup_connect_source=$script_dir/../packages/backup/runtime/connect.ajo.js
[ -f "$backup_connect_source" ] ||
	fail 'the sealed backup connect source is missing'
grep -Fq 'sealed.permissionId !== permissionId' "$backup_connect_source" ||
	fail 'a reconnection does not pin the sealed Google account fingerprint'
grep -Fq 'driver.verify({' "$backup_connect_source" ||
	fail 'the connect ceremony does not prove the target with a verified probe'
grep -Fq 'AJO_BKP_PIN_ACCOUNT' "$backup_connect_source" ||
	fail 'a fresh host cannot recover with the kit pins'
grep -Fq 'recovery pins are for a fresh host' "$backup_connect_source" ||
	fail 'recovery pins do not refuse to shadow an existing sealed record'

backup_coordinator_source=$script_dir/../packages/backup/runtime/coordinator.ajo.js
[ -f "$backup_coordinator_source" ] ||
	fail 'the sealed backup coordinator source is missing'
grep -Fq "const PRIVATE_ROOT = '/ajo/bkp'" "$backup_coordinator_source" ||
	fail 'the writer keypair is not rooted in the private backup mount'
# Literal source text under test, not an expansion here.
# shellcheck disable=SC2016
grep -Fq 'const PRIVATE_SEED_PATH = `${PRIVATE_ROOT}/writer-seed.ed25519`' \
	"$backup_coordinator_source" ||
	fail 'the writer private seed is not confined to the private backup root'
if grep -Fq '/var/lib/ajo-state/bkp/writer-seed.ed25519' "$image_subject" "$repo_root"/src/guest/*.sh ||
	grep -Fq '/var/lib/ajo-state/backup/writer-seed.ed25519' "$image_subject" "$repo_root"/src/guest/*.sh
then
	fail 'a baked helper publishes the writer private seed under shared state'
fi
grep -Fq "const STATE_ROOT = '/ajo/state/bkp'" "$backup_coordinator_source" ||
	fail 'the coordinator projection does not use the bkp state topic'
grep -Fq 'backup_state_dir=/var/lib/ajo-state/backup' \
	"$guest_root/usr/local/libexec/ajo/backup-apps" ||
	fail 'the interim backup sweep no longer owns its separate backup topic'

# An App's secrets: the host-owned env file the launcher hands to podman.
# Never in an image, never through the typed channel or a projection; the
# 2026-08-10 live drill proved an auth-bearing engine App had NO channel at
# all. Absent is normal; present but wrong-shaped refuses the launch.
assert_mode "$guest_root/var/lib/ajo-env" 700
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'env_file=/var/lib/ajo-env/$app.env' "$app_launcher" ||
		fail 'the launcher does not read the host-owned env file'
	grep -Fq 'env_flag="--env-file $env_file "' "$app_launcher" ||
		fail 'the launcher does not hand the env file to podman'
	grep -Fq -- '--env TRUST_PROXY=true ' "$app_launcher" ||
		fail 'the sealed admin launch does not trust its loopback proxy'
	grep -Fq '$env_flag$revision_flag$platform_env$origin_mount$ops_mount$bkp_mount$state_mount$data_mount--log-driver' "$app_launcher" ||
		fail 'the host-owned admin environment does not override the optional env file'
	grep -Fq 'must be mode 0600' "$app_launcher" ||
		fail 'a world-readable env file would still launch'
	grep -Fq 'is not a regular file' "$app_launcher" ||
		fail 'a symlinked env file would still launch'
}

# The port registry: one loopback port per App, claimed once, stable for
# life, published like every projection. The claim is serialized and the
# range is closed -- a port outside it never reaches a publish line.
port_claim=$guest_root/usr/local/libexec/ajo/port-claim
[ -f "$port_claim" ] && [ -x "$port_claim" ] ||
	fail 'sealed image port claim helper is missing or not executable'
assert_mode "$guest_root/var/lib/ajo-state/ports" 755
grep -Fq 'schema\tajo.ports.state/v1' "$port_claim" ||
	grep -Fq 'ajo.ports.state/v1' "$port_claim" ||
	fail 'the port registry does not declare its schema'
grep -Fq 'flock 9' "$port_claim" ||
	fail 'the port claim does not serialize writers'
grep -Fq 'port_base=8080' "$port_claim" ||
	fail 'the port range does not start at the base port'
grep -Fq 'port_top=8099' "$port_claim" ||
	fail 'the port range is not closed'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'mktemp "$state_dir/.ajo.ports.XXXXXX"' "$port_claim" ||
		fail 'the port registry does not stage through mktemp'
	grep -Fq 'mv -f -- "$registry_temp" "$state_path"' "$port_claim" ||
		fail 'the port registry does not publish by rename'
}
grep -Fq "'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*" "$port_claim" ||
	fail 'the port claim does not hold app names to the deploy pattern'
# One dot at most, enforced where names are born: `staging.blog` is an
# environment, `a.b.blog` is nothing.
grep -Fq 'an environment of an environment is not a name' "$port_claim" ||
	fail 'the port claim does not cap name depth'

# The app vhost renderer: root's fixed template for <app>.<hostname>, with
# nginx -t judging the candidate and a failed candidate withdrawn whole. No
# App ever supplies nginx text -- the invariant is that the ONLY inputs are
# a validated name and a validated port.
app_vhost=$guest_root/usr/local/libexec/ajo/app-vhost
[ -f "$app_vhost" ] && [ -x "$app_vhost" ] ||
	fail 'sealed image app vhost helper is missing or not executable'
grep -Fq "'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*" "$app_vhost" ||
	fail 'the app vhost does not hold app names to the deploy pattern'
grep -Fq '80[8-9][0-9])' "$app_vhost" ||
	fail 'the app vhost does not hold the port to the claimed range'
grep -Fq 'nginx -t' "$app_vhost" ||
	fail 'the app vhost activates a block nginx never judged'
grep -Fq 'the rendered block does not validate, removed' "$app_vhost" ||
	fail 'the app vhost does not withdraw a failed candidate'
grep -Fq 'proxy_buffering off;' "$app_vhost" ||
	fail 'the app vhost buffers the SSE stream'
grep -Fq 'limit_conn ajo_per_ip 256;' "$app_vhost" ||
	fail 'an App vhost can hold unbounded ingress connections per client'
grep -Fq 'eval' "$app_vhost" &&
	fail 'the app vhost contains an eval' || :

ops_service=$guest_root/etc/init.d/ajo-ops-agent
[ -f "$ops_service" ] && [ -x "$ops_service" ] ||
	fail 'sealed image ops agent service is missing or not executable'
grep -Fqx 'command_user="ajo-ops:ajo-ops"' "$ops_service" ||
	fail 'the ops agent service does not drop to the operator'
grep -Fqx 'supervisor=supervise-daemon' "$ops_service" ||
	fail 'the ops agent service is not supervised for respawn'

grep -Fqx 'ajo-ops:x:1000:1000::/home/ajo-ops:/bin/ash' \
	"$guest_root/etc/passwd" ||
	fail 'sealed image operator password record is invalid'
grep -Fqx 'ajo-ops:x:1000:' "$guest_root/etc/group" ||
	fail 'sealed image operator group record is invalid'
grep -Fqx 'ajo-ops:*:::::::' "$guest_root/etc/shadow" ||
	fail 'sealed image operator shadow record is invalid'
grep -Fqx 'ajo-ops:100000:65536' "$guest_root/etc/subuid" ||
	fail 'sealed image operator subuid range is invalid'
grep -Fqx 'ajo-ops:100000:65536' "$guest_root/etc/subgid" ||
	fail 'sealed image operator subgid range is invalid'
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

# The hostname validator reads privileged untrusted input and was widened from a
# single label to an FQDN, so that one name can be what DNS knows, what nginx
# serves and what the certificate is for. Widening that deserves its own table.
hostname_fixture=$test_root/hostname-fixture
(
	# shellcheck source=/dev/null
	. "$state_contract_library"
	long_label=$(awk 'BEGIN { while (i++ < 63) printf "a" }')
	over_label=$(awk 'BEGIN { while (i++ < 64) printf "a" }')
	over_name=$(awk 'BEGIN { while (i++ < 90) printf "ab." ; printf "c" }')
	for good in ajo-server canary.ajo.dev a a.b x-1.y-2.zz \
		"$long_label" "$long_label.b"
	do
		printf '%s\n' "$good" > "$hostname_fixture"
		observed=$(read_valid_hostname "$hostname_fixture") || exit 1
		[ "$observed" = "$good" ] || exit 1
	done
	for bad in '' .ajo.dev ajo.dev. -ajo.dev ajo.dev- ajo..dev ajo.-dev \
		ajo-.dev AJO.dev ajo_server 'ajo dev' 'ajo;dev' 'ajo{dev' 'ajo/dev' \
		"$over_label" "$over_label.b" "$over_name"
	do
		printf '%s\n' "$bad" > "$hostname_fixture"
		! read_valid_hostname "$hostname_fixture" >/dev/null 2>&1 || exit 1
	done
	# A second line is a second answer, and the metadata service gets one.
	printf 'ajo.dev\nevil.com\n' > "$hostname_fixture"
	! read_valid_hostname "$hostname_fixture" >/dev/null 2>&1 || exit 1
) || fail 'the hostname validator accepts or rejects the wrong names'

# The vhost first boot renders. These routing directives fail silently when
# absent, so check them alongside the generated-scope cases below. Without
# proxy_pass a deployed App is unreachable no matter what deploy.sh did; without
# the 503 mapping a host with no App answers 502, which blames the App for not
# existing; and without the challenge location the certificate half of L16 has
# nowhere to put a token.
#
# The registry owns the host-name port. Keep ingress aligned with its first
# allocation; the SSH client now delegates port handling to the host.
render_app_port=$(awk -F= '$1 == "port_base" { print $2; exit }' \
	"$repo_root/src/guest/port-claim.sh")
case $render_app_port in
	'' | *[!0-9]*) fail 'cannot read the base port from port-claim.sh' ;;
esac
render_body=$(function_body render_ingress_site "$guest_subject") ||
	fail 'cannot inspect the rendered ingress site'
# Source text matched literally, not expansions in this test process.
# shellcheck disable=SC2016
for render_directive in \
	"proxy_pass http://127.0.0.1:$render_app_port;" \
	'error_page 502 504 = @absent;' \
	'return 503;' \
	'alias /var/www/acme/;' \
	'limit_conn ajo_per_ip 32;' \
	'proxy_set_header X-Forwarded-For \$remote_addr;'
do
	printf '%s\n' "$render_body" | grep -Fq "$render_directive" ||
		fail "first boot ingress site omits: $render_directive"
done
# alias, never root, and this one was learned the expensive way. acme-client
# writes the token flat into challengedir; with `root` nginx looks for it under
# the request path as well and answers 404, which no local test can see because
# it takes a certificate authority fetching that exact URL to find out.
printf '%s\n' "$render_body" | grep -Fq 'root /var/www/acme' &&
	fail 'the ACME challenge location uses root, which 404s the token'
printf '%s\n' "$render_body" | grep -Fq "\$proxy_add_x_forwarded_for" &&
	fail 'the admin proxy appends an attacker-supplied X-Forwarded-For value'
grep -Fq "\$proxy_add_x_forwarded_for" "$image_subject" "$repo_root"/src/guest/*.sh &&
	fail 'an nginx proxy trusts an attacker-supplied X-Forwarded-For chain'

# Exercise the real renderers with only privileged paths/commands relocated.
# nginx parsing is a separate native gate; these cases verify generated scope.
http_renderer=$test_root/http-renderer.sh
printf '%s\n' 'domain_lock() { :; }' 'domain_recover() { :; }' 'domain_load() { :; }' > "$test_root/domain-render.stub"
function_body render_ingress_site "$guest_subject" > "$test_root/http-renderer.source" ||
	fail 'cannot extract the HTTP ingress renderer'
sed -e "s|/etc/nginx|$guest_root/etc/nginx|g" \
	-e "s|/usr/local/libexec/ajo/domain|$test_root/domain-render.stub|g" \
	-e "s|/run/nginx|$test_root/render-run|g" \
	-e "s|/tmp/ajo-nginx-check|$test_root/render-check|g" \
	-e 's|/bin/busybox chown|render_chown|g' \
	-e 's|/usr/sbin/nginx|render_nginx|g' \
	"$test_root/http-renderer.source" > "$http_renderer"
tls_renderer=$test_root/tls-renderer.sh
function_body render_tls_block "$repo_root/src/guest/renew-cert.sh" > "$tls_renderer" ||
	fail 'cannot extract the TLS ingress renderer'
(
	# These narrow stubs are called by the separately extracted HTTP function.
	# shellcheck disable=SC2329
	render_chown() {
		[ "$#" -eq 2 ] || return 1
		case "$1 $2" in
			"0:0 $guest_root/etc/nginx/http.d/10-host.conf.ajo" | \
			"nginx:nginx $test_root/render-run") return 0 ;;
			*) return 1 ;;
		esac
	}
	# shellcheck disable=SC2329
	render_nginx() { [ "$#" -eq 1 ] && [ "$1" = -t ]; }
	# shellcheck disable=SC2329
	discard_foreign_tls() { :; }
	# shellcheck disable=SC2329
	render_acme_authority() { [ "$#" -eq 3 ]; }
	# shellcheck source=/dev/null
	. "$http_renderer"
	applied_hostname=admin.test AJO_ACME_AUTHORITY=fixture \
		AJO_ACME_DIRECTORY=https://acme.invalid render_ingress_site >/dev/null
	# shellcheck source=/dev/null
	. "$tls_renderer"
	renew_temp=$test_root/tls-admin.conf render_tls_block admin.test 8080
	renew_temp=$test_root/tls-app.conf render_tls_block demo.admin.test 8081
) || fail 'real ingress rendering failed in the private fixture'

# The include belongs to location /, not server/http context. An ordinary
# App must never inherit the admin receiver's request policy.
for rendered_site in "$guest_root/etc/nginx/http.d/10-host.conf" "$test_root/tls-admin.conf"; do
	awk '
		$1 == "location" && $2 == "/" && $3 == "{" { root = 1 }
		$1 == "include" && $2 ~ /\/ajo-admin-uploads[.]conf;$/ {
			if (root) included++; else invalid = 1
		}
		$1 == "}" { root = 0 }
		END { exit included == 1 && !invalid ? 0 : 1 }
	' "$rendered_site" || fail 'admin upload include is absent or outside the parent proxy'
	grep -Fq 'proxy_buffering off;' "$rendered_site" ||
		fail 'admin upload policy lost parent SSE buffering behavior'
done
! grep -Fq 'ajo-admin-uploads.conf' "$test_root/tls-app.conf" ||
	fail 'ordinary App TLS inherited the admin upload policy'
grep -Fq 'proxy_pass http://127.0.0.1:8081;' "$test_root/tls-app.conf" ||
	fail 'ordinary App TLS lost its claimed port'
grep -Fq 'limit_conn ajo_per_ip 256;' "$test_root/tls-app.conf" ||
	fail 'ordinary App TLS lost its connection ceiling'
grep -Fq 'limit_conn ajo_per_ip 32;' "$test_root/tls-admin.conf" ||
	fail 'admin TLS lost its connection ceiling'
rm "$guest_root/etc/nginx/http.d/10-host.conf"

# Foreign-name cleanup parses the same fixed server_name directive renewal
# writes. Exact registered aliases are covered by the executable domain fixture.
renew_cert_body=$(cat "$repo_root/src/guest/renew-cert.sh") ||
	fail 'cannot inspect the sealed image renewal wrapper'
[ -n "$renew_cert_body" ] || fail 'sealed image renewal wrapper is empty'
discard_body=$(function_body discard_foreign_tls "$guest_subject") ||
	fail 'cannot inspect the sealed image foreign TLS discard'
# shellcheck disable=SC2016 # Assert the literal generated program.
printf '%s\n' "$discard_body" | grep -Fq 'domain_allowed=$(domain_names)' ||
	fail 'first boot does not preserve verified custom names'
# The certificate and the key, not only the block. Leaving the key behind is
# still duplication, and a later renewal would pick it back up. The whitelist
# keeps every name strictly under this host: tenant material
# (`<unit>.$applied_hostname.{pem,key}`) is NOT foreign — the narrower filter
# discarded every tenant certificate on an ordinary reboot (live 2026-08-10)
# and nginx could not start against the surviving vhosts.
# shellcheck disable=SC2016
for discard_token in \
	'/etc/nginx/http.d/20-tls.conf' \
	'for tls_material in /etc/ssl/ajo/*; do' \
	'"$applied_hostname.pem" | "$applied_hostname.key" |' \
	'*".$applied_hostname.pem" | *".$applied_hostname.key") continue ;;'
do
	printf '%s\n' "$discard_body" | grep -Fq "$discard_token" ||
		fail "first boot foreign TLS discard omits: $discard_token"
done
# And it has to run where it can still stop the boot. Discarding after nginx -t
# would mean a clone validated a config referencing another host's certificate
# and only then dropped it.
printf '%s\n' "$render_body" |
	awk '
		index($0, "discard_foreign_tls") { discard = NR }
		index($0, "nginx -t") { checked = NR }
		END { exit (discard && (!checked || discard < checked)) ? 0 : 1 }
	' ||
	fail 'first boot validates nginx before discarding another host TLS material'
# The named vhost must not carry a default_server: the refusal owns that, and two
# of them on one port stop nginx from starting.
printf '%s\n' "$render_body" | grep -Fq 'default_server' &&
	fail 'first boot ingress site declares a second default server'

# The renewal wrapper. acme-client exits 0 when the certificate changed, 2 when
# it is still current, and 1 when it failed; those three are the whole design.
assert_mode "$guest_root/usr/local/libexec/ajo/renew-cert" 755
assert_mode "$guest_root/etc/periodic/daily/ajo-renew-cert" 755
renew_source=$guest_root/usr/local/libexec/ajo/renew-cert
# Source tokens matched literally against the shipped wrapper; the single quotes
# are the point.
# shellcheck disable=SC2016
for renew_property in \
	'acme-client $name_force -f "$renew_config" "$domain_name"' \
	'ssl_certificate /etc/ssl/ajo/$block_name.pem;' \
	'nginx -s reload' \
	'limit_conn ajo_per_ip $block_connections;' \
	'proxy_set_header X-Forwarded-For \$remote_addr;'
do
	grep -Fq -- "$renew_property" "$renew_source" ||
		fail "guest renewal wrapper omits: $renew_property"
done
# The one that matters most: a failed renewal must not reload. Reloading after a
# failure is how a working certificate gets replaced by nothing.
awk '
	index($0, "renew-cert: acme-client failed") { failed = NR }
	index($0, "nginx -s reload") { reload = NR }
	END { exit failed && reload && failed < reload ? 0 : 1 }
' "$renew_source" ||
	fail 'guest renewal wrapper can reload after a failed renewal'
# And a TLS block that does not validate must be removed rather than reloaded:
# a bad block does not degrade TLS, it stops nginx and takes plain HTTP with it.
grep -Fq 'the TLS site does not validate, removing it' "$renew_source" ||
	fail 'guest renewal wrapper installs a TLS site without validating it'
# Since the second App, ONE CERTIFICATE PER NAME the host serves: the
# host's own and one per App -- truly independent, because Apps can belong
# to different clients: no App's handshake enumerates another's names, and
# no App's failed challenge stalls anyone else's renewal (the loop
# continues, the failure is reported by name). A name not strictly under
# the host is refused loudly, a block that changed shape over an existing
# certificate is forced, and the authority block is never rewritten.
grep -Fq 'names a host it does not belong to' "$renew_source" ||
	fail 'the renewal wrapper accepts foreign names into the certificate set'
grep -Fq 'name_force=-F' "$renew_source" ||
	fail 'a changed domain block does not force the issue'
grep -Fq 'the configuration carries no authority to preserve' "$renew_source" ||
	fail 'the renewal wrapper would render a configuration with no authority'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'sign with %s' "$renew_source" ||
		fail 'the renewal wrapper does not sign with the preserved authority'
	grep -Fq 'for domain_name in $renew_name$app_names; do' "$renew_source" ||
		fail 'the renewal wrapper does not renew per name'
	grep -Fq 'acme-client failed (%s) for %s' "$renew_source" ||
		fail 'a per-name failure does not name its name'
}
grep -Fq 'renew_failed=yes' "$renew_source" ||
	fail 'the renewal wrapper does not track per-name failures'
# The certs projection: every run publishes its per-name outcomes, because
# the admin has no openssl and alerts on renewal FAILING -- a wrapper that
# stops publishing blinds that alert into silence. Create-then-rename like
# every projection, and EVERY branch of the acme-client case leaves its row:
# a branch without one under-reports exactly when it matters.
assert_mode "$guest_root/var/lib/ajo-state/certs" 755
grep -Fq 'ajo.certs.state/v1' "$renew_source" ||
	fail 'the renewal wrapper does not publish the certs projection'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'record_cert "$domain_name" ok current' "$renew_source" ||
		fail 'a current certificate leaves no projection row'
	grep -Fq 'record_cert "$domain_name" ok renewed' "$renew_source" ||
		fail 'a renewed certificate leaves no projection row'
	grep -Fq 'record_cert "$domain_name" failed no_material' "$renew_source" ||
		fail 'a success without material leaves no projection row'
	grep -Fq 'record_cert "$domain_name" failed "acme_status_$name_status"' "$renew_source" ||
		fail 'a failed renewal leaves no projection row naming its status'
	grep -Fq 'mv -f "$certs_temp" "$certs_state_dir/certs.tsv"' "$renew_source" ||
		fail 'the certs projection is not published by rename'
}

# The daily hook exists so scheduling costs no crontab edit: alpine-baselayout
# already run-parts /etc/periodic/daily.
grep -Fq '/usr/local/libexec/ajo/renew-cert' \
	"$guest_root/etc/periodic/daily/ajo-renew-cert" ||
	fail 'the daily hook does not call the renewal wrapper'

# The daily security check: everything installed against the Alpine Security
# Database, published as a projection the admin alerts on. The pins hold the
# fail-closed shape -- a fetch or parse failure publishes degraded, never an
# empty all-clear -- the verified fetch, apk as the one verdict engine, and
# the publish-by-rename.
assert_mode "$guest_root/var/lib/ajo-state/security" 755
assert_mode "$guest_root/usr/local/libexec/ajo/security-check" 755
assert_mode "$guest_root/etc/periodic/daily/ajo-security-check" 755
security_source=$guest_root/usr/local/libexec/ajo/security-check
grep -Fq 'ajo.security.state/v1' "$security_source" ||
	fail 'the security check does not publish its projection'
grep -Fq 'https://secdb.alpinelinux.org' "$security_source" ||
	fail 'the security check does not read the Alpine Security Database'
grep -Fq 'fail_closed source_unreachable' "$security_source" ||
	fail 'an unreachable source does not fail closed'
grep -Fq 'fail_closed source_unparseable' "$security_source" ||
	fail 'an unparseable source does not fail closed'
! grep -Fq 'no-check-certificate' "$security_source" ||
	fail 'the security check skips TLS verification'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq '/sbin/apk version -t "$hit_installed" "$hit_fixed"' "$security_source" ||
		fail 'the verdict engine is not apk itself'
	grep -Fq 'mv -f "$publish_temp" "$state_dir/security.tsv"' "$security_source" ||
		fail 'the security projection is not published by rename'
}
grep -Fq '/usr/local/libexec/ajo/security-check' \
	"$guest_root/etc/periodic/daily/ajo-security-check" ||
	fail 'the daily hook does not call the security check'

# The Owner-triggered live updater is a closed root helper: it consumes only
# a ready projection, validates every command-line field, resolves installed
# subpackages, and asks apk for at least the highest fix. It never performs
# a host-wide upgrade or reboots the host itself.
security_update_source=$guest_root/usr/local/libexec/ajo/security-update
[ -f "$security_update_source" ] &&
	[ ! -L "$security_update_source" ] &&
	[ -x "$security_update_source" ] ||
	fail 'sealed image security update helper is missing or unsafe'
assert_mode "$security_update_source" 755
grep -Fq "expected_schema=\$(printf 'schema\\tajo.security.state/v1')" \
	"$security_update_source" ||
	fail 'the security update does not pin the projection schema'
grep -Fq 'security projection is missing:' "$security_update_source" ||
	fail 'the security update does not fail closed on a missing projection'
grep -Fq 'security projection is unreadable:' "$security_update_source" ||
	fail 'the security update does not fail closed on an unreadable projection'
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq '[ "$projection_result" = ready ]' "$security_update_source" ||
		fail 'the security update accepts a degraded projection'
	grep -Fq "'' | -* | *[!a-z0-9._+-]*) return 1 ;;" \
		"$security_update_source" ||
		fail 'the security update does not hold package names to their grammar'
	grep -Fq "'' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) return 1 ;;" \
		"$security_update_source" ||
		fail 'the security update does not hold fixed versions to their grammar'
	grep -Fq 'set -- "$@" "$package>=$fixed"' "$security_update_source" ||
		fail 'the security update does not request at least the projected fix'
	grep -Fq 'failed_packages' "$security_update_source" ||
		fail 'the security update does not publish a failed transaction outcome'
	grep -Fq 'rc-service nginx restart' "$security_update_source" ||
		fail 'the security update does not restart an upgraded nginx'
	grep -Fq '/usr/local/libexec/ajo/security-check' "$security_update_source" ||
		fail 'the security update does not refresh the security projection'
}
if grep -Eq '(^|[[:space:]/])apk[[:space:]]+upgrade([[:space:]]|$)' \
	"$security_update_source"
then
	fail 'the security update contains a blind apk upgrade'
fi
for reboot_package in musl busybox openrc linux-virt apk-tools; do
	grep -Fq "$reboot_package" "$security_update_source" ||
		fail "the security update omits reboot advice for $reboot_package"
done
grep -Fq 'applied_%s_reboot_recommended' "$security_update_source" ||
	fail 'the security update does not publish reboot advice in its outcome'
grep -Fq 'failed_recheck' \
	"$security_update_source" ||
	fail 'the security update can report success without a verified security refresh'

# Surviving a reboot (cgroups experiment, 2026-08-08): podman's boot-scoped
# state must live on a filesystem that dies with the boot, or a rebooted
# host refuses podman until a hand clears the stale cache -- and something
# must relaunch the Apps, or a reboot leaves them all down. The lexical
# order of the two local.d hooks is load-bearing: the runroot must exist
# before anything asks podman to start containers.
assert_mode "$guest_root/etc/local.d/podman-run.start" 755
assert_mode "$guest_root/etc/local.d/restart-apps.start" 755
# The whole /tmp corner, not a config override: the rootless pause-pid path
# is hardcoded past containers.conf (measured), so partial moves leave two
# environments disagreeing about where podman lives.
grep -Fq 'rm -rf /tmp/storage-run-1000' \
	"$guest_root/etc/local.d/podman-run.start" ||
	fail 'the boot hook does not clear the stale podman boot state'
[ "$(printf '%s\n' podman-run.start restart-apps.start | LC_ALL=C sort | head -1)" = \
	'podman-run.start' ] ||
	fail 'the restart hook would run before the stale state is cleared'
grep -Fq 'restart-policy=always' \
	"$guest_root/etc/local.d/restart-apps.start" ||
	fail 'the restart hook does not relaunch the always set'
grep -Fq "su -s /bin/ash ajo-ops" \
	"$guest_root/etc/local.d/restart-apps.start" ||
	fail 'the restart hook does not drop to the operator'
# The policy is the durable record of intent: the typed stop lowers it, the
# typed start raises it. Without these, a reboot either resurrects what the
# operator stopped or loses what merely crashed.
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq -- '--restart=no "$app"' \
		"$guest_root/usr/local/libexec/ajo/ops-agent" ||
		fail 'a typed stop does not record the operator intent'
	grep -Fq -- 'podman update --restart=always' \
		"$guest_root/usr/local/libexec/ajo/ops-agent" ||
		fail 'a typed start does not clear the stop record'
}
grep -Fq -- '--restart=always' \
	"$guest_root/usr/local/libexec/ajo/app-launch" ||
	fail 'the launcher does not mark Apps for relaunch after a reboot'

# Resource boundaries: root seeds the one-shot operator launcher into a
# delegated, bounded parent before OCI create. crun's explicit parent then
# places tenant PID 1 in the exact libpod leaf before entrypoint exec.
resource_config=$guest_root/etc/ajo-resource-limits.conf
boundary_source=$guest_root/usr/local/libexec/ajo/app-boundary
app_resume=$guest_root/usr/local/libexec/ajo/app-resume
assert_mode "$resource_config" 644
assert_mode "$boundary_source" 755
assert_mode "$app_resume" 755
assert_mode "$guest_root/var/lib/ajo-state/storage" 755
for resource_contract in \
	'AJO_APP_MEMORY_MAX=268435456' \
	"AJO_APP_CPU_MAX='50000 100000'" \
	'AJO_APP_PIDS_MAX=128' \
	'AJO_APP_PROJECT_ID_BASE=100000' \
	'AJO_APP_QUOTA_KIB=524288' \
	'AJO_APP_QUOTA_INODES=50000' \
	'AJO_BACKUP_PROJECT_ID=200000' \
	'AJO_BACKUP_QUOTA_KIB=2097152' \
	'AJO_BACKUP_QUOTA_INODES=8192' \
	'AJO_HOST_FREE_KIB_FLOOR=524288' \
	'AJO_HOST_FREE_INODE_FLOOR=8192' \
	'AJO_DEPLOY_WRITE_KIB_HEADROOM=524288' \
	'AJO_DEPLOY_WRITE_INODE_HEADROOM=16384' \
	'AJO_BACKUP_WRITE_KIB_HEADROOM=589824' \
	'AJO_BACKUP_WRITE_INODE_HEADROOM=128'
do
	grep -Fqx "$resource_contract" "$resource_config" ||
		fail "the named resource contract omits: $resource_contract"
done
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'schema\tajo.storage.state/v1' "$boundary_source" ||
		fail 'storage floor decisions are not published'
	grep -Fq 'free_space_below_reserve' "$boundary_source" ||
		fail 'low free blocks are not refused by name'
	grep -Fq 'free_inodes_below_reserve' "$boundary_source" ||
		fail 'low free inodes are not refused by name'
	if grep -Fq 'write_kib=$AJO_DEPLOY_WRITE_KIB_HEADROOM' "$boundary_source" ||
		grep -Fq 'write_inodes=$AJO_DEPLOY_WRITE_INODE_HEADROOM' \
			"$boundary_source"
	then
		fail 'deploy admission omits the tenant quota'
	fi
	grep -Fq 'write_kib=$((AJO_APP_QUOTA_KIB + AJO_DEPLOY_WRITE_KIB_HEADROOM))' \
		"$boundary_source" ||
		fail 'deploy admission does not reserve tenant quota plus delivery headroom'
	grep -Fq 'write_inodes=$((AJO_APP_QUOTA_INODES + AJO_DEPLOY_WRITE_INODE_HEADROOM))' \
		"$boundary_source" ||
		fail 'deploy admission does not reserve tenant inodes plus delivery headroom'
	grep -Fq 'check_floor initialize' "$boundary_source" ||
		fail 'first boot can report resource boundaries without measuring filesystem headroom'
	if ! grep -Fq 'mv -f -- "$storage_temp"' "$boundary_source" ||
		! grep -Fq '"$storage_state_dir/last.tsv"' "$boundary_source"
	then
		fail 'the storage decision is not rename-published'
	fi
}

# Project identity comes only from the exact, root-owned port registry; both
# quota assignment paths read every value back before returning success.
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'ajo.ports.state/v1' "$boundary_source" ||
		fail 'the quota helper does not validate the port registry schema'
	grep -Fq 'seen_name[$2]++ || seen_port[$3]++' "$boundary_source" ||
		fail 'the quota helper accepts colliding registry identities'
	grep -Fq 'project_id=$((AJO_APP_PROJECT_ID_BASE + claimed_port))' \
		"$boundary_source" ||
		fail 'an App project ID is not derived from its durable claimed port'
	grep -Fq '/usr/sbin/setquota -P "$limit_project" 0 "$limit_kib"' \
		"$boundary_source" ||
		fail 'the root helper does not assign project quota limits'
	grep -Fq '/bin/chattr -R -p "$project_id" "$project_root"' \
		"$boundary_source" ||
		fail 'the root helper does not normalize existing App data inodes'
	grep -Fq -- '-exec /bin/chattr +P {} +' "$boundary_source" ||
		fail 'the root helper does not set project inheritance on every directory'
	grep -Fq 'verify_project_tree "$project_root" "$project_id"' \
		"$boundary_source" ||
		fail 'project assignment has no complete inode readback'
	grep -Fq 'case $2 in *P*) ;; *) exit 1 ;; esac' "$boundary_source" ||
		fail 'project inheritance is not read back on every directory'
	grep -Fq 'verify_project_limit "$project_id" "$project_kib" "$project_inodes"' \
		"$boundary_source" ||
		fail 'a written project limit is not read back'
	# The limit is written only after the tree carries the project: a project
	# that owns no inode is absent from the quota report, so the readback
	# would be asserting something that cannot exist yet.
	awk '
		/^normalize_project_tree\(\)/ { inside = 1 }
		inside && /verify_project_tree "\$project_root"/ { claimed = NR }
		inside && /set_project_limit "\$project_id"/ { written = NR }
		inside && /^}/ { exit }
		END { exit claimed && written && claimed < written ? 0 : 1 }
	' "$boundary_source" ||
		fail 'the project limit is written before the tree carries the project'
	grep -Fq 'initialize_backup_quota' "$boundary_source" ||
		fail 'first boot does not apply the backup project quota'
}
[ "$(grep -Fc '/usr/sbin/setquota -P' "$boundary_source")" -eq 1 ] ||
	fail 'project limits have an assignment path outside the read-back helper'
[ "$(grep -Fc '/bin/chattr -R -p' "$boundary_source")" -eq 1 ] ||
	fail 'project IDs have an assignment path outside the read-back normalizer'

quota_initialize_order=$(awk '
	index($0, "initialize_backup_quota ||") { quota = NR }
	index($0, "check_floor initialize ||") { floor = NR }
	END {
		if (quota && floor) print quota "|" floor
		else exit 1
	}
' "$boundary_source") || fail 'cannot inspect first-boot quota ordering'
IFS='|' read -r backup_quota_line initial_floor_line <<EOF
$quota_initialize_order
EOF
[ "$backup_quota_line" -lt "$initial_floor_line" ] ||
	fail 'first boot measures its floor before applying the backup quota'

# /ajo is an inner cgroup ancestor that crun must traverse as uid 1000. Its
# mode is explicit because the root helper runs under umask 077.
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq '/bin/busybox chmod 0755 "$cgroup_base"' "$boundary_source" ||
		fail 'the /ajo cgroup ancestor inherits a non-traversable root umask'
	grep -Fq "stat -c '%u:%g:%a' \"\$cgroup_base\")\" = '0:0:755'" \
		"$boundary_source" ||
		fail 'the /ajo cgroup ancestor mode and ownership are not read back'
}
grep -Fq 'for controller in memory cpu pids' "$boundary_source" ||
	fail 'the cgroup boundary does not require all three controllers'

# Delegation follows the kernel's own list exactly. The App directory grants
# child creation, but controller limits remain root-owned and cannot be raised
# by the operator.
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'delegate_source=/sys/kernel/cgroup/delegate' "$boundary_source" ||
		fail 'the helper does not obtain the kernel delegation interface'
	grep -Fq '/bin/busybox chown 1000:1000 "$delegate_path"' \
		"$boundary_source" ||
		fail 'the kernel delegatable files are not granted to the operator'
	grep -Fq '/bin/busybox chown 1000:1000 "$delegation_parent"' \
		"$boundary_source" ||
		fail 'the operator cannot create the runtime payload leaf'
	grep -Fq 'memory.max | cpu.max | pids.max) return 1 ;;' "$boundary_source" ||
		fail 'a parent limit file can enter the delegated set'
	grep -Fq 'case $delegated_set in' "$boundary_source" ||
		fail 'delegation verification does not reject extra operator-owned files'
	grep -Fq '*" $parent_name "*) ;;' "$boundary_source" ||
		fail 'delegation verification is not exact against the kernel list'
	grep -Fq '"$limit_parent/$limit_file")" = '\''0:0'\''' \
		"$boundary_source" ||
		fail 'parent limit ownership is not verified as root'
}
if grep -Eq 'chown[[:space:]]+(-R|--recursive)' "$boundary_source"; then
	fail 'the cgroup delegation uses a recursive chown'
fi

# The caller PID is not an authority supplied as a number: it must be the
# nearest uid-1000 ancestor of the root helper, and it is checked again before
# root performs the move.
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'walk_pid=$$' "$boundary_source" ||
		fail 'launcher validation does not walk from the helper process'
	grep -Fq '[ "$walk_pid" = "$requested_launcher" ]' "$boundary_source" ||
		fail 'an arbitrary uid-1000 ancestor can be selected as launcher'
	grep -Fq '[ "$process_euid" -eq 1000 ]' "$boundary_source" ||
		fail 'launcher validation does not require operator ownership'
	[ "$(grep -Fc 'validate_launcher_pid "$launcher_pid"' "$boundary_source")" -eq 2 ] ||
		fail 'the synchronous launcher identity is not rechecked before seeding'
	grep -Fq 'printf '\''%s\n'\'' "$launcher_pid" > "$launcher_cgroup/cgroup.procs"' \
		"$boundary_source" ||
		fail 'root does not seed the validated launcher into its leaf'
}

# The bounded App node is process-free, exposes all three controllers to its
# children and accepts only the launcher plus full-ID libpod topology.
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
for boundary_contract in \
	'parent_process_free "$app_cgroup"' \
	'"$app_cgroup/cgroup.subtree_control"' \
	'verify_known_topology "$app_cgroup"' \
	'verify_exact_topology "$app_cgroup" "$container_id"' \
	'"/ajo/$verify_app_name/libpod-$container_id"'
do
	grep -Fq "$boundary_contract" "$boundary_source" ||
		fail "the launch boundary omits: $boundary_contract"
done
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
for limit_readback in \
	'cat "$limit_parent/memory.max")" =' \
	'cat "$limit_parent/cpu.max")" =' \
	'cat "$limit_parent/pids.max")" ='
do
	grep -Fq "$limit_readback" "$boundary_source" ||
		fail "the launch boundary omits limit readback: $limit_readback"
done
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
grep -Fq 'limit_can_tighten "$limit_kind" "$current_limit" "$expected_limit"' \
	"$boundary_source" ||
	fail 'prepare can weaken an existing tighter limit to make launch succeed'

launch_boundary_order=$(awk '
	index($0, "app-boundary prepare") { prepare = NR }
	index($0, "container_id=$(podman run") { run = NR }
	index($0, "app-boundary verify") { verify = NR }
	index($0, "printf '\''%s\\n'\'' \"$container_id\"") { success = NR }
	END {
		if (prepare && run && verify && success)
			print prepare "|" run "|" verify "|" success
		else
			exit 1
	}
' "$app_launcher") || fail 'cannot inspect the synchronous launch boundary ordering'
IFS='|' read -r prepare_line run_line verify_line launch_success_line <<EOF
$launch_boundary_order
EOF
[ "$prepare_line" -lt "$run_line" ] && [ "$run_line" -lt "$verify_line" ] &&
	[ "$verify_line" -lt "$launch_success_line" ] ||
	fail 'app-launch does not order prepare, OCI create, verify and ID publication'

# Seeding and the explicit OCI destination are independent controls. The
# launcher also proves its own membership before it is allowed to invoke
# podman.
# Literal launcher source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq -- '--cgroups=no-conmon --cgroup-parent="/ajo/$app"' \
		"$app_launcher" ||
		fail 'podman run omits a launch-precondition control'
	grep -Fq 'expected="/ajo/$app/.launcher"' "$app_launcher" ||
		fail 'app-launch does not verify its seeded membership'
	grep -Fq '/proc/self/cgroup' "$app_launcher" ||
		fail 'app-launch does not read back its own cgroup membership'
}
# Literal launcher source under test, not an expansion here.
# shellcheck disable=SC2016
grep -Fq 'podman rm -f "$app"' "$app_launcher" ||
	fail 'a failed post-create verification leaves its container behind'

# Migration cannot retroactively establish the launch guarantee. The helper
# contains no process-tree walk and verify only stops or kills on drift.
if grep -Eq 'migration_pass|pgrep[[:space:]]+-P|tree_children' "$boundary_source"; then
	fail 'a baked helper still performs post-exec process-tree migration'
fi
# Literal helper source under test, not an expansion here.
# shellcheck disable=SC2016
if grep -Fq '"$app_cgroup/cgroup.procs"' "$boundary_source"; then
	fail 'a baked helper can still move a post-exec tenant into the App parent'
fi
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq "podman stop --time 5 '\$stop_app_name'" "$boundary_source" ||
		fail 'verification drift does not stop the App'
	grep -Fq "podman kill --signal KILL '\$stop_app_name'" "$boundary_source" ||
		fail 'verification drift has no kill fallback'
}

# app-resume is the only baked entry point that may call podman start. It is a
# one-shot prepared launcher, and every caller that can recreate OCI runtime
# state routes through it. Typed restart is stop followed by resume.
resume_boundary_order=$(awk '
	index($0, "app-boundary prepare") { prepare = NR }
	index($0, "podman start") { start = NR }
	index($0, "app-boundary verify") { verify = NR }
	END {
		if (prepare && start && verify)
			print prepare "|" start "|" verify
		else
			exit 1
	}
' "$app_resume") || fail 'cannot inspect the seeded resume ordering'
IFS='|' read -r resume_prepare_line resume_start_line resume_verify_line <<EOF
$resume_boundary_order
EOF
[ "$resume_prepare_line" -lt "$resume_start_line" ] &&
	[ "$resume_start_line" -lt "$resume_verify_line" ] ||
	fail 'app-resume does not prepare before start and verify after it'
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'expected="/ajo/$app/.launcher"' "$app_resume" ||
		fail 'app-resume does not verify its seeded membership'
	[ "$(grep -Fc '/usr/local/libexec/ajo/app-resume "$app"' "$ops_agent")" -eq 2 ] ||
		fail 'typed start and restart bypass app-resume'
	grep -Fq '/usr/local/libexec/ajo/app-resume "$restart_app" 9>&-' \
		"$guest_root/etc/local.d/restart-apps.start" ||
		fail 'boot relaunch bypasses app-resume'
	grep -Fq '/usr/local/libexec/ajo/app-resume "$app"' \
		"$guest_root/usr/local/libexec/ajo/app-restore" ||
		fail 'restore bypasses app-resume'
}
for direct_restart_caller in \
	"$ops_agent" \
	"$guest_root/etc/local.d/restart-apps.start" \
	"$guest_root/usr/local/libexec/ajo/app-restore"
do
	if grep -Eq 'podman[[:space:]]+(start|restart)([[:space:]]|$)' \
		"$direct_restart_caller"
	then
		fail "a restart caller bypasses app-resume: $direct_restart_caller"
	fi
done
app_deploy=$guest_root/usr/local/libexec/ajo/app-deploy
[ "$(grep -Ec 'podman[[:space:]]+start([[:space:]]|$)' "$app_resume")" -eq 1 ] ||
	fail 'app-resume does not own exactly one direct podman start site'
# Literal helper source under test, not an expansion here.
# shellcheck disable=SC2016
grep -Fq 'timeout 120 "$lib/app-resume" "$app" 9>&- >/dev/null' "$app_deploy" ||
	fail 'legacy rollback bypasses the prepared resume seam'
direct_start_sites=$(grep -RlE 'podman[[:space:]]+start([[:space:]]|$)' \
	"$guest_root/usr/local/libexec/ajo" "$guest_root/etc/local.d" | sort) ||
	fail 'cannot locate the baked podman start entry point'
[ "$direct_start_sites" = "$app_resume" ] ||
	fail 'a baked helper outside app-resume calls podman start'
if grep -R -Eq 'podman[[:space:]]+restart([[:space:]]|$)' \
	"$guest_root/usr/local/libexec/ajo" "$guest_root/etc/local.d"
then
	fail 'a baked lifecycle path still calls podman restart directly'
fi

# The minute sweep is strict verification: it delegates to the read-only proof
# and publishes drift after app-boundary has stopped the App. It never repairs.
assert_mode "$guest_root/usr/local/libexec/ajo/contain-apps" 755
assert_mode "$guest_root/var/lib/ajo-state/contain" 755
contain_source=$guest_root/usr/local/libexec/ajo/contain-apps
grep -Fq 'su -s /bin/ash ajo-ops' "$contain_source" ||
	fail 'the sweep does not ask podman through the operator'
# Literal sweep source under test, not expansions here.
# shellcheck disable=SC2016
grep -Fq '"$boundary" verify "$app_name"' "$contain_source" ||
	fail 'the drift sweep does not strictly re-prove the launch boundary'
if grep -Eq 'prepare|cgroup\.procs[[:space:]]*>' "$contain_source"; then
	fail 'the strict containment sweep attempts a repair'
fi
# Every run publishes its outcome (live 2026-08-10: cron discards stderr,
# so a sweep that only complained there ran blind for nine minutes). A
# failed operator listing is a failed SWEEP, published and exit 1 -- never
# an empty list mistaken for an empty host.
grep -Fq 'ajo.contain.state/v1' "$contain_source" ||
	fail 'the containment sweep does not publish its projection'
# crond runs root jobs from /root; busybox su cannot put the operator there
# and dies before podman runs (live capture 2026-08-10). The sweep pins its
# own working directory.
grep -Fqx 'cd /' "$contain_source" ||
	fail 'the sweep depends on a working directory the operator cannot enter'
grep -Fq 'publish failed operator_listing_failed 0' "$contain_source" ||
	fail 'a failed container listing would pass as an empty host'
grep -Fq 'failure_reason=boundary_did_not_land' "$contain_source" ||
	fail 'a drifted cgroup would not be named in the projection'
grep -Fq "publish ok '' \"\$contained\"" "$contain_source" ||
	fail 'a clean sweep does not publish its count'
# shellcheck disable=SC2016
grep -Fq 'mv -f -- "$contain_temp" "$contain_state_dir/last.tsv"' \
	"$contain_source" ||
	fail 'the containment projection is not rename-published'
grep -Fqx '* * * * * /usr/local/libexec/ajo/contain-apps' \
	"$guest_root/etc/crontabs/root" ||
	fail 'the root crontab does not schedule the containment sweep'

# The App-data backup sweep (L3, 2026-08-10): every leaf becomes a
# checksummed archive read back whole, and every run publishes -- silence
# is never a pass. The pins hold the load-bearing pieces: the freezer
# around the tar (judged by reading it back, both ways -- rootless pause
# is not the operator's on this host, measured), the user namespace for
# the walk, the read-back, the operator boundary of a failed listing, the
# schedule, and the restore's gates.
assert_mode "$guest_root/usr/local/libexec/ajo/backup-apps" 755
assert_mode "$guest_root/usr/local/libexec/ajo/app-restore" 755
assert_mode "$guest_root/var/lib/ajo-state/backup" 755
assert_mode "$guest_root/var/lib/ajo-backups" 700
backup_source=$guest_root/usr/local/libexec/ajo/backup-apps
grep -Fq 'ajo.backup.state/v1' "$backup_source" ||
	fail 'the backup sweep does not publish its projection'
grep -Fq 'cgroup.freeze' "$backup_source" ||
	fail 'a running App would be tarred mid-write'
grep -Fq 'did not thaw' "$backup_source" ||
	fail 'an App left frozen after its backup would pass silently'
grep -Fqx 'max_apparent_bytes=536870912' "$backup_source" ||
	fail 'the backup sweep lost its apparent-byte refusal budget'
grep -Fqx 'max_entries=50000' "$backup_source" ||
	fail 'the backup sweep lost its entry-count refusal budget'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'du -sxb "$leaf"' "$backup_source" ||
		fail 'the backup sweep does not measure sparse holes by apparent size'
	grep -Fq 'find "$leaf" -xdev -exec' "$backup_source" ||
		fail 'the backup sweep does not count entries without crossing filesystems'
	grep -Fq 'for entry do printf x; done' "$backup_source" ||
		fail 'the backup entry count can be amplified by hostile path text'
	grep -Fq 'exceeds its backup budget' "$backup_source" ||
		fail 'an over-budget leaf is not refused loudly'
	grep -Fq '"$boundary" floor backup' "$backup_source" ||
		fail 'the backup sweep can write without preserving the host floor'
	grep -Fq 'publish failed host_floor_low' "$backup_source" ||
		fail 'a low-floor backup refusal is not published'
	grep -Fq 'operation_timeout=300' "$backup_source" ||
		fail 'the backup archiver has no hard time budget'
	grep -Fq 'timeout -k 5 "$operation_timeout"' "$backup_source" ||
		fail 'the backup archiver is not killed after its hard timeout'
	grep -Fq 'archive_memory_max=67108864' "$backup_source" ||
		fail 'the backup worker has no documented memory ceiling'
	grep -Fq 'archive_cpu_max="50000 100000"' "$backup_source" ||
		fail 'the backup worker has no documented CPU ceiling'
	for backup_cgroup_contract in \
		'archive_cgroup=$cgroup_base/.backup-$$' \
		'"$archive_cgroup/memory.max"' \
		'"$archive_cgroup/cpu.max"' \
		'"$cgroup_path/cgroup.procs"' \
		'kill -KILL "$worker_pid"'
	do
		grep -Fq "$backup_cgroup_contract" "$backup_source" ||
			fail "the backup worker cgroup omits: $backup_cgroup_contract"
	done
	# A timeout kills the constrained child. A signal kills the sweep. Both paths
	# converge on EXIT cleanup, which first reaps any worker still in the backup
	# cgroup and then judges the thaw before it can leave the host.
	grep -Fq 'trap cleanup EXIT' "$backup_source" ||
		fail 'the backup sweep has no exit cleanup'
	grep -Fq 'frozen_app=$app' "$backup_source" ||
		fail 'the cleanup cannot name the App it must thaw'
}
backup_cleanup=$(awk '
	$0 == "cleanup() {" { capture = 1 }
	capture { print }
	capture && $0 == "}" { found = 1; exit }
	END { exit found ? 0 : 1 }
' "$backup_source") || fail 'cannot inspect backup exit cleanup'
cleanup_worker_line=$(printf '%s\n' "$backup_cleanup" |
	grep -n 'stop_workers' | cut -d: -f1)
cleanup_thaw_line=$(printf '%s\n' "$backup_cleanup" |
	grep -n "thaw \"\$frozen_app\"" | cut -d: -f1)
[ -n "$cleanup_worker_line" ] && [ -n "$cleanup_thaw_line" ] &&
	[ "$cleanup_worker_line" -lt "$cleanup_thaw_line" ] ||
	fail 'backup exit cleanup does not stop the archiver before thawing the App'
grep -Fq 'su -s /bin/ash ajo-ops' "$backup_source" ||
	fail 'the sweep does not cross to the operator for podman'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq "exec podman unshare tar -czf '\$archive_temp' -C '\$data_root' '\$app'" \
		"$backup_source" ||
		fail 'the sweep does not archive exactly the leaf inside the user namespace'
	grep -Fq 'tar -tzf "$archive_temp"' "$backup_source" ||
		fail 'an archive that cannot be read back would count as a backup'
	grep -Fq 'mv -f -- "$backup_temp" "$backup_state_dir/last.tsv"' \
		"$backup_source" ||
		fail 'the backup projection is not rename-published'
}
grep -Fq 'publish failed operator_listing_failed' "$backup_source" ||
	fail 'a failed container listing would pass as an idle host'
grep -Fqx 'cd /' "$backup_source" ||
	fail 'the backup sweep depends on a working directory cron cannot grant'
grep -Fq '/var/lib/ajo-env' "$backup_source" ||
	fail 'the sweep no longer states that env files never enter a backup'
grep -Fqx '17 3 * * * /usr/local/libexec/ajo/backup-apps' \
	"$guest_root/etc/crontabs/root" ||
	fail 'the root crontab does not schedule the backup sweep'
restore_source=$guest_root/usr/local/libexec/ajo/app-restore
grep -Fq 'does not match its checksum' "$restore_source" ||
	fail 'the restore would accept an archive its checksum disowns'
grep -Fq 'no checksum sidecar beside the archive' "$restore_source" ||
	fail 'the restore would accept an archive with nothing to verify against'
grep -Fq 'member outside the App leaf' "$restore_source" ||
	fail 'a foreign archive member could overwrite another App'
grep -Fq 'pre-restore' "$restore_source" ||
	fail 'the restore would destroy the current leaf instead of setting it aside'
# shellcheck disable=SC2016
grep -Fq '/usr/local/libexec/ajo/app-resume "$app"' "$restore_source" ||
	fail 'restore can restart an App without a seeded launcher'
awk '/eval/ { found = 1 } END { exit found ? 0 : 1 }' "$backup_source" &&
	fail 'the backup sweep contains an eval' || :
awk '/eval/ { found = 1 } END { exit found ? 0 : 1 }' "$restore_source" &&
	fail 'the app restore contains an eval' || :

# The preview lifecycle (design/01 rule 30, ratified 2026-08-08): seven
# days after the last successful deploy, the retirement is TOTAL, and the
# claim release exists only for previews -- production and staging keep
# their ports for life. The signed link is the privacy: a preview's server
# blocks include a 0600 guard nginx enforces before the App sees a request,
# and the secret crosses stdout exactly once.
assert_mode "$guest_root/var/lib/ajo-state/previews" 755
assert_mode "$guest_root/etc/nginx/ajo-guards" 700
assert_mode "$guest_root/usr/local/libexec/ajo/port-release" 755
assert_mode "$guest_root/usr/local/libexec/ajo/preview-sweep" 755
assert_mode "$guest_root/etc/periodic/daily/ajo-preview-sweep" 755
grep -Fq 'only a preview releases its claim' \
	"$guest_root/usr/local/libexec/ajo/port-release" ||
	fail 'port-release would release a production claim'
grep -Fq 'staging keeps its port for life' \
	"$guest_root/usr/local/libexec/ajo/port-release" ||
	fail 'port-release would release a staging claim'
preview_sweep=$guest_root/usr/local/libexec/ajo/preview-sweep
grep -Fq 'ttl=604800' "$preview_sweep" ||
	fail 'the preview sweep lost its seven days'
grep -Fq 'ajo.previews.state/v1' "$preview_sweep" ||
	fail 'the preview sweep does not publish its projection'
grep -Fq 'port-release' "$preview_sweep" ||
	fail 'the retirement does not release the claim'
# Literal source text under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq '$2 !~ /^staging\./' "$preview_sweep" ||
		fail 'the sweep would expire staging'
	grep -Fq 'podman rmi -f' "$preview_sweep" &&
		fail 'rmi -f cascades into containers sharing the image id (measured)'
	grep -Fq 'rm -rf "/var/lib/ajo-data/$preview_name"' "$preview_sweep" ||
		fail 'the retirement leaves the data leaf behind'
	grep -Fq 'set $ajo_preview_grant 0;' "$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'the preview guard lost its default-deny'
	grep -Fq 'set $ajo_preview_cookie "";' "$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'the preview guard has no empty cookie default for a 403 response'
	grep -Fq 'if ($arg_preview = "%s") { set $ajo_preview_grant 1; set $ajo_preview_cookie "ajo_preview=%s; Path=/; Secure; HttpOnly"; }' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'a valid preview argument no longer grants access and mints its cookie'
	grep -Fq 'if ($cookie_ajo_preview = "%s") { set $ajo_preview_grant 1; }' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'an existing preview cookie no longer grants access'
	# The guard runs in the server rewrite phase, before location matching:
	# without an explicit exemption the CA's challenge gets the 403 and a
	# preview can never obtain its certificate (live 2026-08-10). The
	# escaped dot is part of the contract -- a lax pattern would open the
	# preview to any /Xwell-known/... path.
	grep -Fq 'if ($uri ~ "^/\.well-known/acme-challenge/") { set $ajo_preview_grant 1; set $ajo_preview_cookie ""; }' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'the preview guard blocks ACME or leaks a cookie on its response'
	grep -Fq 'add_header Set-Cookie $ajo_preview_cookie always;' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'the preview guard does not omit Set-Cookie when its value is empty'
	grep -Fq 'add_header Set-Cookie "ajo_preview=' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" &&
		fail 'the preview secret is still emitted in an unconditional response header'
	grep -Fq 'include /etc/nginx/ajo-guards/$app_name.conf*;' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'the plain vhost does not include the guard'
	grep -Fq 'include /etc/nginx/ajo-guards/$block_name.conf*;' \
		"$guest_root/usr/local/libexec/ajo/renew-cert" ||
		fail 'the TLS block does not include the guard -- https would bypass the link'
	grep -Fq 'preview-link: https://%s/?preview=%s' \
		"$guest_root/usr/local/libexec/ajo/app-vhost" ||
		fail 'the deploy never learns the signed link'
}
grep -Fq '/usr/local/libexec/ajo/preview-sweep' \
	"$guest_root/etc/periodic/daily/ajo-preview-sweep" ||
	fail 'the daily hook does not call the preview sweep'

# The host's clock: renewal is scheduled by wall clock and acme-client's
# validation requires a sane one. Resident busybox ntpd -- the applet and
# its init script already ship in the closure; a one-shot would leave the
# clock drifting between runs on the machine whose certificates depend
# on it.
[ -L "$guest_root/etc/runlevels/default/ntpd" ] ||
	fail 'ntpd is not enabled in the default runlevel'
grep -Fqx 'NTPD_OPTS="-N -p pool.ntp.org"' "$guest_root/etc/conf.d/ntpd" ||
	fail 'the ntpd configuration lost its pool'
# One authority, one configuration, one caller. This block exists because the
# alternative shipped and was wrong: two configurations with a flag to choose
# between them meant the daily hook -- which passes no flag -- ran against
# production, on a path that had never executed anywhere. Every certificate this
# project has obtained came from staging.
render_acme_body=$(function_body render_acme_authority "$guest_subject") ||
	fail 'cannot inspect the ACME configuration renderer'
printf '%s\n' "$render_acme_body" | grep -Fq 'challengedir' ||
	fail 'the ACME configuration names no challenge directory'

# Exactly one authority is rendered, and the wrapper takes no argument that could
# select another.
acme_renders=$(printf '%s\n' "$render_body" | grep -c 'render_acme_authority ')
[ "$acme_renders" -eq 1 ] ||
	fail "first boot renders $acme_renders ACME configurations, not one"
grep -Fq 'renew-cert: takes no arguments' "$renew_source" ||
	fail 'the renewal wrapper accepts an argument that could pick another authority'
grep -Fq 'acme-client-staging.conf' "$image_subject" "$repo_root"/src/guest/*.sh &&
	fail 'a second ACME configuration still exists to diverge from'

# And the authority the image declares is the one it renders. These are two
# literals in two functions that nothing else ties together.
declared_authority=$(grep -m1 '^AJO_ACME_AUTHORITY=' "$guest_subject" | cut -d= -f2)
declared_directory=$(grep -m1 '^AJO_ACME_DIRECTORY=' "$guest_subject" | cut -d= -f2)
[ -n "$declared_authority" ] && [ -n "$declared_directory" ] ||
	fail 'the image declares no ACME authority'
# A staging authority must name a staging directory and the reverse. Crossing
# them is how a host quietly talks to the CA nobody meant.
case $declared_authority in
	*staging*) authority_stages=yes ;;
	*) authority_stages=no ;;
esac
case $declared_directory in
	*acme-staging*) directory_stages=yes ;;
	*) directory_stages=no ;;
esac
[ "$authority_stages" = "$directory_stages" ] ||
	fail 'the declared ACME authority and directory disagree about staging'
# The authority is production, by decision (2026-08-03): staging certificates
# cannot be looked at behind the .dev HSTS preload, so every live session went
# through a tunnel. A quiet revert to staging would bring the tunnel back
# without a word -- this pin makes the choice loud.
[ "$declared_directory" = 'https://acme-v02.api.letsencrypt.org/directory' ] ||
	fail 'the declared ACME directory is not Let'"'"'s Encrypt production'
# Source text matched literally: the point is that first boot passes the declared
# constants rather than any literal of its own.
# shellcheck disable=SC2016
printf '%s\n' "$render_body" | grep -Fq 'render_acme_authority "$AJO_ACME_AUTHORITY" "$AJO_ACME_DIRECTORY"' ||
	fail 'first boot does not render the authority the image declares'

# The precondition that makes out-of-band recovery possible at all. Verified
# live on 2026-07-26: DigitalOcean's Recovery ISO -- an Ubuntu 24.04 that knows
# nothing about this image -- detected and auto-mounted the disk, and root read
# the 0600 receipt inside its 0700 directory. It could do that because the layout
# is ordinary: one GPT partition named `root`, holding one ext4.
#
# Nothing in the repository can test the rescue environment. What it can test is
# the shape that made the rescue environment able to read us, which is the thing
# a future change would break.
# No fallback to the whole module. This used to degrade to grepping all of
# src/providers/digitalocean.sh if the function could not be found, and `label: gpt`
# matches somewhere in 4,500 lines no matter where the layout moved -- so the
# guard would have gone quiet exactly when the thing it guards was renamed.
disk_layout=$(function_body partition_image) ||
	fail 'cannot inspect the sealed image disk layout'
printf '%s\n' "$disk_layout" | grep -Fq "'label: gpt'" ||
	fail 'sealed image no longer builds a GPT, which out-of-band recovery relies on'
printf '%s\n' "$disk_layout" | grep -Fq 'name=root,type=L' ||
	fail 'sealed image no longer names the root partition, which rescue tooling keys on'
grep -Fq 'mkfs.ext4' "$image_subject" ||
	fail 'sealed image no longer uses ext4, which a rescue environment can mount unaided'
grep -Fq -- '-O quota,project,^64bit' "$image_subject" ||
	fail 'sealed ext4 root is not born with quota and project features'
grep -Fq 'quotatype=prjquota' "$image_subject" ||
	fail 'sealed ext4 root does not allocate its internal project quota inode'
grep -Fq 'relatime,prjquota' "$image_subject" ||
	fail 'sealed ext4 root does not mount with project quota accounting'
grep -Fq 'rootflags=ro,prjquota' "$image_subject" ||
	fail 'the initial root mount is not read-only with project quotas active'
grep -Fq \
	'modules=quota_tree,quota_v2,ext4,virtio_pci,virtio_blk' \
	"$image_subject" ||
	fail 'the boot entry does not load project quota formats before ext4'
grep -Fq "guest_quota_module_path \"\$guest_initramfs_kernel_release\" quota_tree" \
	"$image_subject" ||
	fail 'mkinitfs does not receive the kernel package quota tree module'
grep -Fq "guest_quota_module_path \"\$guest_initramfs_kernel_release\" quota_v2" \
	"$image_subject" ||
	fail 'mkinitfs does not receive the kernel package quota v2 module'
grep -Fq "/sbin/mkinitfs \"\$guest_initramfs_kernel_release\"" \
	"$image_subject" ||
	fail 'the quota-aware initramfs is not regenerated inside the guest root'
grep -Fq 'Project quota inode' "$image_subject" ||
	fail 'sealed root inspection does not require the internal project quota inode'
[ "$(grep -Fc 'if ! verify_root_quota_features; then' "$guest_subject")" -eq 2 ] ||
	fail 'root growth does not verify quota features before and after resize'

initramfs_kernel=6.18.44-test-virt
initramfs_modules=$guest_root/lib/modules/$initramfs_kernel/kernel/fs/quota
initramfs_fixture=$test_root/initramfs-fixture
initramfs_fixture_modules=$initramfs_fixture/lib/modules/$initramfs_kernel/kernel/fs/quota
mkdir -p \
	"$guest_root/etc/mkinitfs/features.d" \
	"$initramfs_modules" \
	"$initramfs_fixture_modules"
: > "$initramfs_modules/quota_tree.ko.gz"
: > "$initramfs_modules/quota_v2.ko.gz"
: > "$initramfs_fixture_modules/quota_tree.ko.gz"
: > "$initramfs_fixture_modules/quota_v2.ko.gz"
printf '%s\n' \
	'features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio"' \
	> "$guest_root/etc/mkinitfs/mkinitfs.conf"
AJO_TEST_MKINITFS=true
if ! run_image_function configure_root_initramfs \
	> "$stdout_file" 2> "$stderr_file"
then
	reason=$(cat "$stderr_file")
	fail "sealed image could not configure the quota-aware initramfs: $reason"
fi
AJO_TEST_MKINITFS=false
grep -Fqx "$initramfs_kernel" "$test_root/mkinitfs.kernel" ||
	fail 'mkinitfs did not receive the installed kernel release'
awk '
	NR == 1 {
		valid = $0 == "kernel/fs/quota/quota_tree.ko.gz"
	}
	NR == 2 {
		valid = valid && $0 == "kernel/fs/quota/quota_v2.ko.gz"
	}
	END { exit NR == 2 && valid ? 0 : 1 }
' "$guest_root/etc/mkinitfs/features.d/ajo-root.modules" ||
	fail 'mkinitfs quota feature does not name both kernel package modules'
grep -Fqx \
	'features="ata base cdrom ext4 keymap kms mmc nvme raid scsi usb virtio ajo-root"' \
	"$guest_root/etc/mkinitfs/mkinitfs.conf" ||
	fail 'mkinitfs quota feature is not enabled'
assert_mode "$guest_root/etc/mkinitfs/features.d/ajo-root.modules" 644
assert_mode "$guest_root/etc/mkinitfs/mkinitfs.conf" 644
write_initramfs_fixture() {
	(
		CDPATH='' cd -- "$initramfs_fixture"
		find . -print | sort > "$test_root/initramfs.paths"
		cpio -o -H newc < "$test_root/initramfs.paths" \
			> "$test_root/initramfs.cpio" 2> /dev/null
	) || fail 'cannot create initramfs quota fixture'
	gzip -9 -c "$test_root/initramfs.cpio" \
		> "$guest_root/boot/initramfs-virt" ||
		fail 'cannot compress initramfs quota fixture'
}
write_initramfs_fixture
run_image_function inspect_initramfs_quota \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed initramfs quota inspection rejected the valid fixture'
rm -f "$test_root/work/initramfs.cpio" \
	"$test_root/work/initramfs.list" "$test_root/work/initramfs.errors"
for missing_quota_module in quota_tree quota_v2; do
	rm -f "$initramfs_fixture_modules/$missing_quota_module.ko.gz"
	write_initramfs_fixture
	set +e
	run_image_function inspect_initramfs_quota \
		> "$stdout_file" 2> "$stderr_file"
	inspect_status=$?
	set -e
	[ "$inspect_status" -eq 1 ] ||
		fail "sealed root inspection accepted an initramfs without $missing_quota_module"
	grep -Fq \
		"sealed initramfs does not contain required project quota module: /lib/modules/$initramfs_kernel/kernel/fs/quota/$missing_quota_module.ko.gz" \
		"$stderr_file" ||
		fail "sealed root inspection emitted the wrong missing-$missing_quota_module error"
	rm -f "$test_root/work/initramfs.cpio" \
		"$test_root/work/initramfs.list" "$test_root/work/initramfs.errors"
	: > "$initramfs_fixture_modules/$missing_quota_module.ko.gz"
done

uploads_policy=$guest_root/etc/nginx/ajo-admin-uploads.conf
assert_mode "$uploads_policy" 644
cmp -s "$repo_root/src/guest/admin-uploads.conf" "$uploads_policy" ||
	fail 'installed admin upload policy differs from source'
uploads_ownership=$(printf '0:0\t%s' "$uploads_policy")
[ "$(grep -Fxc "$uploads_ownership" "$deployment_ownership")" -eq 1 ] ||
	fail 'admin upload policy ownership was not explicitly installed'
cp "$uploads_policy" "$test_root/uploads-policy.valid"
for policy_fault in mode content missing symlink; do
	case $policy_fault in
		mode) chmod 0666 "$uploads_policy"; expected_error='ownership or mode is invalid' ;;
		content)
			sed 's/client_max_body_size 512k;/client_max_body_size 1m;/' \
				"$test_root/uploads-policy.valid" > "$uploads_policy"
			expected_error='differs from authenticated source'
			;;
		missing) rm "$uploads_policy"; expected_error='is unavailable' ;;
		symlink)
			rm "$uploads_policy"
			ln -s "$test_root/uploads-policy.valid" "$uploads_policy"
			expected_error='is unavailable'
			;;
	esac
	set +e
	run_image_function inspect_ingress > "$stdout_file" 2> "$stderr_file"
	inspect_status=$?
	set -e
	[ "$inspect_status" -eq 1 ] ||
		fail "ingress inspection accepted an admin upload policy with $policy_fault"
	grep -Fq "guest admin upload policy $expected_error" "$stderr_file" ||
		fail "wrong admin upload policy $policy_fault error"
	rm -f "$uploads_policy"
	cp "$test_root/uploads-policy.valid" "$uploads_policy"
	chmod 0644 "$uploads_policy"
done

# The refusal half of floor row B6, baked because it names no hostname. The half
# that accepts belongs to first boot, which learns the name from the metadata
# service.
assert_mode "$guest_root/etc/nginx/nginx.conf" 644
grep -Fqx 'worker_rlimit_nofile 2048;' "$guest_root/etc/nginx/nginx.conf" ||
	fail 'nginx has no explicit worker FD budget'
grep -Eq '^[[:space:]]*worker_connections 1024;$' \
	"$guest_root/etc/nginx/nginx.conf" ||
	fail 'nginx has no explicit worker connection budget'
assert_mode "$guest_root/etc/nginx/http.d/01-connection-limits.conf" 644
grep -Fqx "limit_conn_zone \$binary_remote_addr zone=ajo_per_ip:1m;" \
	"$guest_root/etc/nginx/http.d/01-connection-limits.conf" ||
	fail 'nginx has no per-client connection zone'
grep -Fqx 'limit_conn_status 429;' \
	"$guest_root/etc/nginx/http.d/01-connection-limits.conf" ||
	fail 'nginx does not identify a connection-limit rejection'
assert_mode "$guest_root/etc/nginx/http.d/00-default.conf" 644
run_image_function inspect_ingress \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image ingress inspection rejected the valid fixture'
for ingress_directive in 'return 444;' 'ssl_reject_handshake on;'; do
	grep -Fq "$ingress_directive" \
		"$guest_root/etc/nginx/http.d/00-default.conf" ||
		fail "sealed image default site omits: $ingress_directive"
done
# Referencing a certificate that does not exist stops nginx from starting at
# all, which would take the refusal down with it.
grep -Fq 'ssl_certificate' "$guest_root/etc/nginx/http.d/00-default.conf" &&
	fail 'sealed image default site references a certificate'
# Everything the inspection requires, PLUS a hostname. The mutation has to be
# otherwise valid or it dies on a missing directive and proves nothing.
ingress_valid=$(cat "$guest_root/etc/nginx/http.d/00-default.conf")
printf '%s\nserver { server_name admin.example.com; return 444; }\n' \
	"$ingress_valid" > "$guest_root/etc/nginx/http.d/00-default.conf"
set +e
run_image_function inspect_ingress \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a default site naming a hostname'
grep -Fq 'names a hostname before first boot' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong named-vhost error'
printf '%s\n' "$ingress_valid" > "$guest_root/etc/nginx/http.d/00-default.conf"

# nginx ships its own catch-all with a second `listen 80 default_server`, which
# makes nginx refuse to start. The builder removes it; this proves the removal is
# checked rather than assumed.
printf '%s\n' 'server { listen 80 default_server; return 404; }' \
	> "$guest_root/etc/nginx/http.d/default.conf"
set +e
run_image_function inspect_ingress \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a second default server'
grep -Fq 'second site definition' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong duplicate-site error'
rm -f "$guest_root/etc/nginx/http.d/default.conf"

# The metadata seal. IMDS is read exactly once, by first boot, and the route is
# closed for good afterwards -- so the SHIPPED image must not carry the rule
# (first boot could never reach IMDS) and first boot installs it right after
# Owner access.
for seal_command in /usr/sbin/iptables /usr/sbin/iptables-save; do
	grep -Fq "$seal_command" \
		"$guest_root/usr/local/libexec/ajo/first-boot" ||
		fail "sealed image first boot omits metadata seal command: $seal_command"
done
# The boundary matters: "/usr/sbin/iptables" contains "/sbin/iptables", so a
# plain substring search would flag the correct path as the broken one.
grep -Eq '(^|[^r])/sbin/iptables' \
	"$guest_root/usr/local/libexec/ajo/first-boot" &&
	fail 'sealed image first boot uses a metadata seal path that does not exist'
run_image_function inspect_metadata_route \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image packet filter inspection rejected the valid fixture'
grep -Fq '169.254.169.254' "$guest_root/etc/iptables/rules-save" &&
	fail 'sealed image seals metadata before first boot can read it'
printf '%s\n' '*filter' '-A OUTPUT -d 169.254.169.254/32 -j DROP' 'COMMIT' \
	> "$guest_root/etc/iptables/rules-save"
set +e
run_image_function inspect_metadata_route \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a pre-sealed metadata route'
grep -Fq 'seals metadata before first boot' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong pre-sealed error'
printf '%s\n' '*filter' ':INPUT ACCEPT [0:0]' ':FORWARD ACCEPT [0:0]' \
	':OUTPUT ACCEPT [0:0]' 'COMMIT' > "$guest_root/etc/iptables/rules-save"

# Order is the contract: the seal goes in right after access-ready and before
# growth, so no later degradation leaves a host with Owner access unsealed.
printf '%s\n' "$(cat "$guest_root/usr/local/libexec/ajo/first-boot")" |
	awk '
		index($0, "[ajo] access-ready") { access = NR }
		index($0, "seal_metadata_route") && !/^seal_metadata_route\(\)/ {
			seal = NR
		}
		index($0, "grow_root_filesystem") && !/^grow_root_filesystem\(\)/ {
			grow = NR
		}
		END { exit access > 0 && seal > access && grow > seal ? 0 : 1 }
	' || fail 'sealed image does not seal the metadata route right after access'

# pasta opens /dev/net/tun to give a rootless container its own network. The
# image shipped passt with no module list, so publishing a port failed on a
# booted host. Turns red if the list is dropped, or loses tun.
for guest_module in tun xt_owner; do
	grep -Fqx "$guest_module" "$guest_root/etc/modules" ||
		fail "sealed image kernel module list omits $guest_module"
done
run_image_function inspect_guest_modules \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image module inspection rejected the valid fixture'
printf 'loop\n' > "$guest_root/etc/modules"
set +e
run_image_function inspect_guest_modules \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a module list without tun'
grep -Fq 'guest kernel module list omits tun' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong missing-tun error'
printf 'tun\n' > "$guest_root/etc/modules"
set +e
run_image_function inspect_guest_modules \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a module list without xt_owner'
grep -Fq 'guest kernel module list omits xt_owner' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong missing-xt_owner error'
printf '%s\n' tun xt_owner > "$guest_root/etc/modules"

# The seal must be the operator boundary, not a host-wide block. A host-wide
# DROP bricked the second boot: ajo-first-boot re-reads IMDS on EVERY boot, so
# it degraded, and OpenRC then refused to start sshd.
seal_body=$(function_body seal_metadata_route "$guest_subject") ||
	fail 'cannot inspect sealed image metadata seal'
printf '%s\n' "$seal_body" | grep -Fq -- '--uid-owner 1000' ||
	fail 'sealed image metadata seal is not scoped to the operator uid'

printf '%s\n' \
	'ajo-ops:100000:65536' \
	'root:165536:65536' > "$guest_root/etc/subuid"
set +e
run_image_function inspect_rootless_id_maps \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted an additional subuid range'
grep -Fq \
	'guest rootless ID map is not exactly one ajo-ops range: /etc/subuid' \
	"$stderr_file" ||
	fail 'sealed root inspection emitted the wrong additional-subuid error'
printf 'ajo-ops:100000:65536\n' > "$guest_root/etc/subuid"

printf 'ajo-ops:100001:65536\n' > "$guest_root/etc/subgid"
set +e
run_image_function inspect_rootless_id_maps \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted different subuid and subgid ranges'
grep -Fq 'guest ajo-ops subuid and subgid ranges differ' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong differing-range error'
printf 'ajo-ops:100000:65536\n' > "$guest_root/etc/subgid"

printf 'ajo-ops:100000:65535\n' > "$guest_root/etc/subuid"
printf 'ajo-ops:100000:65535\n' > "$guest_root/etc/subgid"
set +e
run_image_function inspect_rootless_id_maps \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted the wrong rootless ID range'
grep -Fq 'guest ajo-ops rootless ID range is invalid' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong rootless-range error'
printf 'ajo-ops:100000:65536\n' > "$guest_root/etc/subuid"
printf 'ajo-ops:100000:65536\n' > "$guest_root/etc/subgid"

AJO_TEST_FILE_OWNER=1000:1000
set +e
run_image_function inspect_rootless_id_maps \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
AJO_TEST_FILE_OWNER=0:0
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a user-owned rootless ID map'
grep -Fq \
	'guest rootless ID map ownership is invalid: /etc/subuid' \
	"$stderr_file" ||
	fail 'sealed root inspection emitted the wrong rootless-ID-owner error'

chmod 0600 "$guest_root/etc/subuid"
set +e
run_image_function inspect_rootless_id_maps \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted mode 0600 for /etc/subuid'
grep -Fq 'guest rootless ID map mode is invalid: /etc/subuid' \
	"$stderr_file" ||
	fail 'sealed root inspection emitted the wrong rootless-ID-mode error'
chmod 0644 "$guest_root/etc/subuid"

printf '#rc_cgroup_mode="unified"\n' > "$guest_root/etc/rc.conf"
run_image_function configure_openrc_cgroup_mode \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed image could not append the live OpenRC cgroup directive'
grep -Fqx '#rc_cgroup_mode="unified"' "$guest_root/etc/rc.conf" ||
	fail 'sealed image discarded the only commented OpenRC cgroup sample'
grep -Fqx 'rc_cgroup_mode="unified"' "$guest_root/etc/rc.conf" ||
	fail 'sealed image did not append the live OpenRC cgroup directive'

printf 'rc_cgroup_mode="legacy"\n' >> "$guest_root/etc/rc.conf"
set +e
run_image_function inspect_openrc_cgroup_mode \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted duplicate cgroup mode directives'
grep -Fq 'guest OpenRC cgroup mode directive is not unique' \
	"$stderr_file" ||
	fail 'sealed root inspection emitted the wrong duplicate-cgroup error'
printf '%s\n' \
	'#rc_cgroup_mode="unified"' \
	'rc_cgroup_mode="hybrid"' > "$guest_root/etc/rc.conf"
set +e
run_image_function inspect_openrc_cgroup_mode \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted hybrid cgroups'
grep -Fq 'guest OpenRC cgroup mode is not unified' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong cgroup-mode error'
sed -i 's/"hybrid"/"unified"/' "$guest_root/etc/rc.conf"

sed -i 's/--make-rshared/--make-private/' \
	"$guest_root/etc/local.d/mount-rshared.start"
set +e
run_image_function inspect_shared_root_mount \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a private-root boot hook'
grep -Fq 'guest shared-root boot hook is invalid' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong shared-root-hook error'
sed -i 's/--make-private/--make-rshared/' \
	"$guest_root/etc/local.d/mount-rshared.start"

AJO_TEST_FILE_OWNER=1000:1000
set +e
run_image_function inspect_shared_root_mount \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
AJO_TEST_FILE_OWNER=0:0
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a user-owned shared-root hook'
grep -Fq 'guest shared-root boot hook ownership or mode is invalid' \
	"$stderr_file" ||
	fail 'sealed root inspection emitted the wrong shared-root-owner error'

chmod 0644 "$guest_root/etc/local.d/mount-rshared.start"
set +e
run_image_function inspect_shared_root_mount \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a non-executable shared-root hook'
grep -Fq 'guest shared-root boot hook ownership or mode is invalid' \
	"$stderr_file" ||
	fail 'sealed root inspection emitted the wrong shared-root-mode error'
chmod 0755 "$guest_root/etc/local.d/mount-rshared.start"

rm "$guest_root/etc/runlevels/default/local"
set +e
run_image_function inspect_shared_root_mount \
	> "$stdout_file" 2> "$stderr_file"
inspect_status=$?
set -e
[ "$inspect_status" -eq 1 ] ||
	fail 'sealed root inspection accepted a disabled shared-root hook'
grep -Fq 'guest shared-root OpenRC hook is not enabled' "$stderr_file" ||
	fail 'sealed root inspection emitted the wrong shared-root-service error'
ln -s /etc/init.d/local "$guest_root/etc/runlevels/default/local"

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
# Conditional callers disable errexit; a failed copy must still stop installation.
set +e
(
	# shellcheck disable=SC2329
	cp() {
		if [ "$1" = "$repo_root/src/guest/apps-projection.sh" ]; then
			printf '#!/bin/sh\nexit 0\n' > "$2"
			return 1
		fi
		command cp "$@"
	}
	if run_image_function configure_apps_projection; then exit 0; else exit "$?"; fi
) > "$stdout_file" 2> "$stderr_file"
copy_status=$?
set -e
[ "$copy_status" -eq 1 ] || fail 'conditional guest installation accepted a failed copy'
grep -Fq 'cannot install guest source: apps-projection.sh' "$stderr_file" ||
	fail 'guest copy failure was not propagated explicitly'
# Program installation must stop at the failing operation even under an if caller.
program_trace=$test_root/program-trace
for program in app-vhost podman-run; do
	case $program in
		app-vhost) program_path=$guest_root/usr/local/libexec/ajo/app-vhost ;;
		podman-run) program_path=$guest_root/etc/local.d/podman-run.start ;;
	esac
	for program_fault in none copy owner mode readback syntax; do
		: > "$program_trace"
		set +e
		(
			# shellcheck disable=SC2329
			cp() {
				printf 'copy\n' >> "$program_trace"
				command cp "$@" || return 1
				[ "$program_fault" != copy ] || return 1
				if [ "$program_fault" = syntax ]; then printf 'if\n' > "$2"; fi
			}
			# shellcheck disable=SC2329
			chown() {
				[ "$#" -eq 2 ] && [ "$1" = 0:0 ] && [ "$2" = "$program_path" ] || return 1
				printf 'owner\n' >> "$program_trace"
				[ "$program_fault" != owner ]
			}
			# shellcheck disable=SC2329
			chmod() {
				printf 'mode\n' >> "$program_trace"
				[ "$program_fault" != mode ] || return 1
				command chmod "$@"
			}
			# shellcheck disable=SC2329
			stat() {
				printf 'readback\n' >> "$program_trace"
				if [ "$program_fault" = readback ]; then printf '700\n'; else "$real_stat" "$@"; fi
			}
			if run_image_function install_guest_program "$program.sh" "$program_path" 'guest test program'; then
				printf 'complete\n' >> "$program_trace"
				exit 0
			else exit "$?"; fi
		) > "$stdout_file" 2> "$stderr_file"
		program_status=$?
		set -e
		[ ! -s "$stdout_file" ] || fail 'guest program installation wrote stdout'
		expected_trace='copy'
		case $program_fault in none|owner|mode|readback|syntax) expected_trace="$expected_trace
owner" ;; esac
		case $program_fault in none|mode|readback|syntax) expected_trace="$expected_trace
mode" ;; esac
		case $program_fault in none|readback|syntax) expected_trace="$expected_trace
readback" ;; esac
		case $program_fault in
			none)
				expected_trace="$expected_trace
complete"
				[ "$program_status" -eq 0 ] && [ ! -s "$stderr_file" ] || fail 'guest program installation failed'
				cmp -s "$repo_root/src/guest/$program.sh" "$program_path" || fail 'installed program differs from source'
				assert_mode "$program_path" 755
				;;
			*)
				[ "$program_status" -eq 1 ] || fail "guest program accepted $program_fault failure"
				case $program_fault in
					copy) program_error="cannot install guest source: $program.sh" ;;
					owner) program_error='cannot own the guest test program' ;;
					mode) program_error="cannot set guest file mode: ${program_path#"$guest_root"}" ;;
					readback) program_error="guest file mode is invalid: ${program_path#"$guest_root"}" ;;
					syntax) program_error='guest test program has invalid ash syntax' ;;
				esac
				grep -Fqx "[ajo] [error] $program_error" "$stderr_file" || fail 'guest program emitted the wrong failure'
				;;
		esac
		observed_trace=$(cat "$program_trace")
		[ -n "$observed_trace" ] && [ "$observed_trace" = "$expected_trace" ] || fail 'guest program continued after failure or changed operation order'
	done
done

# The caller rejects both existing and dangling symlinks before any copy.
program_path=$guest_root/usr/local/libexec/ajo/app-vhost
program_outside=$test_root/program-outside
printf 'untouched\n' > "$program_outside"
for program_target in "$program_outside" "$test_root/program-missing"; do
	rm -f "$program_path"
	ln -s "$program_target" "$program_path"
	set +e
	run_image_function configure_app_vhost > "$stdout_file" 2> "$stderr_file"
	program_status=$?
	set -e
	[ "$program_status" -eq 1 ] || fail 'guest program accepted a symlink destination'
	grep -Fqx '[ajo] [error] guest app vhost helper path is a symlink' "$stderr_file" || fail 'guest program emitted the wrong symlink error'
	[ "$(cat "$program_outside")" = untouched ] && [ ! -e "$test_root/program-missing" ] || fail 'guest program followed its destination symlink'
done
log 'sealed image boot wiring tests passed'
