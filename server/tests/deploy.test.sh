#!/bin/sh
# Contract suite for deploy v0. Runs against fake ssh and scp, so it touches no
# host and starts nothing.
#
# What it holds the script to is what a deploy can get wrong quietly: publishing
# an App on every interface, publishing it on a port the host's nginx does not
# proxy to, replacing a running App by accident, and reporting success because a
# container started rather than because it answered.
set -eu

export LC_ALL=C

case $0 in
	*/*) test_parent=${0%/*} ;;
	*) test_parent=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_parent" && pwd -P) ||
	{ printf '[ajo] [error] deploy test: cannot resolve test directory\n' >&2; exit 1; }
subject=$test_dir/../packages/ajo-kit-server/deploy.sh
# Read, never executed: the vhost the App has to be reachable through lives in
# the image builder, and no other suite sees both halves of that coupling.
image_subject=$test_dir/../src/providers/digitalocean.sh
guest_dir=$test_dir/../src/guest
admin_containerfile=$test_dir/../.oci/admin/Containerfile

fail() {
	printf '[ajo] [error] deploy test: %s\n' "$*" >&2
	exit 1
}

[ -f "$subject" ] && [ ! -L "$subject" ] ||
	fail 'packages/ajo-kit-server/deploy.sh is missing or unsafe'
[ -f "$image_subject" ] && [ ! -L "$image_subject" ] ||
	fail 'src/providers/digitalocean.sh is missing or unsafe'
[ -f "$admin_containerfile" ] && [ ! -L "$admin_containerfile" ] ||
	fail '.oci/admin/Containerfile is missing or unsafe'
for required_command in awk grep mktemp printf rm sh; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

# Taken from the subject rather than written here. A test that spells the port
# out itself cannot tell agreement from a third copy of the same number.
deploy_port=$(awk -F= '$1 == "APP_PORT" { print $2; exit }' "$subject")
case $deploy_port in
	'' | *[!0-9]*) fail 'cannot read APP_PORT from packages/ajo-kit-server/deploy.sh' ;;
esac

umask 077
test_root=$(mktemp -d /tmp/ajo-deploy-test.XXXXXX) || fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-deploy-test.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup_test_root() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	case ${test_root:-} in
		/tmp/ajo-deploy-test.*) rm -rf -- "$test_root" || cleanup_status=1 ;;
		*) cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup_test_root EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

fake_bin=$test_root/bin
calls=$test_root/calls
mkdir -p "$fake_bin"
archive=$test_root/app.oci
key=$test_root/id
printf 'oci\n' > "$archive"
printf 'key\n' > "$key"

# Fake ssh. Records every remote command, and answers the handful the script
# actually branches on. AJO_FAKE_* switches drive the failure cases.
cat > "$fake_bin/ssh" <<'FAKE'
#!/bin/sh
for arg in "$@"; do remote=$arg; done
printf '%s\n' "$remote" >> "$AJO_FAKE_CALLS"
if [ "${AJO_FAKE_UNREACHABLE:-0}" = 1 ]; then
	printf 'Host key verification failed.\n' >&2
	exit 255
fi
case $remote in
	true) exit 0 ;;
	*'command -v podman'*)
		[ "${AJO_FAKE_NO_PODMAN:-0}" = 1 ] && exit 1
		exit 0 ;;
	*"port-claim 'admin'"*)
		printf '8080\n'; exit 0 ;;
	*port-claim*)
		[ "${AJO_FAKE_CLAIM_HOSTPORT:-0}" = 1 ] && { printf '8080\n'; exit 0; }
		printf '8081\n'; exit 0 ;;
	*'podman container exists'*)
		[ "${AJO_FAKE_NAME_TAKEN:-0}" = 1 ] && exit 0
		exit 1 ;;
	*'podman inspect'*)
		printf 'localhost/admin:v100 sha256:aabbccddee\n'; exit 0 ;;
	*'podman images'*)
		printf 'v100\nv99\nv98\nv97\n'; exit 0 ;;
	*'podman load'*)
		sh -c "$remote"; exit $? ;;
	*app-launch*)
		[ "${AJO_FAKE_RUN_FAILS:-0}" = 1 ] && exit 1
		exit 0 ;;
	*wget*)
		[ "${AJO_FAKE_NEVER_ANSWERS:-0}" = 1 ] && exit 1
		exit 0 ;;
	*) exit 0 ;;
esac
FAKE
chmod 0755 "$fake_bin/ssh"

# Execute the actual remote pipeline against a fake producer, so its exit
# status is not inferred from the command text.
cat > "$fake_bin/podman" <<'FAKE'
#!/bin/sh
[ "$1" = load ] || exit 1
if [ "${AJO_FAKE_LOAD_FAILS:-0}" = 1 ]; then
	printf 'Error: invalid archive\n' >&2
	exit 1
fi
printf 'Loaded image: localhost/admin:0\n'
FAKE
chmod 0755 "$fake_bin/podman"
# The body of a script being written out, not an expansion here.
# shellcheck disable=SC2016
printf '#!/bin/sh\nprintf "scp %%s\\n" "$*" >> "$AJO_FAKE_CALLS"\nexit 0\n' > "$fake_bin/scp"
chmod 0755 "$fake_bin/scp"
# The subject sleeps between health probes; a suite that really slept would
# spend minutes proving nothing about time.
printf '#!/bin/sh\nexit 0\n' > "$fake_bin/sleep"
chmod 0755 "$fake_bin/sleep"

PATH=$fake_bin:$PATH
export PATH AJO_FAKE_CALLS
AJO_FAKE_CALLS=$calls

passed=0
ok() { passed=$((passed + 1)); printf 'ok %s - %s\n' "$passed" "$1"; }

run_deploy() {
	: > "$calls"
	set +e
	sh "$subject" "$@" > "$test_root/out" 2> "$test_root/err"
	deploy_status=$?
	set -e
}

run_deploy "$archive" "$key" ajo-ops@host admin
[ "$deploy_status" -eq 0 ] || fail 'deploy failed on the happy path'
ok 'deploy succeeds when the App answers'

# A deploy is the one event that changes what runs on the host, so it must
# poke the apps projection -- that is what turns the admin screen's next
# paint from "within a minute" into "now".
grep -Fq 'apps-projection' "$calls" ||
	fail 'deploy did not refresh the host apps projection'
grep -Fq 'images-projection' "$calls" ||
	fail 'deploy did not refresh the host images projection after the load'
ok 'deploy refreshes the apps projection after the App answers'

# The run flags moved into the image the day the ops agent became a second
# launcher of App containers: /usr/local/libexec/ajo/app-launch is the ONE
# run line, and deploy.sh execs it. The flag contracts below therefore read
# the launcher's source out of the image builder; what the calls log proves
# is that deploy actually goes through it.
launcher_source=$guest_dir/app-launch.sh
[ -s "$launcher_source" ] || fail 'app-launch source is missing'
grep -Eq "app-launch 'admin' 'localhost/admin:v[1-9][0-9]*'" "$calls" ||
	fail 'deploy did not launch through the image app launcher'
grep -Fq 'podman run' "$calls" &&
	fail 'deploy ran a container beside the one launcher'
ok 'deploy launches only through the image one true launcher'

# The one that would be invisible in production and catastrophic on a Droplet: a
# bare -p binds every interface, and the host runs no ingress in front of it.
# Since the port registry, the host-side port is looked up per App; inside the
# container every App listens on the base port.
# Literal launcher source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq -- "-p \"127.0.0.1:\$port:$deploy_port\"" "$launcher_source" ||
		fail 'the launcher does not publish the claimed port on loopback only'
	grep -Fq '/var/lib/ajo-state/ports/ports.tsv' "$launcher_source" ||
		fail 'the launcher does not take its port from the registry'
	grep -Fq 'app-launch: no claimed port for' "$launcher_source" ||
		fail 'the launcher starts Apps that never claimed a port'
}
grep -Eq -- '-p [0-9]+:[0-9]+' "$launcher_source" &&
	fail 'the launcher publishes a port on every interface'
ok 'the launcher publishes the claimed port on loopback, never on every interface'

# Loopback is only half of it: the App also has to be on the port the host will
# ask for. deploy.sh cannot edit nginx -- the vhost is rendered into the image at
# first boot by render_ingress_site, and again for the TLS block by the
# renew-cert wrapper, both as `proxy_pass http://127.0.0.1:8080;`. Let those
# numbers drift apart and the deploy still reports success, because it probes the
# port it published, while every request through the ingress gets the 503 that
# means "no App here". Nothing that runs at deploy time can see both numbers.
#
# Counted with -o and not -c: -c counts matching lines, so two directives sharing
# one line would let a divergent port hide behind an agreeing one.
vhost_grep() {
	grep -h "$@" "$guest_dir/first-boot.sh" "$guest_dir/app-vhost.sh" "$guest_dir/renew-cert.sh"
}
vhost_grep -Fq "proxy_pass http://127.0.0.1:$deploy_port;" ||
	fail "the image vhost does not proxy to the port deploy publishes: $deploy_port"
image_proxies=$(vhost_grep -o -F 'proxy_pass http://127.0.0.1:' | wc -l)
agreeing_proxies=$(vhost_grep -o -F "proxy_pass http://127.0.0.1:$deploy_port;" | wc -l)
# The app templates legitimately proxy a VARIABLE port (each App's claimed
# one): the HTTP block app-vhost renders, and its TLS mirror in renew-cert.
# Every literal-port proxy must still be the base port, and exactly those
# two variable proxies may exist.
# shellcheck disable=SC2016
variable_proxies=$(vhost_grep -o -E 'proxy_pass http://127\.0\.0\.1:\$(port|block_port);' | wc -l)
[ "$variable_proxies" -eq 2 ] ||
	fail "expected exactly two variable-port proxies (the app templates), found $variable_proxies"
[ "$((agreeing_proxies + variable_proxies))" -eq "$image_proxies" ] ||
	fail "the image proxies to a port deploy does not publish: $agreeing_proxies of $image_proxies literal vhosts agree on $deploy_port"
ok 'deploy publishes the exact port the image vhost proxies to'

# Every proxying vhost must switch buffering off: nginx's default pools SSE
# beats in its proxy buffer, and the panel's freshness chip reads the pooled
# silence as a dead stream. Found live 2026-08-06, the first session that
# looked at the panel through nginx instead of the tunnel; verified fixed by
# hot-patch on the same host before teardown.
buffering_off=$(vhost_grep -o -F 'proxy_buffering off;' | wc -l)
[ "$buffering_off" -eq "$image_proxies" ] ||
	fail "only $buffering_off of $image_proxies proxying vhosts switch buffering off"
ok 'every vhost lets the SSE stream flush per event'

# The loopback story has a third leg: the admin's documented access path is an
# ssh tunnel to this same port, and sshd's PermitOpen must name it -- an image
# that publishes on loopback but refuses the tunnel serves nobody without DNS.
grep -Fq "PermitOpen 127.0.0.1:$deploy_port" "$image_subject" ||
	fail "the image does not permit the ssh tunnel to the port deploy publishes: $deploy_port"
grep -Fq 'AllowTcpForwarding local' "$image_subject" ||
	fail 'the image does not own the AllowTcpForwarding directive'
ok 'the image permits the ssh tunnel to exactly the deployed port'

# The retired argument had a second job nothing replaced. Its validation refused
# 80, 443 and 0, and the constant that took its place inherited none of that:
# rootless podman cannot bind below 1024, and nginx in the same image already
# owns 80.
case $deploy_port in
	'' | *[!0-9]*) fail "the App port is not a number: $deploy_port" ;;
esac
[ "$deploy_port" -ge 1024 ] && [ "$deploy_port" -le 65535 ] ||
	fail "the App port is one rootless podman cannot bind: $deploy_port"
ok 'the App port stays in the unprivileged range'

for hardening in '--cap-drop=ALL' '--security-opt=no-new-privileges' '--read-only' 'ro=true'; do
	grep -Fq -- "$hardening" "$launcher_source" ||
		fail "the launcher dropped the hardening flag: $hardening"
done
ok 'the launcher keeps every hardening flag the App is documented to run with'

# Two mounts, pointing opposite ways, and the direction is the whole
# contract. The state tree is what the host publishes and every App reads; an
# edit that made it writable would let one tenant rewrite what the admin screen
# reports about all of them -- so it is asserted by name, not by counting a
# `ro=true` that the data mount could satisfy on its behalf.
# Literal launcher source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq -- 'src=/var/lib/ajo-state,dst=/ajo/state,ro=true' "$launcher_source" ||
		fail 'the launcher does not mount the host state tree read-only'
	grep -Fq -- 'src=/var/lib/ajo-data/$app,dst=/ajo/data' "$launcher_source" ||
		fail 'the launcher does not mount the App its own data directory'
	grep -Eq -- 'src=/var/lib/ajo-data/\$app,dst=/ajo/data[^ "]*ro=true' "$launcher_source" &&
		fail 'the launcher mounts the App data directory read-only'
}
ok 'the launcher mounts state read-only and data writable, each by name'

# The uid the App writes as is not the uid a chown would naturally pick:
# rootless podman maps container 1000 into the operator's subuid range. Doing
# it inside `podman unshare` is what keeps the number out of the source and
# correct across a range change; a plain chown here would produce a directory
# the App cannot open, and the failure would arrive as a runtime EACCES.
grep -Fq 'podman unshare chown 1000' "$calls" ||
	fail 'deploy did not give the App data directory to the mapped App uid'
grep -Eq 'chown (1000:1000|-R )?[^ ]*/var/lib/ajo-data' "$calls" &&
	fail 'deploy chowned the App data directory outside the user namespace'
