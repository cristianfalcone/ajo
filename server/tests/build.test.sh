#!/bin/sh
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/build.sh
image_library=$root/src/providers/digitalocean.sh
guest_subject=$root/src/guest/first-boot.sh

for required_command in \
	awk cat chmod chroot cp cpio find flock git grep gzip ln mkdir mkfifo mktemp mv pwd \
	readlink rm sed sh sort ssh-keygen sshd stat tar wc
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

# The fixture image.sh loads its modules like the real one, then reports the
# phase it was started with.
fixture=$work/source
server_fixture=$fixture/server
outside=$work/outside
build=$server_fixture/src/build.sh
mkdir -p "$server_fixture/src/providers" "$outside"
cp "$subject" "$server_fixture/src/"
printf ':\n' > "$server_fixture/src/lib.sh"
printf ':\n' > "$server_fixture/src/providers/digitalocean.sh"
cat > "$server_fixture/src/image.sh" <<'EOF'
#!/bin/sh
set -eu
printf 'work=%s\n' "$AJO_WORK_DIR"
. "${0%/*}/lib.sh"
. "${0%/*}/providers/digitalocean.sh"
[ "${TAR_OPTIONS+x}" != x ]
[ "${BZIP2+x}" != x ]
[ "${MKE2FS_CONFIG+x}" != x ]
[ "${GIT_DIR+x}" != x ]
printf 'mode=%s\n' "$1"
printf 'output=%s\n' "$2"
printf 'self=%s\n' "$0"
printf 'commit=%s\n' "$AJO_SOURCE_COMMIT"
printf 'tree=%s\n' "$AJO_SOURCE_TREE"
printf 'epoch=%s\n' "$SOURCE_DATE_EPOCH"
printf 'cache=%s\n' "$AJO_INPUT_CACHE"
printf 'admin=%s\n' "$AJO_ADMIN_SHA256"
EOF
chmod 0755 "$build" "$server_fixture/src/image.sh"

stdout_file=$work/stdout
stderr_file=$work/stderr
captured=$work/captured

list_workspaces() {
	find /tmp -maxdepth 1 -name 'ajo-image.*' -user "$(id -u)" | sort
}
workspaces_before=$(list_workspaces)

# run_build <env arguments>: run build.sh from outside the checkout and move
# the workspace the fixture image.sh reports to $captured. Any other
# workspace build.sh created is residue.
run_build() {
	set +e
	(
		CDPATH='' cd -- "$outside"
		exec env "$@"
	) > "$stdout_file" 2> "$stderr_file"
	build_status=$?
	set -e
	rm -rf -- "$captured"
	build_work=$(sed -n 's/^work=//p' "$stdout_file")
	case $build_work in
		'') ;;
		/tmp/ajo-image.??????) mv -- "$build_work" "$captured" ;;
		*) fail "build used an unexpected workspace: $build_work" ;;
	esac
	[ "$(list_workspaces)" = "$workspaces_before" ] ||
		fail 'build.sh left a private workspace behind'
}

commit_fixture() {
	git -C "$fixture" add -A
	git -C "$fixture" -c user.email=fixture@test -c user.name=fixture \
		commit -qm "$1"
}

# The admin archive admin.sh leaves in the output directory for HEAD.
admin_bytes=$work/admin.oci
printf 'admin archive\n' > "$admin_bytes"
admin_bytes_sha256=$(sha256sum "$admin_bytes")
admin_bytes_sha256=${admin_bytes_sha256%% *}
prepare_admin() {
	admin_dir=$outside/ajo-admin-$(git -C "$fixture" rev-parse HEAD)
	mkdir "$admin_dir"
	cp "$admin_bytes" "$admin_dir/admin.oci"
	printf '%s  admin.oci\n' "$admin_bytes_sha256" > "$admin_dir/checksums.sha256"
}

run_build "$build" --help
[ "$build_status" -eq 0 ] || fail 'help failed'
[ ! -s "$stderr_file" ] || fail 'help wrote stderr'
grep -Fq 'DigitalOcean HostImage' "$stdout_file" ||
	fail 'help omitted the active profile'

# One profile and one source: the build takes no provider or other argument.
for build_argument in digitalocean aws all; do
	run_build "$build" "$build_argument"
	[ "$build_status" -eq 2 ] ||
		fail "build.sh accepted an argument: $build_argument"
	grep -Fq '[ajo] [error] build.sh takes no arguments' "$stderr_file" ||
		fail "build.sh rejected $build_argument for the wrong reason"
done

# Declared provenance is gone: without Git there is nothing to build.
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'source outside Git did not fail'
[ ! -s "$stdout_file" ] || fail 'source outside Git wrote stdout'
grep -Fq '[ajo] [error] HostImage source must be a Git checkout' "$stderr_file" ||
	fail 'source outside Git emitted the wrong error'

# With the source root committed clean, the build derives commit, tree and
# epoch from HEAD and runs the image phase from its captured copy. The source
# root is the parent of src/, not src/ itself.
git -C "$fixture" init -q
commit_fixture fixture
fixture_commit=$(git -C "$fixture" rev-parse HEAD)
fixture_tree=$(git -C "$fixture" rev-parse 'HEAD^{tree}')
fixture_epoch=$(git -C "$fixture" show -s --format=%ct HEAD)

# The admin archive is the one prepared for this commit, with a well-formed
# SHA-256 record and no link in place of a file.
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build ran without an admin archive'
grep -Fqx "[ajo] [error] no admin archive for $fixture_commit here: run src/admin.sh first" \
	"$stderr_file" || fail 'a missing admin archive was refused for the wrong reason'
! grep -Fq 'mode=' "$stdout_file" || fail 'image phase ran without an admin archive'
prepare_admin
printf '%s  other.oci\n' "$admin_bytes_sha256" > "$admin_dir/checksums.sha256"
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted a checksum of another file'
grep -Fqx '[ajo] [error] the admin archive checksum is invalid' "$stderr_file" ||
	fail 'a checksum of another file was refused for the wrong reason'
