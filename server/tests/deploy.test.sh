#!/bin/sh
# SSH transport contracts use fake commands. Guest/ingress source checks below
# retain the launcher/image invariants; app-deploy.test.sh owns replacement.
set -eu
export LC_ALL=C

case $0 in */*) test_parent=${0%/*} ;; *) test_parent=. ;; esac
test_dir=$(CDPATH='' cd -- "$test_parent" && pwd -P) || exit 1
subject=$test_dir/../packages/ajo-kit-server/deploy.sh
image_subject=$test_dir/../src/providers/digitalocean.sh
guest_dir=$test_dir/../src/guest
launcher_source=$guest_dir/app-launch.sh
admin_containerfile=$test_dir/../.oci/admin/Containerfile
fail() { printf '[ajo] [error] deploy test: %s\n' "$*" >&2; exit 1; }
for file in "$subject" "$image_subject" "$launcher_source" "$admin_containerfile"; do
	[ -f "$file" ] && [ ! -L "$file" ] || fail "source is missing or unsafe: $file"
done
for required_command in awk cmp grep mktemp od printf rm sed sh tr; do
	command -v "$required_command" >/dev/null 2>&1 || fail "required command not found: $required_command"
done
# The launcher owns the container port; compare that value with ingress below.
# shellcheck disable=SC2016
deploy_port=$(sed -n 's/.*127\.0\.0\.1:\$port:\([0-9][0-9]*\)".*/\1/p' "$launcher_source")
case $deploy_port in '' | *[!0-9]*) fail 'cannot read the launcher container port' ;; esac

umask 077
test_root=$(mktemp -d /tmp/ajo-deploy-test.XXXXXX) || fail 'cannot create test directory'
case $test_root in /tmp/ajo-deploy-test.*) ;; *) fail 'unexpected test directory' ;; esac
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
options=$test_root/options
mkdir -p "$fake_bin"
archive=$test_root/app.oci
key=$test_root/id
printf 'oci\n' > "$archive"
printf 'key\n' > "$key"
cat > "$fake_bin/ssh" <<'FAKE'
#!/bin/sh
printf 'ssh %s\n' "$*" >> "$AJO_FAKE_OPTIONS"
for arg in "$@"; do remote=$arg; done
printf '%s\n' "$remote" >> "$AJO_FAKE_CALLS"
case $remote in
	true)
		case ${AJO_FAKE_CONNECT:-ok} in
			hostkey) printf 'Host key verification failed.\n' >&2; exit 255 ;;
			key) printf 'Permission denied (publickey).\n' >&2; exit 255 ;;
			network) printf 'Connection timed out.\n' >&2; exit 255 ;;
		esac
		exit 0 ;;
	'command -v podman >/dev/null 2>&1') exit "${AJO_FAKE_PODMAN:-0}" ;;
	'test -x /usr/local/libexec/ajo/app-deploy') exit "${AJO_FAKE_HELPER:-0}" ;;
	'doas /usr/local/libexec/ajo/app-boundary floor deploy') exit "${AJO_FAKE_FLOOR:-0}" ;;
	'/usr/local/libexec/ajo/app-deploy ssh '*)
		printf 'app-deploy: %s\n' "${AJO_FAKE_RESULT:-succeeded ready v100}"
		exit "${AJO_FAKE_DEPLOY:-0}" ;;
	"rm -f -- '/tmp/ajo-ssh-deploy-"*) exit "${AJO_FAKE_CLEANUP:-0}" ;;
	*) printf 'unexpected remote command: %s\n' "$remote" >&2; exit 97 ;;
