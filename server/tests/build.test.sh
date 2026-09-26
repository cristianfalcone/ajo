#!/bin/sh
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/build.sh
image_subject=$root/src/providers/digitalocean.sh
guest_subject=$root/src/guest/first-boot.sh

[ -f "$subject" ] || fail 'build.sh is missing'
[ -f "$image_subject" ] || fail 'src/providers/digitalocean.sh is missing'
for required_command in \
	awk cat chmod chown chroot cp cpio find flock git grep gzip ln mkdir mkfifo mktemp mv pwd \
	readlink rm sed sh sort ssh-keygen sshd stat wc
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
	' "$2"
}

fixture=$work/source
outside=$work/outside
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

stdout_file=$work/stdout
stderr_file=$work/stderr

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

guest_root=$work/guest
mkdir -p \
	"$work/work" \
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

deployment_ownership=$work/deployment-ownership.tsv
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
		printf '%s\n' "$3" > "$work/mkinitfs.kernel"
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
		repo_root=$root
		# shellcheck disable=SC2034
		mount_dir=$guest_root
		# shellcheck disable=SC2034
		work_dir=$work/work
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
cmp -s "$root/src/guest/projection.sh" "$guest_root/usr/local/libexec/ajo/projection.sh" ||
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
state_contract_library=$guest_root/usr/local/libexec/ajo/boot-record.sh
[ -s "$state_contract_library" ] || fail 'installed boot record module is missing'
state_fixture=$work/host.tsv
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
# sshd itself reads that configuration as key-only root-free login whose one
# forwarding destination is the loopback port of the admin tunnel.
ssh-keygen -q -t ed25519 -N '' -f "$work/sshd-key" ||
	fail 'cannot create the sshd test host key'
"$(command -v sshd)" -T -f "$guest_root/etc/ssh/sshd_config" -o "HostKey=$work/sshd-key" \
	> "$stdout_file" 2> "$stderr_file" ||
	fail "sshd refused the sealed image configuration: $(cat "$stderr_file")"
awk '{ $1 = tolower($1); print }' "$stdout_file" > "$work/sshd-effective"
for sshd_setting in \
	'passwordauthentication no' \
	'kbdinteractiveauthentication no' \
	'permitrootlogin no' \
	'allowtcpforwarding local' \
	'permitopen 127.0.0.1:8080'
do
	grep -Fqx "$sshd_setting" "$work/sshd-effective" ||
		fail "sshd does not apply the sealed image setting: $sshd_setting"
done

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

# crond runs the projections as ajo-ops.
grep -Fqx '* * * * * /usr/local/libexec/ajo/apps-projection' \
	"$guest_root/etc/crontabs/ajo-ops" ||
	fail 'the operator crontab does not schedule the apps projection'
data_projection=$guest_root/usr/local/libexec/ajo/data-projection
[ -f "$data_projection" ] && [ -x "$data_projection" ] ||
	fail 'sealed image data projection is missing or not executable'
assert_mode "$guest_root/var/lib/ajo-state/data" 755
grep -Fqx '*/5 * * * * /usr/local/libexec/ajo/data-projection' \
	"$guest_root/etc/crontabs/ajo-ops" ||
	fail 'the operator crontab does not schedule the data projection'
images_projection=$guest_root/usr/local/libexec/ajo/images-projection
[ -f "$images_projection" ] && [ -x "$images_projection" ] ||
	fail 'sealed image images projection is missing or not executable'
assert_mode "$guest_root/var/lib/ajo-state/images" 755
grep -Fqx '* * * * * /usr/local/libexec/ajo/images-projection' \
	"$guest_root/etc/crontabs/ajo-ops" ||
	fail 'the operator crontab does not schedule the images projection'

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
	cmp -s "$root/src/guest/$deployment_helper.sh" "$installed_helper" ||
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

# Exercise startup recovery and the real request handler without the endless FIFO
# loop. Only fixed fixture state and app-deploy paths are relocated; root update
# still has to cross the exact production helper through the existing PATH fakes.
ops_handle_library=$work/ops-handle.sh
ops_fake_bin=$work/ops-bin
ops_fake_calls=$work/ops-calls
ops_published=$work/ops-published
ops_expected=$work/ops-expected
ops_private=$work/ops-private
ops_state=$work/ops-state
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
	) > "$work/ops-out" 2> "$work/ops-err"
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