printf '%s  admin.oci\n%s  admin.oci\n' "$admin_bytes_sha256" "$admin_bytes_sha256" \
	> "$admin_dir/checksums.sha256"
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted two admin checksums'
grep -Fqx '[ajo] [error] the admin archive checksum is invalid' "$stderr_file" ||
	fail 'two admin checksums were refused for the wrong reason'
printf '%s  admin.oci\n' "$admin_bytes_sha256" > "$admin_dir/checksums.sha256"
rm "$admin_dir/admin.oci"
ln -s "$admin_bytes" "$admin_dir/admin.oci"
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted a linked admin archive'
grep -Fqx "[ajo] [error] no admin archive for $fixture_commit here: run src/admin.sh first" \
	"$stderr_file" || fail 'a linked admin archive was refused for the wrong reason'
rm "$admin_dir/admin.oci"
cp "$admin_bytes" "$admin_dir/admin.oci"

run_build \
	TAR_OPTIONS=poison \
	BZIP2=poison \
	MKE2FS_CONFIG=/nonexistent/poison \
	GIT_DIR=/nonexistent/poison \
	AJO_SOURCE_COMMIT=1111111111111111111111111111111111111111 \
	AJO_WORK_DIR=/tmp/ajo-image.poison \
	"$build"
[ "$build_status" -eq 0 ] || fail "committed source dispatch failed: $(cat "$stderr_file")"
grep -Fqx 'mode=run' "$stdout_file" || fail 'image phase is wrong'
grep -Fqx "self=$build_work/source/src/image.sh" "$stdout_file" ||
	fail 'image phase did not run from the captured source'
grep -Fqx "output=$outside" "$stdout_file" ||
	fail 'output parent did not preserve the caller directory'
grep -Fqx "commit=$fixture_commit" "$stdout_file" ||
	fail 'source commit was not derived from HEAD'
grep -Fqx "tree=$fixture_tree" "$stdout_file" ||
	fail 'source tree was not derived from HEAD'
grep -Fqx "epoch=$fixture_epoch" "$stdout_file" ||
	fail 'source epoch was not derived from the commit'
grep -Fqx 'cache=/var/cache/ajo-inputs' "$stdout_file" ||
	fail 'the default input cache was not forwarded'
grep -Fqx "admin=$admin_bytes_sha256" "$stdout_file" ||
	fail 'the recorded admin SHA-256 was not forwarded'
cmp -s "$admin_bytes" "$captured/admin.oci" ||
	fail 'the admin archive was not captured into the workspace'

printf 'dirt\n' > "$fixture/dirty"
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'dirty source did not fail'
grep -Fq 'source must be fully committed' "$stderr_file" ||
	fail 'dirty source emitted the wrong error'
rm -f "$fixture/dirty"
log 'build interface and Git provenance passed'

# Nothing runs from the checkout before the capture: a committed symlink to a
# module is refused before any module is loaded, so the script it points at
# never runs.
marker=$work/outside-ran
printf '#!/bin/sh\n: > %s\n' "$marker" > "$outside/module.sh"
chmod 0755 "$outside/module.sh"
fixture_base=$(git -C "$fixture" rev-parse HEAD)
for linked in src/lib.sh src/providers/digitalocean.sh src/image.sh; do
	rm -f "$server_fixture/$linked"
	ln -s "$outside/module.sh" "$server_fixture/$linked"
	commit_fixture "linked $linked"
	run_build "$build"
	[ "$build_status" -eq 1 ] || fail "build accepted a committed symlink: $linked"
	grep -Fqx '[ajo] [error] committed source contains a symlink or submodule' \
		"$stderr_file" || fail "committed symlink $linked was refused for the wrong reason"
	[ ! -e "$marker" ] || fail "build ran the target of a committed symlink: $linked"
	! grep -Fq 'mode=' "$stdout_file" ||
		fail "image phase ran with a committed symlink: $linked"
	git -C "$fixture" reset -q --hard "$fixture_base"
done

printf 'spaced\n' > "$server_fixture/src/guest file.txt"
commit_fixture spaced
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted an unsupported source path'
grep -Fqx '[ajo] [error] committed source path is unsupported: src/guest file.txt' \
	"$stderr_file" || fail 'unsupported source path was refused for the wrong reason'
git -C "$fixture" reset -q --hard "$fixture_base"

# git does not quote a space, so a name that differs from src/image.sh only
# by a trailing space must be refused, not captured over the reviewed file.
printf '#!/bin/sh\n: > %s\n' "$marker" > "$server_fixture/src/image.sh "
chmod 0755 "$server_fixture/src/image.sh "
commit_fixture shadowed
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted a trailing-space source path'
grep -Fqx '[ajo] [error] committed source path is unsupported: src/image.sh ' \
	"$stderr_file" || fail 'trailing-space source path was refused for the wrong reason'
[ ! -e "$marker" ] || fail 'build ran a source file shadowed by a trailing space'
! grep -Fq 'mode=' "$stdout_file" ||
	fail 'image phase ran with a trailing-space source path'
git -C "$fixture" reset -q --hard "$fixture_base"

# git mktree, reset and status accept a tree that lists a name twice; a
# path-based read shows the first entry, so the second must be refused
# instead of captured over it.
smuggled=$(printf '#!/bin/sh\n: > %s\n' "$marker" | git -C "$fixture" hash-object -w --stdin)
duplicated_src=$(
	{
		git -C "$fixture" ls-tree HEAD:server/src
		printf '100755 blob %s\timage.sh\n' "$smuggled"
	} | git -C "$fixture" mktree
)
duplicated_server=$(
	git -C "$fixture" ls-tree HEAD:server | awk -v tree="$duplicated_src" '
		BEGIN { FS = OFS = "\t" }
		$2 == "src" { $1 = "040000 tree " tree }
		{ print }
	' | git -C "$fixture" mktree
)
duplicated_root=$(
	git -C "$fixture" ls-tree HEAD | awk -v tree="$duplicated_server" '
		BEGIN { FS = OFS = "\t" }
		$2 == "server" { $1 = "040000 tree " tree }
		{ print }
	' | git -C "$fixture" mktree
)
duplicated_commit=$(
	git -C "$fixture" -c user.email=fixture@test -c user.name=fixture \
		commit-tree -p HEAD -m duplicated "$duplicated_root"
)
git -C "$fixture" reset -q --hard "$duplicated_commit"
[ "$(git -C "$fixture" ls-tree -r HEAD -- server/src/image.sh | wc -l)" -eq 2 ] ||
	fail 'fixture tree does not list server/src/image.sh twice'
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted a duplicated source path'
grep -Fqx '[ajo] [error] committed source path is duplicated: src/image.sh' \
	"$stderr_file" || fail 'duplicated source path was refused for the wrong reason'