esac
FAKE
cat > "$fake_bin/scp" <<'FAKE'
#!/bin/sh
printf 'scp %s\n' "$*" >> "$AJO_FAKE_OPTIONS"
[ "$1" = -i ] && [ "$3" = -o ] && [ "$4" = BatchMode=yes ] && [ "$5" = -o ] && [ "$6" = ConnectTimeout=15 ] || exit 98
shift 6
[ "$#" -eq 2 ] || exit 98
printf 'scp %s %s\n' "$1" "$2" >> "$AJO_FAKE_CALLS"
if [ "${AJO_FAKE_SIGNAL:-0}" = 1 ]; then kill -TERM "$PPID"; fi
exit "${AJO_FAKE_COPY:-0}"
FAKE
AJO_REAL_OD=$(command -v od)
export AJO_REAL_OD
cat > "$fake_bin/od" <<'FAKE'
#!/bin/sh
case ${AJO_FAKE_RANDOM:-ok} in
	failed) exit 1 ;;
	short) printf ' aa bb cc\n'; exit 0 ;;
	invalid) printf 'zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz\n'; exit 0 ;;
esac
exec "$AJO_REAL_OD" "$@"
FAKE
chmod 0755 "$fake_bin/ssh" "$fake_bin/scp" "$fake_bin/od"
PATH=$fake_bin:$PATH
AJO_FAKE_CALLS=$calls
AJO_FAKE_OPTIONS=$options
export PATH AJO_FAKE_CALLS AJO_FAKE_OPTIONS
passed=0
ok() { passed=$((passed + 1)); printf 'ok %s - %s\n' "$passed" "$1"; }
run_deploy() {
	: > "$calls"
	: > "$options"
	set +e
	sh "$subject" "$@" > "$test_root/out" 2> "$test_root/err"
	deploy_status=$?
	set -e
}
identity() {
	sed -n 's|^scp .*:/tmp/ajo-ssh-deploy-\([a-f0-9]*\)\.oci$|\1|p' "$calls"
}
cleaned() {
	transfer_id=$(identity)
	[ "${#transfer_id}" -eq 32 ] || fail 'transfer identity is not 32 hex characters'
	grep -Fqx "rm -f -- '/tmp/ajo-ssh-deploy-$transfer_id.oci'" "$calls" || fail 'cleanup did not name the exact transfer'
	[ "$(grep -c '^rm ' "$calls")" -eq 1 ] || fail 'cleanup removed more than the one transfer'
}

run_deploy "$archive" "$key" ajo-ops@host admin
[ "$deploy_status" -eq 0 ] || fail 'transport failed after helper success'
first_id=$(identity)
cleaned
grep -Fqx "/usr/local/libexec/ajo/app-deploy ssh '$first_id' 'admin'" "$calls" || fail 'transport did not invoke the bound host helper'
[ "$(grep -c '^scp ' "$calls")" -eq 1 ] || fail 'transport did not copy exactly once'
[ "$(wc -l < "$calls")" -eq 7 ] || fail 'transport issued unexpected remote work'
grep -Fq 'app-deploy: succeeded ready v100' "$test_root/out" || fail 'transport swallowed the host outcome'
ok 'one random transfer and one host helper call preserve the host outcome'

expected=$test_root/expected
cat > "$expected" <<EXPECTED
true
command -v podman >/dev/null 2>&1
test -x /usr/local/libexec/ajo/app-deploy
doas /usr/local/libexec/ajo/app-boundary floor deploy
scp $archive ajo-ops@host:/tmp/ajo-ssh-deploy-$first_id.oci
/usr/local/libexec/ajo/app-deploy ssh '$first_id' 'admin'
rm -f -- '/tmp/ajo-ssh-deploy-$first_id.oci'
EXPECTED
cmp "$calls" "$expected" || fail 'identity, host capabilities or floor were not checked before copying'
ok 'identity, dependency and published floor checks precede every transfer'
if grep -E 'StrictHostKeyChecking|UserKnownHostsFile|ssh .* -p |scp .* -P ' "$options"; then fail 'transport overrode SSH trust or configured ports'; fi
[ "$(grep -c -- '-o BatchMode=yes -o ConnectTimeout=15' "$options")" -eq 7 ] || fail 'transport omitted bounded noninteractive SSH options'
ok 'SSH keeps configured trust and uses bounded noninteractive connections'