app_launcher=$guest_root/usr/local/libexec/ajo/app-launch
[ -f "$app_launcher" ] && [ -x "$app_launcher" ] ||
	fail 'sealed image app launcher is missing or not executable'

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

backup_connect=$guest_root/usr/local/libexec/ajo/backup-connect
[ -f "$backup_connect" ] && [ -x "$backup_connect" ] ||
	fail 'sealed image backup connect ceremony is missing or not executable'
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

backup_kit=$guest_root/usr/local/libexec/ajo/backup-kit
[ -f "$backup_kit" ] && [ -x "$backup_kit" ] ||
	fail 'sealed image backup kit generator is missing or not executable'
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

# App env files hold secrets and stay private to the host.
assert_mode "$guest_root/var/lib/ajo-env" 700
assert_mode "$guest_root/var/lib/ajo-state/ports" 755
for installed_program in \
	usr/local/libexec/ajo/port-claim \
	usr/local/libexec/ajo/app-vhost \
	etc/init.d/ajo-ops-agent
do
	[ -f "$guest_root/$installed_program" ] && [ -x "$guest_root/$installed_program" ] ||
		fail "sealed image program is missing or not executable: $installed_program"
done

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
hostname_fixture=$work/hostname-fixture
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


# Exercise the real renderers with only privileged paths/commands relocated.
# nginx parsing is a separate native gate; these cases verify generated scope.
http_renderer=$work/http-renderer.sh
printf '%s\n' 'domain_lock() { :; }' 'domain_recover() { :; }' 'domain_load() { :; }' > "$work/domain-render.stub"
function_body render_ingress_site "$guest_subject" > "$work/http-renderer.source" ||
	fail 'cannot extract the HTTP ingress renderer'
sed -e "s|/etc/nginx|$guest_root/etc/nginx|g" \
	-e "s|/usr/local/libexec/ajo/domain|$work/domain-render.stub|g" \
	-e "s|/run/nginx|$work/render-run|g" \
	-e "s|/tmp/ajo-nginx-check|$work/render-check|g" \
	-e 's|/bin/busybox chown|render_chown|g' \
	-e 's|/usr/sbin/nginx|render_nginx|g' \
	"$work/http-renderer.source" > "$http_renderer"
tls_renderer=$work/tls-renderer.sh
function_body render_tls_block "$root/src/guest/renew-cert.sh" > "$tls_renderer" ||
	fail 'cannot extract the TLS ingress renderer'
(
	# These narrow stubs are called by the separately extracted HTTP function.
	# shellcheck disable=SC2329
	render_chown() {
		[ "$#" -eq 2 ] || return 1
		case "$1 $2" in
			"0:0 $guest_root/etc/nginx/http.d/10-host.conf.ajo" | \
			"nginx:nginx $work/render-run") return 0 ;;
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
	renew_temp=$work/tls-admin.conf render_tls_block admin.test 8080
	renew_temp=$work/tls-app.conf render_tls_block demo.admin.test 8081
) || fail 'real ingress rendering failed in the private fixture'

# The include belongs to location /, not server/http context. An ordinary
# App must never inherit the admin receiver's request policy.
for rendered_site in "$guest_root/etc/nginx/http.d/10-host.conf" "$work/tls-admin.conf"; do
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
! grep -Fq 'ajo-admin-uploads.conf' "$work/tls-app.conf" ||
	fail 'ordinary App TLS inherited the admin upload policy'
grep -Fq 'proxy_pass http://127.0.0.1:8081;' "$work/tls-app.conf" ||
	fail 'ordinary App TLS lost its claimed port'
grep -Fq 'limit_conn ajo_per_ip 256;' "$work/tls-app.conf" ||
	fail 'ordinary App TLS lost its connection ceiling'
grep -Fq 'limit_conn ajo_per_ip 32;' "$work/tls-admin.conf" ||
	fail 'admin TLS lost its connection ceiling'

# The admin site proxies to the base port, answers 503 while no App listens
# and serves ACME tokens by alias. Every proxy overwrites X-Forwarded-For with
# its socket peer, which the admin's TRUST_PROXY relies on.
host_site=$guest_root/etc/nginx/http.d/10-host.conf
for render_directive in \
	'proxy_pass http://127.0.0.1:8080;' \
	'error_page 502 504 = @absent;' \
	'return 503;' \
	'alias /var/www/acme/;' \
	'limit_conn ajo_per_ip 32;'