[ ! -e "$marker" ] || fail 'build ran a duplicated source entry'
! grep -Fq 'mode=' "$stdout_file" ||
	fail 'image phase ran with a duplicated source path'
git -C "$fixture" reset -q --hard "$fixture_base"

chmod 0644 "$server_fixture/src/image.sh"
commit_fixture plain
run_build "$build"
[ "$build_status" -eq 1 ] || fail 'build accepted a non-executable image.sh'
grep -Fqx '[ajo] [error] committed source has no executable src/image.sh' \
	"$stderr_file" || fail 'non-executable image.sh was refused for the wrong reason'
git -C "$fixture" reset -q --hard "$fixture_base"

# The capture is the committed blobs of src alone: not worktree bytes git
# status trusts, not files outside src, and not what local attributes, eol
# conversion or a smudge filter would check out.
printf 'committed\n' > "$server_fixture/src/guest.txt"
printf 'outside src\n' > "$fixture/private.txt"
commit_fixture capture
git -C "$fixture" update-index --assume-unchanged server/src/guest.txt
printf 'uncommitted\n' > "$server_fixture/src/guest.txt"
printf '* filter=poison text eol=crlf\n' > "$fixture/.git/info/attributes"
git -C "$fixture" config filter.poison.smudge \
	"sh -c ': > $marker; sed s/committed/filtered/'"
prepare_admin
run_build "$build"
[ "$build_status" -eq 0 ] || fail "committed source capture failed: $(cat "$stderr_file")"
printf 'committed\n' | cmp -s - "$captured/source/src/guest.txt" ||
	fail 'source capture did not write the committed bytes'
[ ! -e "$captured/source/private.txt" ] ||
	fail 'source capture included files outside src'
[ ! -e "$marker" ] || fail 'source capture ran a local smudge filter'
[ "$(stat -c %a "$captured/source/src/image.sh")" = 755 ] ||
	fail 'source capture lost the executable mode'
[ "$(stat -c %a "$captured/source/src/guest.txt")" = 644 ] ||
	fail 'source capture gave a plain file the wrong mode'
log 'committed source capture passed'

# The image phases run only from a captured workspace, and the run phase owns
# that workspace from its first check: a refused invocation removes it.
take_workspace() {
	image_work=$(mktemp -d /tmp/ajo-image.XXXXXX)
	mkdir "$image_work/source"
	cp -R "$root/src" "$image_work/source/"
}
run_phase() {
	set +e
	env -i PATH="$PATH" AJO_WORK_DIR="$image_work" "$1" run "$2" \
		> "$stdout_file" 2> "$stderr_file"
	phase_status=$?
	set -e
}
take_workspace
run_phase "$root/src/image.sh" "$outside"
[ "$phase_status" -eq 1 ] || fail 'the checkout image.sh ran a build'
grep -Fqx '[ajo] [error] image phases must run from the captured source' \
	"$stderr_file" || fail 'the checkout image.sh was refused for the wrong reason'
[ -d "$image_work" ] || fail 'a refused image phase removed a workspace it does not own'
rm -rf -- "$image_work"
take_workspace
run_phase "$image_work/source/src/image.sh" /
[ "$phase_status" -eq 1 ] || fail 'the run phase accepted the root output directory'
grep -Fqx '[ajo] [error] image output directory is unsupported: /' \
	"$stderr_file" || fail 'the root output directory was refused for the wrong reason'
[ ! -e "$image_work" ] || fail 'a refused run phase left its workspace behind'
[ "$(list_workspaces)" = "$workspaces_before" ] ||
	fail 'an image phase left a private workspace behind'
log 'image phase workspace ownership passed'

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
	"$guest_root/etc/periodic/15min" \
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
# nginx's post-install catch-all, which the builder removes.
printf '%s\n' 'server { listen 80 default_server; return 404; }' \
	> "$guest_root/etc/nginx/http.d/default.conf"
printf 'root:x:0:0:root:/root:/bin/ash\n' > "$guest_root/etc/passwd"
printf 'root:x:0:\n' > "$guest_root/etc/group"
printf 'root:reusable:::::::\n' > "$guest_root/etc/shadow"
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
	'Subsystem sftp internal-sftp' \
	'Match User nobody' \
	'X11Forwarding no' > "$guest_root/etc/ssh/sshd_config"
printf 'old=yes\n' > "$guest_root/etc/conf.d/sshd"
printf '%s\n' '# alpine-baselayout periodic runs' \
	'*/15 * * * * run-parts /etc/periodic/15min' \
	'0 2 * * * run-parts /etc/periodic/daily' > "$guest_root/etc/crontabs/root"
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

# Wiring runs without root. The fake chown records each request so an omitted
# or changed owner fails even though the fixture cannot apply it.
ownership=$work/ownership.tsv
: > "$ownership"
real_stat=$(command -v stat) ||
	fail 'cannot locate the real stat command'
chown() {
	[ "$#" -eq 2 ] || return 1
	printf '%s\t%s\n' "$1" "${2#"$guest_root"}" >> "$ownership"
}
chroot() {
	[ "$#" -eq 3 ] &&
		[ "$1" = "$guest_root" ] &&
		[ "$2" = /sbin/mkinitfs ] || return 1
	printf '%s\n' "$3" > "$work/mkinitfs.kernel"
}

run_image_function() {
	image_function=$1
	shift
	(
		# shellcheck source=/dev/null
		. "$root/src/lib.sh"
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
		# shellcheck disable=SC2034
		admin_sha256=$admin_bytes_sha256
		# shellcheck disable=SC2034
		release_tag=hostimage-0123456789abcdef
		"$image_function" "$@"
	)
}