run_deploy "$archive" "$key" ajo-ops@host admin --ops
[ "$deploy_status" -eq 0 ] || fail 'ops transport failed'
next_id=$(identity)
[ "$next_id" != "$first_id" ] || fail 'separate deployments reused the transfer identity'
grep -Fqx "/usr/local/libexec/ajo/app-deploy ssh '$next_id' 'admin' --ops" "$calls" || fail 'ops capability was not passed exactly once'
cleaned
ok 'operator capability is explicit and each deployment gets a distinct identity'

run_deploy "$archive" "$key" ajo-ops@host blog --env staging
[ "$deploy_status" -eq 0 ] || fail 'environment transport failed'
next_id=$(identity)
grep -Fqx "/usr/local/libexec/ajo/app-deploy ssh '$next_id' 'staging.blog'" "$calls" || fail 'environment was not composed once for the helper'
cleaned
ok 'environment is one validated composed target at the helper boundary'

AJO_FAKE_COPY=1 export AJO_FAKE_COPY
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_COPY
[ "$deploy_status" -ne 0 ] || fail 'partial copy reported success'
cleaned
if grep -Fq '/usr/local/libexec/ajo/app-deploy ssh ' "$calls"; then fail 'copy failure dispatched host work'; fi
ok 'a failed partial copy is cleaned without invoking the helper'

AJO_FAKE_SIGNAL=1 export AJO_FAKE_SIGNAL
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_SIGNAL
[ "$deploy_status" -eq 143 ] || fail 'termination did not preserve its signal exit status'
cleaned
if grep -Fq '/usr/local/libexec/ajo/app-deploy ssh ' "$calls"; then fail 'termination dispatched host work'; fi
ok 'termination after a partial transfer cleans the exact file'

for failure in failed short invalid; do
	AJO_FAKE_RANDOM=$failure export AJO_FAKE_RANDOM
	run_deploy "$archive" "$key" ajo-ops@host admin
	unset AJO_FAKE_RANDOM
	[ "$deploy_status" -ne 0 ] || fail 'invalid randomness produced a deployment identity'
	if grep -Eq '^scp |^rm |/app-deploy ssh ' "$calls"; then fail 'invalid randomness reached transfer or mutation'; fi
done
ok 'failed, short and invalid random output cannot name a transfer'

for failure in 1 42 255; do
	AJO_FAKE_DEPLOY=$failure AJO_FAKE_RESULT='failed readiness_failed v100'
	export AJO_FAKE_DEPLOY AJO_FAKE_RESULT
	run_deploy "$archive" "$key" ajo-ops@host admin
	unset AJO_FAKE_DEPLOY AJO_FAKE_RESULT
	[ "$deploy_status" -eq "$failure" ] || fail "host failure $failure was changed or hidden"
	cleaned
done
ok 'host helper and SSH failures propagate exactly and still clean the transfer'

AJO_FAKE_CLEANUP=1 export AJO_FAKE_CLEANUP
run_deploy "$archive" "$key" ajo-ops@host admin
[ "$deploy_status" -eq 0 ] || fail 'cleanup changed a confirmed host result'
grep -Fq 'could not remove temporary archive' "$test_root/err" || fail 'cleanup failure was silent'
AJO_FAKE_DEPLOY=42 export AJO_FAKE_DEPLOY
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_DEPLOY AJO_FAKE_CLEANUP
[ "$deploy_status" -eq 42 ] || fail 'cleanup failure masked the host failure'
ok 'cleanup errors are visible and do not replace the host exit status'

for failure in hostkey key network; do
	AJO_FAKE_CONNECT=$failure export AJO_FAKE_CONNECT
	run_deploy "$archive" "$key" ajo-ops@host admin
	unset AJO_FAKE_CONNECT
	[ "$deploy_status" -ne 0 ] || fail 'unreachable host reported success'
	[ "$(cat "$calls")" = true ] || fail 'unreachable host caused more remote work'
	grep -Fq 'cannot reach' "$test_root/err" || fail 'SSH failure was misclassified'
	case $failure in
		hostkey) grep -Fq 'host key is not trusted' "$test_root/err" || fail 'missing host trust explanation' ;;
		key) grep -Fq 'the key does not open' "$test_root/err" || fail 'missing rejected identity explanation' ;;
	esac
