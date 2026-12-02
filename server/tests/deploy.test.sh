#!/bin/sh
# SSH transport contracts use fake commands; app-deploy.test.sh owns
# replacement and backup-guest.test.sh the launch posture.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/../packages/ajo-kit-server/deploy.sh
[ -f "$subject" ] && [ ! -L "$subject" ] || fail "source is missing or unsafe: $subject"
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
while [ "$1" = -o ] || [ "$1" = -F ]; do shift 2; done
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
[ "$(wc -l < "$calls")" -eq 4 ] || fail 'transport issued unexpected remote work'
grep -Fq 'app-deploy: succeeded ready v100' "$work/out" || fail 'transport swallowed the host outcome'
ok 'one random transfer and one host helper call preserve the host outcome'

expected=$work/expected
cat > "$expected" <<EXPECTED
doas /usr/local/libexec/ajo/app-boundary floor deploy
scp $archive ajo-ops@host:/tmp/ajo-ssh-deploy-$first_id.oci
/usr/local/libexec/ajo/app-deploy ssh '$first_id' 'admin'
rm -f -- '/tmp/ajo-ssh-deploy-$first_id.oci'
EXPECTED
cmp "$calls" "$expected" || fail 'the storage floor was not checked before copying'
ok 'one storage floor probe precedes every transfer'
if grep -E 'StrictHostKeyChecking|UserKnownHostsFile|IdentitiesOnly| -F |ssh .* -p |scp .* -P ' "$options"; then fail 'transport overrode SSH trust or configured ports'; fi
[ "$(grep -c -- '-o BatchMode=yes -o ConnectTimeout=15' "$options")" -eq 4 ] || fail 'transport omitted bounded noninteractive SSH options'
ok 'SSH keeps configured trust and uses bounded noninteractive connections'

run_deploy "$archive" "$key" ajo-ops@host admin --ops
[ "$deploy_status" -eq 0 ] || fail 'ops transport failed'
next_id=$(identity)
[ "$next_id" != "$first_id" ] || fail 'separate deployments reused the transfer identity'
grep -Fqx "/usr/local/libexec/ajo/app-deploy ssh '$next_id' 'admin' --ops" "$calls" || fail 'ops capability was not passed exactly once'
cleaned
ok 'operator capability is explicit and each deployment gets a distinct identity'

run_deploy "$archive" "$key" ajo-ops@host staging.blog
[ "$deploy_status" -eq 0 ] || fail 'environment transport failed'
next_id=$(identity)
grep -Fqx "/usr/local/libexec/ajo/app-deploy ssh '$next_id' 'staging.blog'" "$calls" || fail 'environment unit did not reach the helper unchanged'
cleaned
ok 'an environment is the dotted unit the host validates'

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

for failure in failed short; do
	AJO_FAKE_RANDOM=$failure export AJO_FAKE_RANDOM
	run_deploy "$archive" "$key" ajo-ops@host admin
	unset AJO_FAKE_RANDOM
	[ "$deploy_status" -ne 0 ] || fail 'invalid randomness produced a deployment identity'
	if grep -Eq '^scp |^rm |/app-deploy ssh ' "$calls"; then fail 'invalid randomness reached transfer or mutation'; fi
done
ok 'failed and short random output cannot name a transfer'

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

for failure in 1 255; do
	AJO_FAKE_FLOOR=$failure export AJO_FAKE_FLOOR
	run_deploy "$archive" "$key" ajo-ops@host admin
	unset AJO_FAKE_FLOOR
	[ "$deploy_status" -ne 0 ] || fail "floor or SSH failure $failure reported success"
	[ "$(cat "$calls")" = 'doas /usr/local/libexec/ajo/app-boundary floor deploy' ] ||
		fail "floor or SSH failure $failure copied or mutated state"
	grep -Fq 'refused the deploy' "$work/err" || fail 'floor or SSH failure was not reported'
done
ok 'a storage refusal or SSH failure stops before transfer'

for bad_unit in '' Admin admin_app -admin "admin'x" 'admin;id' 'admin x'; do
	run_deploy "$archive" "$key" ajo-ops@host "$bad_unit"
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'unsafe unit reached SSH'
done
for bad_target in -user@host -oProxyCommand=id; do
	run_deploy "$archive" "$key" "$bad_target" admin
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail 'option-shaped SSH target reached SSH'
done
ok 'unsafe units and option-shaped targets are refused before any network call'

for extra in --ops-please 9090 '--ops --ops' '--env staging' --port --known-hosts '--port 22 --port 22'; do
	# shellcheck disable=SC2086 # split the extra arguments on purpose
	run_deploy "$archive" "$key" ajo-ops@host blog $extra
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail "extra arguments reached SSH: $extra"
	grep -Fq 'usage: deploy.sh' "$work/err" || fail "extra arguments were not refused with the usage: $extra"
done
ok 'only one of each optional --ops, --known-hosts and --port follows the unit'

known=$work/known_hosts
printf '[127.0.0.1]:2222 ssh-ed25519 AAAA\n' > "$known"
run_deploy "$archive" "$key" ajo-ops@127.0.0.1 blog --known-hosts "$known" --port 2222
[ "$deploy_status" -eq 0 ] || fail 'transport with a host key file and port failed'
pinned="-o BatchMode=yes -o ConnectTimeout=15 -F none -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$known -o GlobalKnownHostsFile=/dev/null -o Port=2222 "
[ "$(grep -c -- "^ssh -i $key $pinned" "$options")" -eq 3 ] && [ "$(grep -c -- "^scp -i $key $pinned" "$options")" -eq 1 ] ||
	fail 'ssh and scp did not trust only the host key file and the given key on the given port'
cleaned
ok 'a host key file and the given key are the only trust, no SSH configuration is read, and the port reaches ssh and scp'

for bad in "--known-hosts known_hosts" "--known-hosts $work/missing" "--port 0" "--port 022" "--port 65536" "--port 22x" "--port -1"; do
	# shellcheck disable=SC2086 # split the option and its value on purpose
	run_deploy "$archive" "$key" ajo-ops@127.0.0.1 blog $bad
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail "unsafe option reached SSH: $bad"
done
printf 'x\n' > "$work/known hosts"
ln -s "$known" "$work/known-link"
for bad in "$work/known hosts" "$work/known-link" "$work/known*"; do
	run_deploy "$archive" "$key" ajo-ops@127.0.0.1 blog --known-hosts "$bad"
	[ "$deploy_status" -ne 0 ] && [ ! -s "$calls" ] || fail "unsafe host key file reached SSH: $bad"
done
ok 'relative, missing, linked or unsplittable host key files and invalid ports are refused before SSH'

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

printf '[ajo] deploy contract passed: %s cases\n' "$passed"