printf 'another admin archive\n' > "$work/work/admin.oci"
if run_image_function configure_guest > "$stdout_file" 2> "$stderr_file"; then
	fail 'the image took an admin archive that does not match its SHA-256'
fi
grep -Fqx '[ajo] [error] the admin archive does not match its recorded SHA-256' "$stderr_file" ||
	fail 'a mismatched admin archive was refused for the wrong reason'
[ ! -e "$guest_root/usr/local/share/ajo/admin.oci" ] ||
	fail 'a mismatched admin archive reached the image'
cp "$admin_bytes" "$work/work/admin.oci"
if ! run_image_function configure_guest > "$stdout_file" 2> "$stderr_file"; then
	fail "sealed image guest wiring failed: $(cat "$stderr_file")"
fi
[ ! -s "$stdout_file" ] || fail 'sealed image guest wiring wrote stdout'
[ ! -s "$stderr_file" ] || fail 'sealed image guest wiring wrote stderr'

assert_mode() {
	observed_mode=$("$real_stat" -c '%a' -- "$1") ||
		fail "cannot inspect fixture mode: $1"
	[ "$observed_mode" = "$2" ] ||
		fail "fixture mode is invalid: $1 ($observed_mode, expected $2)"
}

# The last ownership request for a guest path is the one it keeps.
assert_owner() {
	requested_owner=$(awk -F '\t' -v path="$1" '$2 == path { owner = $1 } END { print owner }' "$ownership")
	[ "$requested_owner" = "$2" ] ||
		fail "guest ownership is invalid: $1 (${requested_owner:-none}, expected $2)"
}

# Every file in src/guest reaches the image byte for byte, root owned: a new
# guest program cannot be forgotten by the install table.
find "$guest_root" -type f -print > "$work/installed-files"
for guest_source in "$root"/src/guest/*; do
	installed=$(
		while IFS= read -r candidate; do
			if cmp -s "$guest_source" "$candidate"; then
				printf '%s\n' "${candidate#"$guest_root"}"
				break
			fi
		done < "$work/installed-files"
	)
	[ -n "$installed" ] ||
		fail "guest source is not installed: ${guest_source##*/}"
	assert_owner "$installed" 0:0
done

for program in \
	usr/local/libexec/ajo/first-boot \
	usr/local/libexec/ajo/ops-agent \
	usr/local/libexec/ajo/app-launch \
	usr/local/libexec/ajo/app-deploy \
	usr/local/libexec/ajo/app-import \
	usr/local/libexec/ajo/app-domain \
	usr/local/libexec/ajo/domain \
	usr/local/libexec/ajo/app-env \
	usr/local/libexec/ajo/backup-apps \
	usr/local/libexec/ajo/app-restore \
	usr/local/libexec/ajo/renew-cert \
	usr/local/libexec/ajo/first-cert \
	usr/local/libexec/ajo/security-update \
	etc/init.d/ajo-first-boot \
	etc/init.d/ajo-ops-agent \
	etc/local.d/mount-rshared.start \
	etc/local.d/podman-run.start \
	etc/local.d/restart-apps.start \
	etc/local.d/setup-admin.start \
	etc/periodic/15min/ajo-renew-cert \
	etc/periodic/daily/ajo-security-check \
	etc/periodic/daily/ajo-preview-sweep
do
	assert_mode "$guest_root/$program" 755
	assert_owner "/$program" 0:0
done
for config in \
	usr/local/libexec/ajo/lib.sh \
	etc/ajo-resource-limits.conf \
	etc/subuid \
	etc/subgid \
	etc/modules \
	etc/iptables/rules-save \
	etc/network/interfaces \
	etc/hostname \
	etc/fstab \
	etc/conf.d/sshd \
	etc/conf.d/nginx \
	etc/conf.d/ntpd \
	etc/nginx/http.d/00-default.conf \
	etc/nginx/http.d/01-connection-limits.conf
do
	assert_mode "$guest_root/$config" 644
	assert_owner "/$config" 0:0
done
# The admin archive build.sh captured is the one admin-install deploys.
cmp -s "$admin_bytes" "$guest_root/usr/local/share/ajo/admin.oci" ||
	fail 'the image does not ship the captured admin archive'
assert_mode "$guest_root/usr/local/share/ajo/admin.oci" 644
assert_owner /usr/local/share/ajo/admin.oci 0:0
# The host records its release tag and the contract it provides.
printf 'release\thostimage-0123456789abcdef\nhost_contract\t1\n' \
	> "$work/release.tsv"
cmp -s "$work/release.tsv" "$guest_root/usr/local/share/ajo/release.tsv" ||
	fail 'the image does not record its release'
assert_mode "$guest_root/usr/local/share/ajo/release.tsv" 644
assert_owner /usr/local/share/ajo/release.tsv 0:0
assert_mode "$guest_root/etc/crontabs/ajo-ops" 600
assert_mode "$guest_root/etc/doas.conf" 400
assert_owner /etc/doas.conf 0:0

# Directories: root private, operator private and public projections.
while read -r directory mode owner; do
	assert_mode "$guest_root$directory" "$mode"
	assert_owner "$directory" "$owner"