ok 'deploy hands the data directory to the uid the App really writes as'

# The disk decision happens before even the stable port claim changes state,
# and it is the root helper's published free-block/free-inode measurement.
floor_at=$(grep -n 'app-boundary floor deploy' "$calls" | head -1 | cut -d: -f1)
claim_at=$(grep -n "port-claim 'admin'" "$calls" | head -1 | cut -d: -f1)
copy_at=$(grep -n '^scp ' "$calls" | head -1 | cut -d: -f1)
[ -n "$floor_at" ] && [ -n "$claim_at" ] && [ -n "$copy_at" ] &&
	[ "$floor_at" -lt "$claim_at" ] && [ "$floor_at" -lt "$copy_at" ] ||
	fail 'deploy did not prove the storage floor before changing or copying state'
ok 'deploy proves the published storage floor before the port claim and upload'

# The floor helper is the deploy's admission authority. Its deploy branch adds
# the complete tenant ceiling before delivery headroom, for blocks and inodes;
# reading the constants from the image avoids a second copy of either limit.
app_quota_kib=$(awk -F= '$1 == "AJO_APP_QUOTA_KIB" { print $2; count++ }
	END { if (count != 1) exit 1 }' "$guest_dir/resource-limits.conf") ||
	fail 'cannot read the App block quota from the image'
app_quota_inodes=$(awk -F= '$1 == "AJO_APP_QUOTA_INODES" { print $2; count++ }
	END { if (count != 1) exit 1 }' "$guest_dir/resource-limits.conf") ||
	fail 'cannot read the App inode quota from the image'
deploy_headroom_kib=$(awk -F= '$1 == "AJO_DEPLOY_WRITE_KIB_HEADROOM" { print $2; count++ }
	END { if (count != 1) exit 1 }' "$guest_dir/resource-limits.conf") ||
	fail 'cannot read deploy block headroom from the image'
deploy_headroom_inodes=$(awk -F= '$1 == "AJO_DEPLOY_WRITE_INODE_HEADROOM" { print $2; count++ }
	END { if (count != 1) exit 1 }' "$guest_dir/resource-limits.conf") ||
	fail 'cannot read deploy inode headroom from the image'
for deploy_storage_value in \
	"$app_quota_kib" "$app_quota_inodes" \
	"$deploy_headroom_kib" "$deploy_headroom_inodes"
do
	case $deploy_storage_value in
		'' | *[!0-9]* | 0) fail 'the deploy storage contract contains an invalid value' ;;
	esac
done
# Literal helper source under test, not expansions here.
# shellcheck disable=SC2016
{
	grep -Fq 'write_kib=$((AJO_APP_QUOTA_KIB + AJO_DEPLOY_WRITE_KIB_HEADROOM))' \
		"$guest_dir/app-boundary.sh" ||
		fail 'deploy admission does not add the tenant block quota to delivery headroom'
	grep -Fq 'write_inodes=$((AJO_APP_QUOTA_INODES + AJO_DEPLOY_WRITE_INODE_HEADROOM))' \
		"$guest_dir/app-boundary.sh" ||
		fail 'deploy admission does not add the tenant inode quota to delivery headroom'
}
required_deploy_kib=$((app_quota_kib + deploy_headroom_kib))
required_deploy_inodes=$((app_quota_inodes + deploy_headroom_inodes))
[ "$required_deploy_kib" -gt "$app_quota_kib" ] &&
	[ "$required_deploy_inodes" -gt "$app_quota_inodes" ] ||
	fail 'deploy admission does not preserve positive delivery headroom'
ok 'deploy admits floor plus the complete tenant quota and delivery headroom'

# The recommended fix for the uid problem everywhere on the internet, and a
# privilege escalation here: uid 1000 on this host is ajo-ops, which holds
# passwordless doas to root.
grep -Fq -- '--userns=keep-id' "$launcher_source" &&
	fail 'the launcher mapped the App onto the operator account'
grep -Fq -- '--userns=keep-id' "$calls" &&
	fail 'deploy mapped the App onto the operator account'
ok 'nothing maps a tenant onto the operator uid'

# The App's log is a pinned k8s-file with its size cap: the file outlives the
# container, and max-size IS the retention story -- podman truncates the one
# file in place; nothing here may imply numbered siblings that do not exist.
# shellcheck disable=SC2016
{
	grep -Fq -- '--log-driver k8s-file' "$launcher_source" ||
		fail 'the launcher did not pin the k8s-file log driver'
	grep -Fq -- 'path=/var/lib/ajo-logs/$app/ctr.log' "$launcher_source" ||
		fail 'the launcher did not pin the App log to its own leaf'
	grep -Eq -- 'max-size=[0-9]+[km]b' "$launcher_source" ||
		fail 'the launcher set no size cap on the App log'
}
ok 'the launcher pins the App log to a capped file the container cannot outgrow'

# conmon writes that file 0640 and no option widens it (measured, podman 5.8).
# The directory is therefore setgid with the App gid, set INSIDE the user
# namespace: outside it, chmod silently drops setgid for a group the caller
# is not in (also measured), and the failure would arrive later as an admin
# that mounts logs it cannot open. 2755: nothing but conmon writes here.
grep -Fq 'podman unshare sh -c' "$calls" ||
	fail 'deploy did not enter the user namespace to prepare the log directory'
grep -Fq "chgrp 1000 '/var/lib/ajo-logs/admin' && chmod 2755 '/var/lib/ajo-logs/admin'" "$calls" ||
	fail 'deploy did not make the log directory setgid inside the user namespace'
ok 'deploy prepares the log leaf so the admin mapped uid can read what conmon writes'

# The read grant lands on the App's GID -- and a scratch image has no
# /etc/passwd, so `USER 1000` alone runs the process with gid 0, outside the
# group the directory grants (measured, podman 5.8: gid 1000 reads conmon's
# 0640 file, gid 0 cannot; live 2026-08-10 as the Logs tab's "no log file").
# The base image every tenant inherits from must pin BOTH halves.
grep -Fqx 'USER 1000:1000' "$test_dir/../.oci/base/Containerfile" ||
	fail 'the base image does not pin USER 1000:1000, so the log grant misses its gid'
ok 'the base image runs tenants as 1000:1000 so the log grant lands'

admin_production_envs=$(awk '$0 == "ENV NODE_ENV=production" { count++ } END { print count + 0 }' \
	"$admin_containerfile") || fail 'cannot inspect the admin OCI Containerfile'
[ "$admin_production_envs" -eq 1 ] ||
	fail "the admin OCI Containerfile must contain exactly one literal ENV NODE_ENV=production, found $admin_production_envs"
ok 'the admin OCI image explicitly selects the engine production mode'

# The typed-ops capability is a mount, not a flag the host-side agent could be
# talked into. A plain deploy must not carry it -- an App that never asked has
# no path to the agent at all. The logs tree rides the same bundle: a plain
# App writes its own log and reads nobody's. In the launcher the bundle
# exists only inside the --ops branch; in the calls, a plain deploy's
# launch carries no --ops at all.
grep -Eq "app-launch 'admin' '[^']*' --ops" "$calls" &&
	fail 'deploy handed the ops capability to an App that never asked for it'
launcher_ops_mounts=$(grep -c 'src=/var/lib/ajo-ops/requests' "$launcher_source")
[ "$launcher_ops_mounts" -eq 1 ] ||
	fail 'the launcher does not confine the ops FIFO to one assignment'
grep -Fq 'ops_mount="--mount type=bind,src=/var/lib/ajo-ops/requests,dst=/ajo/ops/requests --mount type=bind,src=/var/lib/ajo-logs,dst=/ajo/logs,ro=true "' "$launcher_source" ||
	fail 'the launcher ops bundle is not the FIFO writable plus the logs tree read-only'
ok 'deploy keeps the ops capability out of a plain deploy'

# And when asked, the capability travels as the one literal into the one
# launcher; the bundle's exact shape (FIFO writable and file-only, logs tree
# read-only) was pinned against the launcher source above.
run_deploy "$archive" "$key" ajo-ops@host admin --ops
[ "$deploy_status" -eq 0 ] || fail 'deploy with --ops failed'
grep -Eq "app-launch 'admin' 'localhost/admin:v[1-9][0-9]*' --ops$" "$calls" ||
	fail 'deploy with --ops did not hand the capability to the launcher'
ok 'deploy hands the ops capability only when asked, through the launcher'

grep -Fq 'podman load' "$calls" || fail 'deploy did not sideload the image'
grep -Fq 'podman pull' "$calls" && fail 'deploy pulled from a registry'
ok 'deploy sideloads and never pulls'

# Every arriving version gets its own permanent name, and the moving build
# tag is retired in the same breath: versions accumulating under real names
# is what makes the way back possible at all.
grep -Eq "podman tag 'localhost/admin:0' 'localhost/admin:v[1-9][0-9]*'" "$calls" ||
	fail 'deploy did not version the loaded image under its own tag'
grep -Fq "podman rmi 'localhost/admin:0'" "$calls" ||
	fail 'deploy left the moving build tag behind'
grep -Eq "app-launch 'admin' 'localhost/admin:v[1-9][0-9]*'" "$calls" ||
	fail 'deploy ran something other than the versioned tag'
ok 'deploy versions on arrival and runs the version, never the moving tag'

# Success settles retention: the newest RETAIN tags stay, the rest are
# untagged -- read from the subject, so the test cannot agree with a stale
# copy of the number. The fake host lists v100 v99 v98 v97.
deploy_retain=$(awk -F= '$1 == "RETAIN" { print $2; exit }' "$subject")
[ "$deploy_retain" = 3 ] ||
	fail "RETAIN is $deploy_retain, and this suite's fixture assumes 3"
grep -Fq "podman rmi 'localhost/admin:v97'" "$calls" ||
	fail 'deploy did not prune past the retention budget'
for kept in v100 v99 v98; do
	grep -Fq "podman rmi 'localhost/admin:$kept'" "$calls" &&
		fail "deploy pruned $kept, which is inside the retention budget"
done
ok 'deploy keeps the newest versions and untags the rest'

# The port comes from the host registry, claimed before anything exists to
# clean up -- and the App on the HOST's own port gets no vhost of its own:
# the baked vhosts own that name, and admin.<host> would mint passkeys
# against a second relying party by accident.
grep -Fq "port-claim 'admin'" "$calls" ||
	fail 'deploy did not claim the App port from the registry'
grep -Fq "127.0.0.1:$deploy_port/" "$calls" ||
	fail 'deploy did not probe the claimed port'
grep -Fq 'app-vhost' "$calls" &&
	fail "deploy rendered a vhost for the App on the host's own port"
ok 'deploy claims the port and leaves the host name to the baked vhosts'

# A second App: its own port, and its name goes live only after the App
# answers -- a vhost proxying to a dead port would be the ingress promising
# what nothing serves.
run_deploy "$archive" "$key" ajo-ops@host blog
[ "$deploy_status" -eq 0 ] || fail 'second-App deploy failed'
grep -Fq "port-claim 'blog'" "$calls" ||
	fail 'the second App did not claim its port'
grep -Fq '127.0.0.1:8081/' "$calls" ||
	fail 'the second App health check did not probe its claimed port'
grep -Fq "doas /usr/local/libexec/ajo/app-vhost 'blog' 8081" "$calls" ||
	fail 'the second App name never went live'
vhost_at=$(grep -n 'app-vhost' "$calls" | head -1 | cut -d: -f1)
answered_at=$(grep -n '127.0.0.1:8081/' "$calls" | head -1 | cut -d: -f1)
[ -n "$vhost_at" ] && [ -n "$answered_at" ] && [ "$answered_at" -lt "$vhost_at" ] ||
	fail 'the vhost went live before the App answered'
ok 'a second App gets its own port and its name goes live only after it answers'

# A flag that is not one of the two admitted is refused by name, so a typo
# cannot deploy an App that silently lacks the capability it wanted.
run_deploy "$archive" "$key" ajo-ops@host admin --ops-please
[ "$deploy_status" -ne 0 ] || fail 'deploy accepted a flag it does not know'
grep -Fq 'unknown argument' "$test_root/err" ||
	fail 'deploy did not refuse the unknown flag by name'
grep -Fq 'app-launch' "$calls" &&
	fail 'deploy started an App for an --ops typo it had already rejected'
ok 'deploy admits exactly two flags and refuses their typos'

# An environment is an App whose name has a dot: --env composes the unit
# once, and every claim, tag, leaf and hostname derives from that one name.
# The developer typed `blog --env staging`; they never computed a hostname,
# and staging.blog.<host> exists the moment the App answers.
run_deploy "$archive" "$key" ajo-ops@host blog --env staging
[ "$deploy_status" -eq 0 ] || fail 'the staging deploy failed'
grep -Fq "port-claim 'staging.blog'" "$calls" ||
	fail 'the environment did not claim under its composed name'
grep -Eq "app-launch 'staging.blog' 'localhost/staging.blog:v[1-9][0-9]*'" "$calls" ||
	fail 'the environment did not launch under its composed name'
grep -Fq "mkdir -p -m 0750 '/var/lib/ajo-data/staging.blog'" "$calls" ||
	fail 'the environment did not get its own data leaf'
grep -Fq "doas /usr/local/libexec/ajo/app-vhost 'staging.blog' 8081" "$calls" ||
	fail 'the environment name never went live'
ok 'an environment is one composed name, derived everywhere'

# The typed channel is the admin's capability, and the admin has no
# environments: the combination is refused before anything is claimed.
run_deploy "$archive" "$key" ajo-ops@host blog --env staging --ops
[ "$deploy_status" -ne 0 ] || fail 'an environment accepted the ops capability'
grep -Fq 'never carries --ops' "$test_root/err" ||
	fail 'the refusal did not name the rule'
grep -Fq 'port-claim' "$calls" &&
	fail 'the refusal came after something was already claimed'
ok 'an environment never carries the typed-channel capability'

# The label grammar is the same one every name segment obeys.
run_deploy "$archive" "$key" ajo-ops@host blog --env 'Staging'
[ "$deploy_status" -ne 0 ] || fail 'a garbage environment label deployed'
grep -Fq 'environment label must be' "$test_root/err" ||
	fail 'the label refusal did not name its grammar'
ok 'an environment label is held to the segment grammar'

# The host port belongs to the host name. An environment claiming it means
# no production App exists yet: refuse, rather than let a staging quietly
# become what the host's name serves.
AJO_FAKE_CLAIM_HOSTPORT=1 export AJO_FAKE_CLAIM_HOSTPORT
run_deploy "$archive" "$key" ajo-ops@host blog --env staging
unset AJO_FAKE_CLAIM_HOSTPORT
[ "$deploy_status" -ne 0 ] || fail 'an environment took the host port'
grep -Fq 'deploy the App itself before its environments' "$test_root/err" ||
	fail 'the host-port refusal did not say the way out'
grep -Fq 'app-launch' "$calls" &&
	fail 'an environment launched on the host port anyway'
ok 'an environment can never become what the host name serves'

# A container that started is not a deploy. Answering is.
AJO_FAKE_NEVER_ANSWERS=1 export AJO_FAKE_NEVER_ANSWERS
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_NEVER_ANSWERS
[ "$deploy_status" -ne 0 ] ||
	fail 'deploy reported success for an App that never answered'
grep -Fq 'never answered' "$test_root/err" ||
	fail 'deploy did not say the App never answered'
ok 'deploy fails when the container runs but the App does not answer'

# And it must not leave the name and the port held by something serving nothing.
grep -Fq 'podman rm -f' "$calls" ||
	fail 'deploy left a container behind after failing'
ok 'deploy removes the container it started when the deploy fails'

# Replace is legal since v1 -- and only because there is a way back. What
# the running App uses is read BEFORE anything stops (the id as well as the
# name: a load can steal a moving tag, so the way back is the id), and the
# stop happens only after the new version is loaded and named.
AJO_FAKE_NAME_TAKEN=1 export AJO_FAKE_NAME_TAKEN
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_NAME_TAKEN
[ "$deploy_status" -eq 0 ] || fail 'replace deploy failed on its happy path'
inspect_at=$(grep -n 'podman inspect' "$calls" | head -1 | cut -d: -f1)
load_at=$(grep -n 'podman load' "$calls" | head -1 | cut -d: -f1)
stop_at=$(grep -n "podman rm -f 'admin'" "$calls" | head -1 | cut -d: -f1)
run_at=$(grep -n 'app-launch' "$calls" | head -1 | cut -d: -f1)
[ -n "$inspect_at" ] && [ -n "$load_at" ] && [ -n "$stop_at" ] && [ -n "$run_at" ] ||
	fail 'replace deploy is missing one of inspect/load/stop/run'
[ "$inspect_at" -lt "$stop_at" ] ||
	fail 'replace deploy stopped the running App before recording what it uses'
[ "$load_at" -lt "$stop_at" ] ||
	fail 'replace deploy stopped the running App before the new version had landed'
[ "$stop_at" -lt "$run_at" ] ||
	fail 'replace deploy ran the new version while the old one held the port'
ok 'replace records the way back, lands the new version, and only then stops the old'

# A new version that never answers is removed and the RECORDED IMAGE ID is
# started again under the same flags -- and the deploy still fails: a
# rollback that reported success would teach the caller their version
# shipped.
AJO_FAKE_NAME_TAKEN=1 AJO_FAKE_NEVER_ANSWERS=1
export AJO_FAKE_NAME_TAKEN AJO_FAKE_NEVER_ANSWERS
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_NAME_TAKEN AJO_FAKE_NEVER_ANSWERS
[ "$deploy_status" -ne 0 ] || fail 'a rollback reported success for a version that never answered'
grep -Fq "'sha256:aabbccddee'" "$calls" ||
	fail 'the failed replace did not start the previous version back by image id'
grep -Fq 'previous version' "$test_root/err" ||
	fail 'the failed replace did not report the way back it took'
run_count=$(grep -c 'app-launch' "$calls")
[ "$run_count" -eq 2 ] ||
	fail "the failed replace ran $run_count containers, not new-then-previous"
ok 'a replace that never answers rolls back to the recorded id, and still fails'

# The naming boundary: a container someone started by hand is not this
# tool's to replace.
AJO_FAKE_NAME_TAKEN=1 export AJO_FAKE_NAME_TAKEN
sed 's|localhost/admin:v100|docker.io/library/nginx:latest|' "$fake_bin/ssh" > "$fake_bin/ssh.foreign"
mv "$fake_bin/ssh.foreign" "$fake_bin/ssh"
chmod 0755 "$fake_bin/ssh"
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_NAME_TAKEN
sed 's|docker.io/library/nginx:latest|localhost/admin:v100|' "$fake_bin/ssh" > "$fake_bin/ssh.orig"
mv "$fake_bin/ssh.orig" "$fake_bin/ssh"
chmod 0755 "$fake_bin/ssh"
[ "$deploy_status" -ne 0 ] || fail 'deploy replaced a container it did not deploy'
grep -Fq 'not this tool' "$test_root/err" ||
	fail 'deploy did not name the foreign-container refusal'
grep -Fq 'podman rm -f' "$calls" && fail 'deploy stopped a container it refused to replace'
ok 'deploy refuses to replace what it did not deploy, before anything stops'

AJO_FAKE_NO_PODMAN=1 export AJO_FAKE_NO_PODMAN
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_NO_PODMAN
[ "$deploy_status" -ne 0 ] || fail 'deploy continued without podman'
grep -Fq 'reachable but has no podman' "$test_root/err" ||
	fail 'deploy did not distinguish a reachable host from a missing podman'
ok 'deploy stops when the host has no podman, and says it was reachable'

# Found by composing the whole thing in QEMU: an untrusted host key made the
# script report "the host has no podman", which sends whoever reads it to debug
# podman on a host they never reached.
AJO_FAKE_UNREACHABLE=1 export AJO_FAKE_UNREACHABLE
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_UNREACHABLE
[ "$deploy_status" -ne 0 ] || fail 'deploy continued against an unreachable host'
grep -Fq 'cannot reach' "$test_root/err" ||
	fail 'deploy blamed something other than reachability'
grep -Fq 'host key is not trusted' "$test_root/err" ||
	fail 'deploy did not explain an untrusted host key'
grep -Fq 'no podman' "$test_root/err" &&
	fail 'deploy blamed podman for a host it never reached'
ok 'deploy names an unreachable host as unreachable, not as missing podman'

run_deploy "$test_root/absent.oci" "$key" ajo-ops@host admin
[ "$deploy_status" -ne 0 ] || fail 'deploy accepted a missing archive'
ok 'deploy refuses an archive that is not there'

for bad_name in 'Admin' 'admin_app' '-admin' 'admin-'; do
	run_deploy "$archive" "$key" ajo-ops@host "$bad_name"
	[ "$deploy_status" -ne 0 ] ||
		fail "deploy accepted an unsafe app name: $bad_name"
done
ok 'deploy refuses an app name that is not a plain lowercase token'

# The grave of the port argument. It was reachable, documented and validated,
# and still could not work: the image's vhost is the authority and no argument
# can move it. Accepting a fifth argument and ignoring it would be the same bug
# wearing a quieter face -- a caller that passes 9090, sees success and believes
# 9090 is what the host serves.
run_deploy "$archive" "$key" ajo-ops@host admin 9090
[ "$deploy_status" -ne 0 ] || fail 'deploy accepted an argument it cannot honour'
grep -Fq 'port comes from the host registry' "$test_root/err" ||
	fail 'deploy did not say the port is not the caller to choose'
grep -Fq 'app-launch' "$calls" &&
	fail 'deploy started an App for a call it had already rejected'
ok 'deploy refuses a port argument instead of silently ignoring it'

export AJO_FAKE_LOAD_FAILS=1
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_LOAD_FAILS
[ "$deploy_status" -ne 0 ] || fail 'deploy reported success after podman load failed'
grep -Fq 'cannot load the OCI archive' "$test_root/err" || fail 'load failure was hidden by its output formatter'
if grep -Fq 'app-launch' "$calls"; then fail 'deploy launched after a failed image load'; fi
ok 'failed image load stops deployment before tagging or launching'

printf '[ajo] deploy contract passed: %s cases\n' "$passed"