do
	grep -Fq "$render_directive" "$host_site" ||
		fail "first boot ingress site omits: $render_directive"
done
for rendered_site in "$host_site" "$work/tls-admin.conf" "$work/tls-app.conf"; do
	# shellcheck disable=SC2016
	grep -Fq 'proxy_set_header X-Forwarded-For $remote_addr;' "$rendered_site" ||
		fail "a rendered proxy keeps a client X-Forwarded-For: $rendered_site"
	# shellcheck disable=SC2016
	if grep -Fq -e '$proxy_add_x_forwarded_for' -e default_server "$rendered_site"; then
		fail "a rendered proxy trusts a client X-Forwarded-For or claims the default server: $rendered_site"
	fi
done
rm "$guest_root/etc/nginx/http.d/10-host.conf"

assert_mode "$guest_root/usr/local/libexec/ajo/renew-cert" 755
assert_mode "$guest_root/etc/periodic/daily/ajo-renew-cert" 755

# The daily hook exists so scheduling costs no crontab edit: alpine-baselayout
# already run-parts /etc/periodic/daily.
grep -Fq '/usr/local/libexec/ajo/renew-cert' \
	"$guest_root/etc/periodic/daily/ajo-renew-cert" ||
	fail 'the daily hook does not call the renewal wrapper'

assert_mode "$guest_root/var/lib/ajo-state/security" 755
assert_mode "$guest_root/usr/local/libexec/ajo/security-check" 755
assert_mode "$guest_root/etc/periodic/daily/ajo-security-check" 755
grep -Fq '/usr/local/libexec/ajo/security-check' \
	"$guest_root/etc/periodic/daily/ajo-security-check" ||
	fail 'the daily hook does not call the security check'

security_update_source=$guest_root/usr/local/libexec/ajo/security-update
[ -f "$security_update_source" ] &&
	[ ! -L "$security_update_source" ] &&
	[ -x "$security_update_source" ] ||
	fail 'sealed image security update helper is missing or unsafe'
assert_mode "$security_update_source" 755

assert_mode "$guest_root/etc/local.d/podman-run.start" 755
assert_mode "$guest_root/etc/local.d/restart-apps.start" 755

# The resource limits every App boundary and storage floor reads.
resource_config=$guest_root/etc/ajo-resource-limits.conf
assert_mode "$resource_config" 644
assert_mode "$guest_root/usr/local/libexec/ajo/app-boundary" 755
assert_mode "$guest_root/usr/local/libexec/ajo/app-resume" 755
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

assert_mode "$guest_root/usr/local/libexec/ajo/contain-apps" 755
assert_mode "$guest_root/var/lib/ajo-state/contain" 755
grep -Fqx '* * * * * /usr/local/libexec/ajo/contain-apps' \
	"$guest_root/etc/crontabs/root" ||
	fail 'the root crontab does not schedule the containment sweep'

assert_mode "$guest_root/usr/local/libexec/ajo/backup-apps" 755
assert_mode "$guest_root/usr/local/libexec/ajo/app-restore" 755
assert_mode "$guest_root/var/lib/ajo-state/backup" 755
assert_mode "$guest_root/var/lib/ajo-backups" 700
grep -Fqx '17 3 * * * /usr/local/libexec/ajo/backup-apps' \
	"$guest_root/etc/crontabs/root" ||
	fail 'the root crontab does not schedule the backup sweep'

assert_mode "$guest_root/var/lib/ajo-state/previews" 755
assert_mode "$guest_root/etc/nginx/ajo-guards" 700
assert_mode "$guest_root/usr/local/libexec/ajo/port-release" 755
assert_mode "$guest_root/usr/local/libexec/ajo/preview-sweep" 755
assert_mode "$guest_root/etc/periodic/daily/ajo-preview-sweep" 755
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