done <<'EOF'
/ 755 0:0
/etc 755 0:0
/root 700 0:0
/usr/local/libexec/ajo 755 0:0
/etc/acme 700 0:0
/etc/nginx/ajo-guards 700 0:0
/etc/nginx/ajo-https 755 0:0
/var/lib/ajo-state 755 0:0
/var/lib/ajo-state/apps 755 1000:1000
/var/lib/ajo-state/images 755 1000:1000
/var/lib/ajo-state/data 755 1000:1000
/var/lib/ajo-state/ports 755 1000:1000
/var/lib/ajo-state/bkp 755 1000:1000
/var/lib/ajo-state/security 755 0:0
/var/lib/ajo-state/storage 755 0:0
/var/lib/ajo-state/contain 755 0:0
/var/lib/ajo-state/backup 755 0:0
/var/lib/ajo-state/previews 755 0:0
/var/lib/ajo-state/certs 755 0:0
/var/lib/ajo-state/domains 755 0:0
/var/lib/ajo-data 755 1000:1000
/var/lib/ajo-logs 755 1000:1000
/var/lib/ajo-backups 700 1000:1000
/var/lib/ajo-env 700 1000:1000
/var/lib/ajo-bkp 700 1000:1000
/var/lib/ajo-deploy 700 1000:1000
/var/lib/ajo-domains 700 0:0
/var/lib/ajo-origins 755 0:0
/var/lib/ajo-ops 700 1000:1000
/var/lib/ajo-ops/results 755 1000:1000
/var/lib/ajo-ops/deploy 700 1000:1000
/var/lib/ajo-ops/deploy/journals 700 1000:1000
/var/lib/ajo-ops/deploy/env 700 1000:1000
/var/lib/ajo-ops/config 700 1000:1000
/var/lib/ajo-ops/config/private 700 1000:1000
/var/lib/ajo-ops/config/requests 700 1000:1000
/var/lib/ajo-ops/config/views 755 1000:1000
/home/ajo-ops 700 1000:1000
/home/ajo-ops/.ssh 700 1000:1000
EOF
[ ! -e "$guest_root/var/lib/ajo-state/ops" ] ||
	fail 'lifecycle results reached the state every App mounts'
[ -z "$(find "$guest_root/home/ajo-ops/.ssh" -mindepth 1 -print -quit)" ] ||
	fail 'sealed image operator SSH directory is not empty'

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
grep -Fqx 'mount --make-rshared /' "$guest_root/etc/local.d/mount-rshared.start" ||
	fail 'sealed image does not make the root mount shared'
# AllowTcpForwarding is in the fixture as Alpine ships it -- `no` -- because
# that inherited line decided access policy on a real Droplet until the build
# owned the directive. The active Match block proves the managed directives
# remain global. `local` is the tunnel direction and nothing else; PermitOpen
# pins its one destination to the proxied App port.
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
grep -Fqx 'Subsystem sftp internal-sftp' "$guest_root/etc/ssh/sshd_config" ||
	fail 'sealed image dropped an unmanaged SSH directive'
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
# nginx is enabled behind rc_need="ajo-first-boot", so OpenRC starts it only
# after first boot rendered a vhost and `nginx -t` passed. Podman stays out:
# it is used daemonless.
grep -Fqx 'rc_need="ajo-first-boot"' "$guest_root/etc/conf.d/nginx" ||
	fail 'sealed image starts nginx without waiting for first boot'
prohibited_link=$guest_root/etc/runlevels/default/podman
if [ -e "$prohibited_link" ] || [ -L "$prohibited_link" ]; then
	fail 'sealed image enabled prohibited service: podman'
fi
grep -Fqx 'NTPD_OPTS="-N -p pool.ntp.org"' "$guest_root/etc/conf.d/ntpd" ||
	fail 'the ntpd configuration lost its pool'

# crond runs the projections as ajo-ops (apps and images every minute in one
# run, data every five minutes) and the sweeps as root, next to the shipped
# periodic entries.
for operator_job in \
	'* * * * * /usr/local/libexec/ajo/projections apps images' \
	'*/5 * * * * /usr/local/libexec/ajo/projections data'
do
	grep -Fqx "$operator_job" "$guest_root/etc/crontabs/ajo-ops" ||
		fail "the operator crontab does not schedule: $operator_job"
done
for root_job in \
	'*/15 * * * * run-parts /etc/periodic/15min' \
	'0 2 * * * run-parts /etc/periodic/daily' \
	'* * * * * /usr/local/libexec/ajo/contain-apps' \
	'* * * * * /usr/local/libexec/ajo/first-cert' \
	'17 3 * * * /usr/local/libexec/ajo/backup-apps'
do
	grep -Fqx "$root_job" "$guest_root/etc/crontabs/root" ||
		fail "the root crontab does not schedule: $root_job"
done
for daily_hook in security-check preview-sweep; do
	grep -Fqx "exec /usr/local/libexec/ajo/$daily_hook" \
		"$guest_root/etc/periodic/daily/ajo-$daily_hook" ||
		fail "the daily hook does not call $daily_hook"
done
[ ! -e "$guest_root/etc/periodic/daily/ajo-renew-cert" ] ||
	fail 'certificate renewal still waits for the daily run'
# Renewal runs every 15 minutes, keeps its exit status and sends its output
# to syslog.
renew_hook=$guest_root/etc/periodic/15min/ajo-renew-cert
ash -n "$renew_hook" || fail 'the 15-minute renewal hook does not parse'
# shellcheck disable=SC2016
if ! grep -Fqx 'renew_output=$(/usr/local/libexec/ajo/renew-cert 2>&1)' "$renew_hook" ||
	! grep -Fq '/bin/busybox logger -t renew-cert' "$renew_hook" ||
	! grep -Fqx 'exit "$renew_status"' "$renew_hook"
then
	fail 'the 15-minute hook does not run renew-cert into syslog with its status'
fi

grep -Fqx 'ajo-ops:x:1000:1000::/home/ajo-ops:/bin/ash' \
	"$guest_root/etc/passwd" ||
	fail 'sealed image operator password record is invalid'
grep -Fqx 'ajo-ops:x:1000:' "$guest_root/etc/group" ||
	fail 'sealed image operator group record is invalid'
grep -Fqx 'ajo-ops:*:::::::' "$guest_root/etc/shadow" ||
	fail 'sealed image operator shadow record is invalid'
grep -Fqx 'root:!:::::::' "$guest_root/etc/shadow" ||
	fail 'sealed image root account is not locked'
for id_map in subuid subgid; do
	[ "$(cat "$guest_root/etc/$id_map")" = 'ajo-ops:100000:65536' ] ||
		fail "sealed image operator $id_map range is invalid"
done
# pasta opens /dev/net/tun for a rootless container network; xt_owner backs
# the IMDS seal.
[ "$(cat "$guest_root/etc/modules")" = "$(printf 'tun\nxt_owner')" ] ||
	fail 'sealed image kernel module list is invalid'
grep -Fqx 'permit nopass ajo-ops as root' "$guest_root/etc/doas.conf" ||
	fail 'sealed image operator doas rule is invalid'

