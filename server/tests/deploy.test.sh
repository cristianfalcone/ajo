#!/bin/sh
# SSH transport contracts use fake commands; app-deploy.test.sh owns
# replacement and backup-guest.test.sh the launch posture.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/packages/ajo-kit-server/deploy.sh
admin_containerfile=$root/.oci/admin/Containerfile
for file in "$subject" "$admin_containerfile"; do
	[ -f "$file" ] && [ ! -L "$file" ] || fail "source is missing or unsafe: $file"
done
for required_command in awk cmp grep mktemp od printf rm sed sh tr; do
	command -v "$required_command" >/dev/null 2>&1 || fail "required command not found: $required_command"
done

fake_bin=$work/bin
calls=$work/calls
options=$work/options
mkdir -p "$fake_bin"
archive=$work/app.oci
key=$work/id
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
	sh "$subject" "$@" > "$work/out" 2> "$work/err"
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
grep -Fq 'app-deploy: succeeded ready v100' "$work/out" || fail 'transport swallowed the host outcome'
ok 'one random transfer and one host helper call preserve the host outcome'

expected=$work/expected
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
grep -Fq 'could not remove temporary archive' "$work/err" || fail 'cleanup failure was silent'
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
	grep -Fq 'cannot reach' "$work/err" || fail 'SSH failure was misclassified'
	case $failure in
		hostkey) grep -Fq 'host key is not trusted' "$work/err" || fail 'missing host trust explanation' ;;
		key) grep -Fq 'the key does not open' "$work/err" || fail 'missing rejected identity explanation' ;;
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
grep -Fq 'SSH connection to' "$work/err" || fail 'post-connect transport error was called a missing dependency'
if grep -Fq 'has no podman' "$work/err"; then fail 'connection loss was reported as missing podman'; fi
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
grep -Fq 'unknown argument' "$work/err" || fail 'unknown argument was not named'
run_deploy "$archive" "$key" ajo-ops@host admin 9090
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'caller-selected port reached SSH'
grep -Fq 'port comes from the host registry' "$work/err" || fail 'port refusal lost its explanation'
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
grep -Fq 'never carries --ops' "$work/err" || fail 'ops/environment refusal lost its explanation'
ok 'only one ops or environment option is accepted and caller ports are refused'

for missing in archive key; do
	if [ "$missing" = archive ]; then run_deploy "$work/missing" "$key" ajo-ops@host admin
	else run_deploy "$archive" "$work/missing" ajo-ops@host admin; fi
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'missing input reached SSH'
done
ln -s "$archive" "$work/archive-link"
ln -s "$key" "$work/key-link"
run_deploy "$work/archive-link" "$key" ajo-ops@host admin
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'symlink archive reached SSH'
run_deploy "$archive" "$work/key-link" ajo-ops@host admin
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'symlink key reached SSH'
run_deploy "$archive" "$key" ajo-ops@host
[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'missing argument reached SSH'
ok 'missing, symlinked and incomplete local inputs cannot reach SSH'

printf 'oci\n' > "$work/-local:archive.oci"
printf 'key\n' > "$work/key with spaces"
(
	cd "$work"
	run_deploy '-local:archive.oci' "$work/key with spaces" ajo-ops@host admin
	[ "$deploy_status" -eq 0 ] || fail 'safe relative path or spaced key was not preserved'
	grep -Fq 'scp ./-local:archive.oci ajo-ops@host:/tmp/ajo-ssh-deploy-' "$calls" || fail 'relative archive could be interpreted as an scp option or host'
	cleaned
)
ok 'relative archive and key paths retain local argument boundaries'

# The read grant lands on the App's GID -- and a scratch image has no
# /etc/passwd, so `USER 1000` alone runs the process with gid 0, outside the
# group the directory grants (measured, podman 5.8: gid 1000 reads conmon's
# 0640 file, gid 0 cannot; live 2026-08-10 as the Logs tab's "no log file").
# The base image every tenant inherits from must pin BOTH halves.
grep -Fqx 'USER 1000:1000' "$root/.oci/base/Containerfile" ||
	fail 'the base image does not pin USER 1000:1000, so the log grant misses its gid'
ok 'the base image runs tenants as 1000:1000 so the log grant lands'

admin_production_envs=$(awk '$0 == "ENV NODE_ENV=production" { count++ } END { print count + 0 }' \
	"$admin_containerfile") || fail 'cannot inspect the admin OCI Containerfile'
[ "$admin_production_envs" -eq 1 ] ||
	fail "the admin OCI Containerfile must contain exactly one literal ENV NODE_ENV=production, found $admin_production_envs"
ok 'the admin OCI image explicitly selects the engine production mode'

printf '[ajo] deploy contract passed: %s cases\n' "$passed"