initramfs_kernel=6.18.44-test-virt
initramfs_modules=$guest_root/lib/modules/$initramfs_kernel/kernel/fs/quota
initramfs_fixture=$work/initramfs-fixture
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
grep -Fqx "$initramfs_kernel" "$work/mkinitfs.kernel" ||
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
		find . -print | sort > "$work/initramfs.paths"
		cpio -o -H newc < "$work/initramfs.paths" \
			> "$work/initramfs.cpio" 2> /dev/null
	) || fail 'cannot create initramfs quota fixture'
	gzip -9 -c "$work/initramfs.cpio" \
		> "$guest_root/boot/initramfs-virt" ||
		fail 'cannot compress initramfs quota fixture'
}
write_initramfs_fixture
run_image_function inspect_initramfs_quota \
	> "$stdout_file" 2> "$stderr_file" ||
	fail 'sealed initramfs quota inspection rejected the valid fixture'
rm -f "$work/work/initramfs.cpio" \
	"$work/work/initramfs.list" "$work/work/initramfs.errors"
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
	rm -f "$work/work/initramfs.cpio" \
		"$work/work/initramfs.list" "$work/work/initramfs.errors"
	: > "$initramfs_fixture_modules/$missing_quota_module.ko.gz"
done

uploads_policy=$guest_root/etc/nginx/ajo-admin-uploads.conf
assert_mode "$uploads_policy" 644
cmp -s "$root/src/guest/admin-uploads.conf" "$uploads_policy" ||
	fail 'installed admin upload policy differs from source'
uploads_ownership=$(printf '0:0\t%s' "$uploads_policy")
[ "$(grep -Fxc "$uploads_ownership" "$deployment_ownership")" -eq 1 ] ||
	fail 'admin upload policy ownership was not explicitly installed'
# The admin upload child location streams bounded chunks to the admin port;
# nginx does not inherit proxy_pass into a nested location.
awk -v upstream='http://127.0.0.1:8080;' '
	/^[[:space:]]*#/ { next }
	$1 == "location" && $2 == "/api/uploads" && $3 == "{" { location++; next }
	$1 == "proxy_pass" && $2 == upstream && NF == 2 { proxy++; next }
	$1 == "client_max_body_size" && $2 == "512k;" && NF == 2 { size++; next }
	$1 == "proxy_request_buffering" && $2 == "off;" && NF == 2 { buffering++; next }
	$1 == "}" && NF == 1 { end++; next }
	NF { invalid = 1 }
	END { exit location == 1 && proxy == 1 && size == 1 && buffering == 1 && end == 1 && !invalid ? 0 : 1 }
' "$uploads_policy" || fail 'admin upload location differs from the measured chunk/streaming contract'
cp "$uploads_policy" "$work/uploads-policy.valid"
for policy_fault in mode content missing symlink; do
	case $policy_fault in
		mode) chmod 0666 "$uploads_policy"; expected_error='ownership or mode is invalid' ;;
		content)
			sed 's/client_max_body_size 512k;/client_max_body_size 1m;/' \
				"$work/uploads-policy.valid" > "$uploads_policy"
			expected_error='differs from authenticated source'
			;;
		missing) rm "$uploads_policy"; expected_error='is unavailable' ;;
		symlink)
			rm "$uploads_policy"
			ln -s "$work/uploads-policy.valid" "$uploads_policy"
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
	cp "$work/uploads-policy.valid" "$uploads_policy"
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

# Conditional callers disable errexit; a failed copy must still stop installation.
set +e
(
	# shellcheck disable=SC2329
	cp() {
		if [ "$1" = "$root/src/guest/apps-projection.sh" ]; then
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
program_trace=$work/program-trace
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
				cmp -s "$root/src/guest/$program.sh" "$program_path" || fail 'installed program differs from source'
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
program_outside=$work/program-outside
printf 'untouched\n' > "$program_outside"
for program_target in "$program_outside" "$work/program-missing"; do
	rm -f "$program_path"
	ln -s "$program_target" "$program_path"
	set +e
	run_image_function configure_app_vhost > "$stdout_file" 2> "$stderr_file"
	program_status=$?
	set -e
	[ "$program_status" -eq 1 ] || fail 'guest program accepted a symlink destination'
	grep -Fqx '[ajo] [error] guest app vhost helper path is a symlink' "$stderr_file" || fail 'guest program emitted the wrong symlink error'
	[ "$(cat "$program_outside")" = untouched ] && [ ! -e "$work/program-missing" ] || fail 'guest program followed its destination symlink'
done
log 'sealed image boot wiring tests passed'