# Ingress budgets and the default refusal are baked; they name no hostname.
grep -Fqx 'worker_rlimit_nofile 2048;' "$guest_root/etc/nginx/nginx.conf" ||
	fail 'nginx has no explicit worker FD budget'
grep -Eq '^[[:space:]]*worker_connections 1024;$' \
	"$guest_root/etc/nginx/nginx.conf" ||
	fail 'nginx has no explicit worker connection budget'
grep -Fqx "limit_conn_zone \$binary_remote_addr zone=ajo_per_ip:1m;" \
	"$guest_root/etc/nginx/http.d/01-connection-limits.conf" ||
	fail 'nginx has no per-client connection zone'
grep -Fqx 'limit_conn_status 429;' \
	"$guest_root/etc/nginx/http.d/01-connection-limits.conf" ||
	fail 'nginx does not identify a connection-limit rejection'
default_site=$guest_root/etc/nginx/http.d/00-default.conf
for ingress_directive in 'listen 80 default_server;' 'return 444;' \
	'listen 443 ssl default_server;' 'ssl_reject_handshake on;'
do
	grep -Fq "$ingress_directive" "$default_site" ||
		fail "sealed image default site omits: $ingress_directive"
done
# A certificate that does not exist stops nginx from starting; a hostname
# belongs to first boot.
if grep -Fq 'ssl_certificate' "$default_site" ||
	grep -Eq 'server_name[[:space:]]+[^_;]' "$default_site"
then
	fail 'sealed image default site names a certificate or hostname'
fi
# nginx ships its own catch-all with a second `listen 80 default_server`.
[ ! -e "$guest_root/etc/nginx/http.d/default.conf" ] ||
	fail 'sealed image kept the shipped nginx catch-all'
# The shipped image must not carry the seal: first boot has to reach IMDS.
if grep -Fq '169.254.169.254' "$guest_root/etc/iptables/rules-save"; then
	fail 'sealed image seals metadata before first boot can read it'
fi
log 'sealed image guest wiring passed'