done
ok 'reachability and identity failures stop before dependency checks or copying'

for failure in podman helper floor; do
	case $failure in
		podman) AJO_FAKE_PODMAN=1 export AJO_FAKE_PODMAN ;;
		helper) AJO_FAKE_HELPER=1 export AJO_FAKE_HELPER ;;
		floor) AJO_FAKE_FLOOR=1 export AJO_FAKE_FLOOR ;;
	esac
	run_deploy "$archive" "$key" ajo-ops@host admin
	unset AJO_FAKE_PODMAN AJO_FAKE_HELPER AJO_FAKE_FLOOR
	[ "$deploy_status" -ne 0 ] || fail "host $failure refusal reported success"
	if grep -Eq '^scp |^rm |/app-deploy ssh ' "$calls"; then fail "host $failure refusal copied or mutated state"; fi
done
ok 'missing host prerequisites and storage refusal stop before transfer'

AJO_FAKE_PODMAN=255 export AJO_FAKE_PODMAN
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_PODMAN
[ "$deploy_status" -ne 0 ] || fail 'lost SSH connection reported success'
grep -Fq 'SSH connection to' "$test_root/err" || fail 'post-connect transport error was called a missing dependency'
if grep -Fq 'has no podman' "$test_root/err"; then fail 'connection loss was reported as missing podman'; fi
if grep -Eq '^scp |^rm ' "$calls"; then fail 'connection loss caused transfer or cleanup'; fi
ok 'connection loss during capability checks is not mistaken for a missing dependency'

for bad_name in '' Admin admin_app -admin admin- a.b abcdefghijklmnopqrstuvwxyz1234567; do
	run_deploy "$archive" "$key" ajo-ops@host "$bad_name"
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'invalid App name reached SSH'
done
for bad_target in host @host user@ user@@host user@-host -user@host 'user@host;id' 'user@host:2222' 'user@host path'; do
	run_deploy "$archive" "$key" "$bad_target" admin
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'invalid SSH target reached SSH'
done
ok 'App and explicit user@host grammar are validated before any network call'

run_deploy "$archive" "$key" ajo-ops@host admin --ops-please
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'unknown flag reached SSH'
grep -Fq 'unknown argument' "$test_root/err" || fail 'unknown argument was not named'
run_deploy "$archive" "$key" ajo-ops@host admin 9090
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'caller-selected port reached SSH'
grep -Fq 'port comes from the host registry' "$test_root/err" || fail 'port refusal lost its explanation'
run_deploy "$archive" "$key" ajo-ops@host admin --ops --ops
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'duplicate ops flag reached SSH'
run_deploy "$archive" "$key" ajo-ops@host blog --env staging --env preview
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'duplicate environment reached SSH'
run_deploy "$archive" "$key" ajo-ops@host blog --env
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'missing environment reached SSH'
for bad_environment in '' Staging _stage -stage stage- a.b abcdefghijklmnopqrstuvwxyz1234567; do
	run_deploy "$archive" "$key" ajo-ops@host blog --env "$bad_environment"
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'invalid environment reached SSH'
done
run_deploy "$archive" "$key" ajo-ops@host blog --env staging --ops
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'environment carried the ops capability'
grep -Fq 'never carries --ops' "$test_root/err" || fail 'ops/environment refusal lost its explanation'
ok 'only one ops or environment option is accepted and caller ports are refused'

for missing in archive key; do
	if [ "$missing" = archive ]; then run_deploy "$test_root/missing" "$key" ajo-ops@host admin
	else run_deploy "$archive" "$test_root/missing" ajo-ops@host admin; fi
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'missing input reached SSH'
done
ln -s "$archive" "$test_root/archive-link"
ln -s "$key" "$test_root/key-link"
run_deploy "$test_root/archive-link" "$key" ajo-ops@host admin
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'symlink archive reached SSH'
run_deploy "$archive" "$test_root/key-link" ajo-ops@host admin
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'symlink key reached SSH'
run_deploy "$archive" "$key" ajo-ops@host
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'missing argument reached SSH'
ok 'missing, symlinked and incomplete local inputs cannot reach SSH'

