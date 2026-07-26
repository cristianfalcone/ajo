#!/bin/sh
# Contract suite for deploy v0. Runs against fake ssh and scp, so it touches no
# host and starts nothing.
#
# What it holds the script to is what a deploy can get wrong quietly: publishing
# an App on every interface, replacing a running App by accident, and reporting
# success because a container started rather than because it answered.
set -eu

export LC_ALL=C

case $0 in
	*/*) test_parent=${0%/*} ;;
	*) test_parent=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_parent" && pwd -P) ||
	{ printf '[ajo] [error] deploy test: cannot resolve test directory\n' >&2; exit 1; }
subject=$test_dir/../deploy/deploy.sh

fail() {
	printf '[ajo] [error] deploy test: %s\n' "$*" >&2
	exit 1
}

[ -f "$subject" ] && [ ! -L "$subject" ] || fail 'deploy/deploy.sh is missing or unsafe'
for required_command in awk grep mktemp printf rm sh; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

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
	*'podman container exists'*)
		[ "${AJO_FAKE_NAME_TAKEN:-0}" = 1 ] && exit 0
		exit 1 ;;
	*'podman load'*)
		printf 'Loaded image: localhost/ajo-server-admin:0\n'; exit 0 ;;
	*'podman run'*)
		[ "${AJO_FAKE_RUN_FAILS:-0}" = 1 ] && exit 1
		exit 0 ;;
	*wget*)
		[ "${AJO_FAKE_NEVER_ANSWERS:-0}" = 1 ] && exit 1
		exit 0 ;;
	*) exit 0 ;;
esac
FAKE
chmod 0755 "$fake_bin/ssh"
# The body of a script being written out, not an expansion here.
# shellcheck disable=SC2016
printf '#!/bin/sh\nprintf "scp %%s\\n" "$*" >> "$AJO_FAKE_CALLS"\nexit 0\n' > "$fake_bin/scp"
chmod 0755 "$fake_bin/scp"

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

# The one that would be invisible in production and catastrophic on a Droplet: a
# bare -p binds every interface, and the host runs no ingress in front of it.
grep -Fq -- '-p 127.0.0.1:8080:8080' "$calls" ||
	fail 'deploy did not publish on loopback only'
grep -Eq -- '-p [0-9]+:[0-9]+' "$calls" &&
	fail 'deploy published a port on every interface'
ok 'deploy publishes on loopback, never on every interface'

for hardening in '--cap-drop=ALL' '--security-opt=no-new-privileges' '--read-only' 'ro=true'; do
	grep -Fq -- "$hardening" "$calls" ||
		fail "deploy dropped the hardening flag: $hardening"
done
ok 'deploy keeps every hardening flag the App is documented to run with'

grep -Fq 'podman load' "$calls" || fail 'deploy did not sideload the image'
grep -Fq 'podman pull' "$calls" && fail 'deploy pulled from a registry'
ok 'deploy sideloads and never pulls'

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

AJO_FAKE_NAME_TAKEN=1 export AJO_FAKE_NAME_TAKEN
run_deploy "$archive" "$key" ajo-ops@host admin
unset AJO_FAKE_NAME_TAKEN
[ "$deploy_status" -ne 0 ] || fail 'deploy replaced a running App'
grep -Fq 'already on this host' "$test_root/err" ||
	fail 'deploy did not refuse the taken name'
grep -Fq 'podman run' "$calls" && fail 'deploy started a second App under a taken name'
ok 'deploy refuses to replace a running App rather than doing it unsafely'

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

for bad_port in 80 443 0 99999 http; do
	run_deploy "$archive" "$key" ajo-ops@host admin "$bad_port"
	[ "$deploy_status" -ne 0 ] ||
		fail "deploy accepted a port it cannot bind unprivileged: $bad_port"
done
ok 'deploy refuses a privileged or malformed port'

printf '[ajo] deploy contract passed: %s cases\n' "$passed"