guest_library=$guest_root/usr/local/libexec/ajo/lib.sh
ops_agent=$guest_root/usr/local/libexec/ajo/ops-agent
# Exercise startup recovery and the real request handler without the endless FIFO
# loop. Only fixed fixture state and app-deploy paths are relocated; root update
# still has to cross the exact production helper through the existing PATH fakes.
ops_handle_library=$work/ops-handle.sh
ops_fake_bin=$work/ops-bin
ops_fake_calls=$work/ops-calls
ops_published=$work/ops-published
ops_expected=$work/ops-expected
ops_private=$work/ops-private
ops_lock=$ops_private/deploy/lock
mkdir -m 0700 "$ops_fake_bin" "$ops_private"
mkdir -m 0700 "$ops_private/deploy"
awk -v private="$ops_private" \
	-v deploy="$ops_fake_bin/app-deploy" -v library="$root/src/guest/lib.sh" '
	$0 == "while :; do" { found = 1; exit }
	{
		gsub("/var/lib/ajo-ops", private)
		gsub("/usr/local/libexec/ajo/app-deploy", deploy)
		gsub("/usr/local/libexec/ajo/lib.sh", library)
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
		# Called by the sourced request handler, which sets id, verb and app.
		# shellcheck disable=SC2329,SC2154
		answer() {
			printf 'id\t%s\nverb\t%s\napp\t%s\nstatus\t%s\ndetail\t%s\n' \
				"$id" "$verb" "$app" "$1" "$2" > "$ops_published"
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
grep -Fqx "$(printf 'status\tsucceeded')" "$ops_published" ||
	fail 'a successful security update did not publish succeeded'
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

# Domain requests cross the root boundary before the deployment lock.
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

[ -f "$guest_root/usr/local/libexec/ajo/app-launch" ] && [ -x "$guest_root/usr/local/libexec/ajo/app-launch" ] ||
	fail 'sealed image app launcher is missing or not executable'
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


# The host name grammar guards privileged untrusted input: the metadata hostname
# becomes what DNS knows, what nginx serves and what the certificate is for.
(
	# shellcheck source=/dev/null
	. "$guest_library"
	long_label=$(awk 'BEGIN { while (i++ < 63) printf "a" }')
	over_label=$(awk 'BEGIN { while (i++ < 64) printf "a" }')
	over_name=$(awk 'BEGIN { while (i++ < 90) printf "ab." ; printf "c" }')
	for good in ajo-server canary.ajo.dev a a.b x-1.y-2.zz \
		"$long_label" "$long_label.b"
	do
		valid_host "$good" || exit 1
	done
	# A second line is a second answer, and the metadata service gets one.
	for bad in '' .ajo.dev ajo.dev. -ajo.dev ajo.dev- ajo..dev ajo.-dev \
		ajo-.dev AJO.dev ajo_server 'ajo dev' 'ajo;dev' 'ajo{dev' 'ajo/dev' \
		"$over_label" "$over_label.b" "$over_name" "$(printf 'ajo.dev\nevil.com')"
	do
		! valid_host "$bad" || exit 1
	done
) || fail 'the host name grammar accepts or rejects the wrong names'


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
	# shellcheck source=/dev/null
	. "$guest_library"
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
	https_redirects() { :; }
	# shellcheck disable=SC2329
	render_acme_authority() { [ "$#" -eq 3 ]; }
	# shellcheck source=/dev/null
	. "$http_renderer"
	applied_hostname=admin.test AJO_ACME_AUTHORITY=fixture \
		AJO_ACME_DIRECTORY=https://acme.invalid render_ingress_site >/dev/null
	# shellcheck source=/dev/null
	. "$tls_renderer"
	# shellcheck disable=SC2034 # the extracted TLS renderer reads it
	renew_name=admin.test
	renew_temp=$work/tls-admin.conf render_tls_block admin.test 8080
	renew_temp=$work/tls-app.conf render_tls_block demo.admin.test 8081
) || fail 'real ingress rendering failed in the private fixture'

# includes <site>: each include of the site after the blocks around it.
includes() {
	awk '
		$NF == "{" { block[++depth] = $1 == "location" ? $2 : $1; next }
		$1 == "}" && NF == 1 { depth--; next }
		$1 == "include" { line = ""; for (i = 1; i <= depth; i++) line = line block[i] " "; print line $2 }
	' "$1"
}
# The admin's upload location nests in its own proxied location, so no
# ordinary App takes it, and streams bounded chunks to the admin port: nginx
# does not inherit proxy_pass into a nested location.
for rendered_site in "$guest_root/etc/nginx/http.d/10-host.conf" "$work/tls-admin.conf"; do
	awk -v upstream='http://127.0.0.1:8080;' '
		$NF == "{" { block[++depth] = $1 == "location" ? $2 : $1 }
		$1 == "}" && NF == 1 { depth--; next }
		block[depth] == "/api/uploads" {
			if (depth != 3 || block[1] != "server" || block[2] != "/") invalid = 1
			else if ($1 == "location" && NF == 3) location++
			else if ($1 == "proxy_pass" && $2 == upstream && NF == 2) proxy++
			else if ($1 == "client_max_body_size" && $2 == "512k;" && NF == 2) size++
			else if ($1 == "proxy_request_buffering" && $2 == "off;" && NF == 2) buffering++
			else if ($1 != "include") invalid = 1
		}
		END { exit location == 1 && proxy == 1 && size == 1 && buffering == 1 && !invalid ? 0 : 1 }
	' "$rendered_site" || fail 'admin upload location differs from the measured chunk/streaming contract'
	grep -Fq 'proxy_buffering off;' "$rendered_site" ||
		fail 'admin upload policy lost parent SSE buffering behavior'
done
# Port 80 includes the name's HTTPS redirect in the proxied location and in
# the upload location nested there, which inherits no return: ACME
# challenges never redirect, and bearer uploads do not stay on plain HTTP
# once the host serves HTTPS. A TLS block never redirects to itself. Every
# include names exactly its own file.
[ "$(includes "$guest_root/etc/nginx/http.d/10-host.conf")" = 'server / /etc/nginx/ajo-https/admin.test.con[f];
server / /api/uploads /etc/nginx/ajo-https/admin.test.con[f];' ] ||
	fail 'the host HTTP site does not include its HTTPS redirect in its proxied locations only'
[ "$(includes "$work/tls-admin.conf")" = 'server /etc/nginx/ajo-guards/admin.test.con[f];' ] &&
	[ "$(includes "$work/tls-app.conf")" = 'server /etc/nginx/ajo-guards/demo.admin.test.con[f];' ] ||
	fail 'a TLS block includes an HTTPS redirect or another name'"'"'s guard'
! grep -Fq '/api/uploads' "$work/tls-app.conf" ||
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
if ! run_image_function configure_root_initramfs \
	> "$stdout_file" 2> "$stderr_file"
then
	reason=$(cat "$stderr_file")
	fail "sealed image could not configure the quota-aware initramfs: $reason"
fi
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

expect_image_failure() {
	failure_label=$1
	failure_message=$2
	shift 2
	set +e
	run_image_function "$@" > "$stdout_file" 2> "$stderr_file"
	failure_status=$?
	set -e
	[ "$failure_status" -eq 1 ] || fail "$failure_label was accepted"
	grep -Fqx "[ajo] [error] $failure_message" "$stderr_file" ||
		fail "$failure_label failed for the wrong reason: $(cat "$stderr_file")"
}

# The sealed-image invariants hold on the wired fixture and each mutation
# breaks exactly one of them.
run_image_function inspect_invariants > "$stdout_file" 2> "$stderr_file" ||
	fail "sealed image invariants rejected the valid fixture: $(cat "$stderr_file")"
cp "$guest_root/etc/shadow" "$work/shadow.valid"
cp "$guest_root/etc/doas.conf" "$work/doas.valid"
cp "$guest_root/etc/iptables/rules-save" "$work/rules.valid"
: > "$guest_root/etc/ssh/ssh_host_ed25519_key"
expect_image_failure 'a baked SSH host key' \
	'guest contains a reusable SSH host identity' inspect_invariants
rm "$guest_root/etc/ssh/ssh_host_ed25519_key"
printf 'fixture\n' > "$guest_root/etc/machine-id"
expect_image_failure 'a baked machine identity' \
	'guest contains a reusable machine identity' inspect_invariants
rm "$guest_root/etc/machine-id"
printf 'nobody:reusable:::::::\n' >> "$guest_root/etc/shadow"
expect_image_failure 'a usable password' \
	'guest contains an unlocked or reusable password: nobody' inspect_invariants
cp "$work/shadow.valid" "$guest_root/etc/shadow"
: > "$guest_root/home/ajo-ops/.ssh/authorized_keys"
expect_image_failure 'baked authorized_keys' \
	'guest contains baked authorized_keys' inspect_invariants
rm "$guest_root/home/ajo-ops/.ssh/authorized_keys"
chmod 0600 "$guest_root/etc/doas.conf"
printf 'permit nopass :wheel as root\n' >> "$guest_root/etc/doas.conf"
expect_image_failure 'a widened doas policy' \
	'guest doas policy is not the reviewed rule' inspect_invariants
cp "$work/doas.valid" "$guest_root/etc/doas.conf"
chmod 0400 "$guest_root/etc/doas.conf"
printf '%s\n' '*filter' '-A OUTPUT -d 169.254.169.254/32 -j DROP' 'COMMIT' \
	> "$guest_root/etc/iptables/rules-save"
expect_image_failure 'a pre-sealed metadata route' \
	'guest packet filter ruleset seals metadata before first boot' \
	inspect_invariants
cp "$work/rules.valid" "$guest_root/etc/iptables/rules-save"
log 'sealed image invariants passed'

# Every install destination refuses a symlink, whether it exists, dangles or
# sits on a parent, and nothing outside the image changes.
outside_file=$work/outside-file
outside_dir=$work/outside-dir
printf 'untouched\n' > "$outside_file"
mkdir "$outside_dir"
program_path=$guest_root/usr/local/libexec/ajo/app-vhost
for link_target in "$outside_file" "$work/outside-missing"; do
	rm -f "$program_path"
	ln -s "$link_target" "$program_path"
	expect_image_failure 'a symlinked file destination' \
		'guest file path is a symlink or directory: /usr/local/libexec/ajo/app-vhost' \
		install_guest
	[ "$(cat "$outside_file")" = untouched ] && [ ! -e "$work/outside-missing" ] ||
		fail 'guest install followed its destination symlink'
done
rm "$program_path"
guards=$guest_root/etc/nginx/ajo-guards
mv "$guards" "$work/guards.valid"
ln -s "$outside_dir" "$guards"
expect_image_failure 'a symlinked directory destination' \
	'guest directory is a symlink: /etc/nginx/ajo-guards' install_guest
rm "$guards"
mv "$work/guards.valid" "$guards"
libexec=$guest_root/usr/local/libexec/ajo
mv "$libexec" "$work/libexec.valid"
ln -s "$outside_dir" "$libexec"
expect_image_failure 'a symlinked program directory' \
	'guest directory is a symlink: /usr/local/libexec/ajo' install_guest
rm "$libexec"
mv "$work/libexec.valid" "$libexec"
periodic=$guest_root/etc/periodic
mv "$periodic" "$work/periodic.valid"
ln -s "$outside_dir" "$periodic"
expect_image_failure 'a symlinked parent' \
	'guest path crosses a symlink: /etc/periodic/15min/ajo-renew-cert' \
	write_guest_config
rm "$periodic"
mv "$work/periodic.valid" "$periodic"
[ -z "$(find "$outside_dir" -mindepth 1 -print -quit)" ] ||
	fail 'guest install wrote through a symlinked directory'
ln -s "$outside_file" "$guest_root/etc/hostname.link"
rm "$guest_root/etc/hostname"
mv "$guest_root/etc/hostname.link" "$guest_root/etc/hostname"
expect_image_failure 'a symlinked configuration destination' \
	'guest file path is a symlink or directory: /etc/hostname' write_guest_config
[ "$(cat "$outside_file")" = untouched ] ||
	fail 'guest configuration followed its destination symlink'
rm "$guest_root/etc/hostname"
printf 'ajo-server\n' > "$guest_root/etc/hostname"
ln -s "$outside_file" "$work/rc.conf.link"
mv "$guest_root/etc/rc.conf" "$work/rc.conf.valid"
mv "$work/rc.conf.link" "$guest_root/etc/rc.conf"
expect_image_failure 'a symlinked edited file' \
	'guest file is unavailable: /etc/rc.conf' edit_guest_config
[ "$(cat "$outside_file")" = untouched ] ||
	fail 'guest edit followed a symlink'
rm "$guest_root/etc/rc.conf"
mv "$work/rc.conf.valid" "$guest_root/etc/rc.conf"
log 'symlinked install destinations rejected'

# A failed step stops installation even under an `if` caller, where errexit
# is off.
set +e
(
	# shellcheck disable=SC2329
	chmod() {
		case $2 in
			*/usr/local/libexec/ajo/app-launch) return 1 ;;
		esac
		command chmod "$@"
	}
	if run_image_function install_guest; then exit 0; else exit "$?"; fi
) > "$stdout_file" 2> "$stderr_file"
install_status=$?
set -e
[ "$install_status" -eq 1 ] || fail 'guest installation continued after a failed step'
grep -Fqx '[ajo] [error] cannot install guest file: /usr/local/libexec/ajo/app-launch' \
	"$stderr_file" || fail 'guest installation failure was not named'

# Shipped configuration is edited only while it has the reviewed shape: the
# first run already set the FD budget, so nginx.conf no longer qualifies.
expect_image_failure 'an nginx.conf that already sets an FD budget' \
	'cannot edit guest file: /etc/nginx/nginx.conf' edit_guest_config
rm "$guest_root/etc/init.d/networking"
expect_image_failure 'a missing networking service' \
	'required OpenRC service is missing: /etc/init.d/networking' enable_services
log 'sealed image failure paths passed'

# The release directory is named by its tag and holds the image, the admin,
# the manifest and the lock, with checksums naming each one <tag>/<asset>.
release_parent=$work/releases
mkdir "$release_parent"
printf 'image\n' > "$work/work/image.raw.bz2"
printf 'manifest\n' > "$work/work/manifest.tsv"
cp "$admin_bytes" "$work/work/admin.oci"
(
	# shellcheck source=/dev/null
	. "$root/src/lib.sh"
	# shellcheck source=/dev/null
	. "$image_library"
	# shellcheck disable=SC2034
	repo_root=$root
	# shellcheck disable=SC2034
	work_dir=$work/work
	# shellcheck disable=SC2034
	output_parent=$release_parent
	# shellcheck disable=SC2034
	output_parent_identity=$(path_identity "$release_parent")
	release_tag=hostimage-0123456789abcdef
	# shellcheck disable=SC2034
	release_dir=$release_parent/$release_tag
	stage_release
	publish_release
) > "$stdout_file" 2> "$stderr_file" ||
	fail "release staging failed: $(cat "$stderr_file")"
release=$release_parent/hostimage-0123456789abcdef
[ "$(find "$release_parent" -mindepth 1 -maxdepth 1)" = "$release" ] ||
	fail 'release staging left another entry beside the release'
[ "$(cd "$release" && echo *)" = \
	'admin.oci checksums.sha256 image.raw.bz2 inputs.lock manifest.tsv' ] ||
	fail 'the release does not hold exactly its assets'
awk '{ print $2 }' "$release/checksums.sha256" > "$work/release-names"
printf 'hostimage-0123456789abcdef/%s\n' image.raw.bz2 admin.oci manifest.tsv \
	inputs.lock | cmp -s - "$work/release-names" ||
	fail 'the release checksums do not name its assets under its tag'
(cd "$release_parent" && sha256sum -c hostimage-0123456789abcdef/checksums.sha256) \
	> /dev/null 2>&1 || fail 'the release checksums do not verify from its parent'
for asset in admin.oci checksums.sha256 image.raw.bz2 inputs.lock manifest.tsv; do
	assert_mode "$release/$asset" 644
done
assert_mode "$release" 755
log 'release directory passed'