printf 'oci\n' > "$test_root/-local:archive.oci"
printf 'key\n' > "$test_root/key with spaces"
(
	cd "$test_root"
	run_deploy '-local:archive.oci' "$test_root/key with spaces" ajo-ops@host admin
	[ "$deploy_status" -eq 0 ] || fail 'safe relative path or spaced key was not preserved'
	grep -Fq 'scp ./-local:archive.oci ajo-ops@host:/tmp/ajo-ssh-deploy-' "$calls" || fail 'relative archive could be interpreted as an scp option or host'
	cleaned
)
ok 'relative archive and key paths retain local argument boundaries'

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
# ask for. The host deployment helper cannot edit nginx -- the vhost is rendered into the image at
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

# The upload child is scoped to the admin and owns an explicit handler; nginx
# does not inherit proxy_pass into a nested location. Other settings stay on
# the parent proxy, including response buffering off for SSE.
upload_policy=$guest_dir/admin-uploads.conf
[ -f "$upload_policy" ] && [ ! -L "$upload_policy" ] ||
	fail 'admin upload policy source is unavailable'
awk -v upstream="http://127.0.0.1:$deploy_port;" '
	/^[[:space:]]*#/ { next }
	$1 == "location" && $2 == "/api/uploads" && $3 == "{" { location++; next }
	$1 == "proxy_pass" && $2 == upstream && NF == 2 { proxy++; next }
	$1 == "client_max_body_size" && $2 == "512k;" && NF == 2 { size++; next }
	$1 == "proxy_request_buffering" && $2 == "off;" && NF == 2 { buffering++; next }
	$1 == "}" && NF == 1 { end++; next }
	NF { invalid = 1 }
	END { exit location == 1 && proxy == 1 && size == 1 && buffering == 1 && end == 1 && !invalid ? 0 : 1 }
' "$upload_policy" || fail 'admin upload location differs from the measured chunk/streaming contract'
! grep -Eq 'ajo-admin-uploads[.]conf|client_max_body_size|proxy_request_buffering' "$guest_dir/app-vhost.sh" ||
	fail 'ordinary App HTTP inherited an admin-only request policy'
ok 'admin upload requests stream in one bounded child location; ordinary App HTTP is unchanged'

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

# Operations mounts remain a capability restricted to the launcher --ops branch.
launcher_ops_mounts=$(grep -c 'src=/var/lib/ajo-ops/requests' "$launcher_source")
[ "$launcher_ops_mounts" -eq 1 ] || fail 'the launcher does not confine the ops FIFO to one assignment'
# Static source expressions must remain literal.
# shellcheck disable=SC2016
launcher_ops=$(sed -n '/^if \[ "\$ops" = true \]; then$/,/^elif \[ "\$bkp" = true \]; then$/p' "$launcher_source")
for mount in \
	'src=/var/lib/ajo-ops/requests,dst=/ajo/ops/requests ' \
	'src=/var/lib/ajo-logs,dst=/ajo/logs,ro=true ' \
	'src=/var/lib/ajo-ops/deploy/results,dst=/ajo/ops/deploy,ro=true ' \
	'src=/var/lib/ajo-ops/domains/results,dst=/ajo/ops/domains,ro=true '
do
	printf '%s\n' "$launcher_ops" | grep -Fq "$mount" || fail "the launcher --ops branch lost capability mount: $mount"
	[ "$(grep -Fc "${mount%%,*}," "$launcher_source")" -eq 1 ] || fail 'a capability mount escaped its --ops assignment'
done
grep -Fxq 'ops_mount=' "$launcher_source" || fail 'ordinary Apps receive operations mounts by default'
[ "$(grep -c '^[[:space:]]*ops_mount=' "$launcher_source")" -eq 2 ] || fail 'operations mounts are assigned outside the explicit capability branch'
ok 'only the ops capability receives a writable FIFO and read-only logs and receipts'

printf '[ajo] deploy contract passed: %s cases\n' "$passed"
