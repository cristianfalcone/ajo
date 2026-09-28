#!/bin/sh
# The real private-file functions, sourced as the lifecycle programs source
# them, with a local Podman/uid boundary. The VM smoke owns real rootless UID
# mapping and the App's exact runtime environment values.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest/app-env.sh
job=
teardown() {
	[ -n "$job" ] || return 0
	/bin/busybox kill -KILL "-$job" 2>/dev/null || true
	wait "$job" 2>/dev/null || true
}
real_path=$PATH
AJO_REAL_STAT=$(command -v stat)
AJO_REAL_JQ=$(command -v jq)
export AJO_REAL_STAT AJO_REAL_JQ
ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NOW=1789387200
export ID NOW
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_ENV_WORLD
verb=${0##*/}
# A sentinel can never travel through a subprocess argument or diagnostic.
case "$*" in *fixture-value-*) exit 97 ;; esac
case $verb in
	id) printf '1000\n' ;;
	date) printf '%s\n' "$NOW" ;;
	stat)
		case $2 in
			%u:%g:%a:%h) printf '1000:1000:%s\n' "$("$AJO_REAL_STAT" -c %a:%h "$3")" ;;
			%u:%g:%a) printf '1000:1000:%s\n' "$("$AJO_REAL_STAT" -c %a "$3")" ;;
			*) exec "$AJO_REAL_STAT" "$@" ;;
		esac
		;;
	jq) exec "$AJO_REAL_JQ" "$@" ;;
	sync)
		[ "$1" = -f ] || exit 97
		if [ "$2" = "$world/var/lib/ajo-env" ] && [ -e "$world/fail-env-sync" ]; then exit 1; fi
		;;
	podman)
		[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$world/var/lib/ajo-ops/deploy/lock" ] || exit 97
		case $1 in
			unshare) shift; exec "$@" ;;
			container)
				[ "$2" = exists ] || exit 97
				[ -f "$world/container" ]
				;;
			inspect) [ ! -f "$world/label" ] || cat "$world/label" ;;
			*) exit 97 ;;
		esac
		;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"
new_case() {
	world=$work/$1
	mkdir -p "$world/bin" "$world/lib" "$world/var/lib/ajo-ops/deploy/journals" "$world/var/lib/ajo-ops/deploy/env" \
		"$world/var/lib/ajo-env" "$world/var/lib/ajo-ops/config/private" \
		"$world/var/lib/ajo-ops/config/requests" "$world/var/lib/ajo-ops/config/views"
	for command in id date stat sync jq podman; do ln -s "$work/mock" "$world/bin/$command"; done
	sed -e "s|/var/lib/ajo-|$world/var/lib/ajo-|g" "$subject" > "$world/lib/app-env"
	cp "$root/src/guest/lib.sh" "$world/lib/lib.sh"
	# One call per process, as each lifecycle program makes them.
	cat > "$world/helper" <<'HELPER'
. "$AJO_ENV_WORLD/lib/lib.sh"
. "$AJO_ENV_WORLD/lib/app-env"
env_open || exit 1
verb=$1
shift
"env_$verb" "$@"
HELPER
	AJO_ENV_WORLD=$world
	export AJO_ENV_WORLD
	env=$world/var/lib/ajo-env/demo.env
	metadata=$world/var/lib/ajo-ops/config/private/demo.json
	view=$world/var/lib/ajo-ops/config/views/demo.json
	request=$world/var/lib/ajo-ops/config/requests/$ID.json
	staged=$world/var/lib/ajo-ops/deploy/env/$ID
	printf '# exact prior bytes\nAPP_URL=https://demo.example\n%s=fixture-value-%032d\nKEEP=before=literal\nREMOVE=obsolete\n' \
		APP_SECRET 0 > "$env"
	# The origin manifest app-domain keeps for the App: its generated address
	# and a verified alias that the fixture's APP_URL names.
	origins=$world/var/lib/ajo-origins/demo/origins.json
	mkdir -p "${origins%/*}"
	printf '{"schema":"ajo.origins/v1","origins":["https://demo.panel.test","https://demo.example"]}\n' > "$origins"
	cp "$env" "$world/original.env"
	exec 9> "$world/var/lib/ajo-ops/deploy/lock"
	flock 9
}
invoke() {
	status=0
	PATH=$world/bin:$real_path sh "$world/helper" "$@" > "$world/out" 2> "$world/err" || status=$?
	if grep -q 'fixture-value-' "$world/out" "$world/err"; then fail 'private value escaped diagnostics'; fi
}
success() { [ "$status" -eq 0 ] || fail "$1"; }
failure() { [ "$status" -ne 0 ] || fail "$1"; }
# request [<revision>]: the request for the changes, made from the recorded
# revision unless one is given.
request() {
	if [ "$#" -eq 0 ]; then request_revision=$(jq -r .revision "$metadata"); else request_revision=$1; fi
	jq -n --arg id "$ID" --argjson deadline "$((NOW + 120))" --arg revision "$request_revision" --slurpfile changes "$world/changes.json" \
		'{schema:"ajo.env.request/v1",id:$id,target:"demo",actor:"fixture-owner",revision:$revision,
		deadline:$deadline,set:$changes[0].set,remove:$changes[0].remove}' > "$world/request-source.json"
	jq -a -c . "$world/request-source.json" > "$request"
}
changes() {
	jq -n '{set:[{name:"API_KEY",value:("fixture-value-" + "single line \t $ = # quotes \" café 😀  ")},
		{name:"APP_SECRET",value:("fixture-value-" + ("x" * 32))}],remove:["REMOVE"]}' > "$world/changes.json"
}
rewrite() {
	jq -a -c "$1" "$request" > "$world/rewritten.json"
	mv "$world/rewritten.json" "$request"
}

new_case literal
invoke project demo
success 'initial private view failed'
# No container runs another revision of a name nobody deployed.
jq -e '.applied == true and (.names | index("APP_URL")) != null' "$view" >/dev/null ||
	fail 'the file of a name with no container was not shown as applied'
changes; request
invoke prepare "$ID" demo config
success 'literal request rejected'
cmp -s "$env" "$world/original.env" || fail 'prepare modified environment'
invoke install "$ID" demo config
success 'candidate install failed'
jq -jr '.set[] | .name + "=" + .value + "\n"' "$world/changes.json" > "$world/expected-set.env"
# Compare actual lines through JSON, so diagnostics never show a differing value.
jq -Rs 'split("\n") | map(select(length > 0))' "$env" > "$world/actual.json"
jq -e --slurpfile lines "$world/actual.json" 'all(.set[]; (.name + "=" + .value) as $line | ($lines[0] | index($line)) != null)' "$world/changes.json" >/dev/null || fail 'literal values changed'
grep -Fxq 'APP_URL=https://demo.example' "$env" || fail 'APP_URL changed'
! grep -q '^REMOVE=' "$env" || fail 'remove was ignored'
invoke revision demo
success 'installed revision unreadable'
cp "$world/out" "$world/label"
invoke verify "$ID" demo
success 'candidate revision did not match'
invoke applied "$ID" demo
success 'verified candidate could not commit applied snapshot'
invoke project demo
success 'applied private view failed'
jq -e '.applied == true and (keys == ["applied","generated","names","present","revision","schema","target"])' "$view" >/dev/null || fail 'view exposes values or hashes'
! grep -q 'fixture-value-' "$view" || fail 'view disclosed value'
invoke restore "$ID" demo
success 'restore failed'
cmp -s "$env" "$world/original.env" || fail 'restore did not preserve exact previous bytes'
invoke restored "$ID" demo
failure 'candidate label accepted as restored configuration'
invoke revision demo; cp "$world/out" "$world/label"
invoke restored "$ID" demo
success 'restored file and label mismatch'
invoke restore "$ID" demo
success 'second recovery consumed its before snapshot'
cmp -s "$env" "$world/original.env" || fail 'repeat recovery changed before bytes'

# Validate the whole request before changing even one environment entry.
for change in \
	'.revision = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' \
	'.deadline = 1789387199' \
	'.deadline = 1789387321' \
	'.set += [.set[0]]' \
	'.remove += ["API_KEY"]' \
	'.set[0].value = ""' \
	'.set[0].value = "one\ntwo"' \
	'.set[0].value = "one\rtwo"' \
	'.set[0].value = "one\u0000two"' \
	'.set[0].name = "APP_URL"' \
	'.remove = ["APP_URL"]' \
	'.set[0].name = "NODE_ENV"' \
	'.set[0].name = "HOST"' \
	'.set[0].name = "PORT"' \
	'.set[0].name = "TRUST_PROXY"' \
	'.set[0].name = "DATABASE_PATH"' \
	'.set[0].name = "AJO_PRIVATE"' \
	'.set[0].name = "lowercase"' \
	'.set[0].name = "APP_URL=changed\nINJECT"' \
	'.set[0].unexpected = true' \
	'.unexpected = true' \
	'.set[1].value = "short"' \
	'.set[1].value = (" " * 64)' \
	'.set = [range(0;65) | {name:("KEY" + tostring),value:"x"}]' \
	'.set[0].value = ("x" * 65536)'
do
	new_case "reject-$(printf '%s' "$change" | cksum | cut -d ' ' -f 1)"
	invoke project demo; success 'fixture revision unavailable'
	changes; request; rewrite "$change"
	invoke prepare "$ID" demo config
	failure 'invalid request accepted'
	cmp -s "$env" "$world/original.env" || fail 'invalid request changed env'
	invoke discard "$ID" demo
	success 'refused payload cleanup failed'
	[ ! -e "$request" ] && [ ! -e "$staged" ] || fail 'refused private bytes retained'
done

# Every consumer is bound to the one canonical JSON document admitted above.
for shape in protected-url stale-revision short-app-secret; do
	new_case "multiple-$shape"
	invoke project demo; success 'multiple-document setup failed'; changes; request
	cp "$request" "$world/valid.json"
	case $shape in
		protected-url) jq -a -c '.deadline = "" | .set = [{name:"APP_URL",value:"https://other.invalid"}] | .remove = []' "$world/valid.json" > "$world/first.json" ;;
		stale-revision) jq -a -c '.deadline = "" | .revision = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" | .set = [{name:"KEEP",value:"stale-request"}] | .remove = []' "$world/valid.json" > "$world/first.json" ;;
		short-app-secret) jq -a -c '.deadline = "" | .set = [{name:"APP_SECRET",value:"short"}] | .remove = []' "$world/valid.json" > "$world/first.json" ;;
	esac
	cat "$world/first.json" "$world/valid.json" > "$request"
	invoke prepare "$ID" demo config
	failure 'multiple JSON documents were accepted'
	cmp -s "$env" "$world/original.env" || fail 'rejected stream changed effective env'
done

for shape in symlink hardlink public fifo invalid-utf8 duplicate-json noncanonical extra-payload; do
	new_case "$shape"
	invoke project demo; changes; request
	case $shape in
		symlink) mv "$request" "$world/link-target"; ln -s "$world/link-target" "$request" ;;
		hardlink) ln "$request" "$world/link-target" ;;
		public) chmod 0644 "$request" ;;
		fifo) rm "$request"; mkfifo "$request" ;;
		invalid-utf8) printf '\377' >> "$request" ;;
		duplicate-json) sed 's/"actor":"fixture-owner"/"actor":"fixture-owner","actor":"fixture-owner"/' "$request" > "$world/duplicate"; mv "$world/duplicate" "$request" ;;
		noncanonical) printf ' ' >> "$request" ;;
		extra-payload) for extra in 1 2 3 4; do cp "$request" "${request%/*}/$extra.json"; done ;;
	esac
	invoke prepare "$ID" demo config
	failure 'unsafe request file accepted'
	cmp -s "$env" "$world/original.env" || fail 'unsafe file changed env'
done

for shape in bare duplicate invalid-utf8 cr public hardlink symlink too-large; do
	new_case "env-$shape"
	case $shape in
		bare) printf 'AMBIENT\n' >> "$env" ;;
		duplicate) printf 'KEEP=duplicate\n' >> "$env" ;;
		invalid-utf8) printf 'BAD=\377\n' >> "$env" ;;
		cr) printf 'BAD=one\rtwo\n' >> "$env" ;;
		public) chmod 0644 "$env" ;;
		hardlink) ln "$env" "$world/env-link" ;;
		symlink) mv "$env" "$world/env-link"; ln -s "$world/env-link" "$env" ;;
		too-large) head -c 65537 /dev/zero > "$env" ;;
	esac
	invoke prepare "$ID" demo deploy
	failure 'unsafe current env accepted'
done

new_case absent
rm "$env"
invoke prepare "$ID" demo deploy
success 'absent deployment configuration rejected'
[ ! -e "$env" ] || fail 'preparing a first deployment wrote the file'
invoke check "$ID" demo deploy
success 'absent candidate failed the precheck'
invoke install "$ID" demo deploy
success 'absent candidate install failed'
grep -Eqx 'APP_SECRET=[0-9a-f]{64}' "$env" && [ "$(wc -l < "$env")" = 1 ] ||
	fail 'a first deployment did not get exactly a generated APP_SECRET'
invoke restore "$ID" demo
success 'absent snapshot restore failed'
[ ! -e "$env" ] || fail 'absence was not restored'
invoke discard "$ID" demo
invoke project demo; changes; request
invoke prepare "$ID" demo config; success 'new configuration against absent env failed'
invoke install "$ID" demo config; success 'new configuration install failed'
[ -f "$env" ] || fail 'candidate file absent'
invoke restore "$ID" demo; success 'new configuration rollback failed'
[ ! -e "$env" ] || fail 'new configuration rollback did not restore absence'

# A deployment whose file has no APP_SECRET gets a random one in its candidate:
# prepare leaves the live file alone, install appends the line, the other
# bytes stay as they were, a rollback restores the file without it and the
# next deployment keeps it.
secret_case() {
	new_case "$1"
	sed '/^APP_SECRET=/d' "$env" > "$world/edited.env"
	cat "$world/edited.env" > "$env"
}
generated() {
	grep -Eqx 'APP_SECRET=[0-9a-f]{64}' "$1" && [ "$(grep -c '^APP_SECRET=' "$1")" = 1 ] ||
		fail "$2: the file does not hold one generated APP_SECRET"
	[ "$(stat -c %a "$1")" = 600 ] || fail "$2: the file is not mode 0600"
	secret=$(sed -n 's/^APP_SECRET=//p' "$1")
	! grep -Fq "$secret" "$world/out" "$world/err" || fail "$2: the generated value reached diagnostics"
}
secret_case secret
invoke project demo; invoke revision demo; cp "$world/out" "$world/label"; : > "$world/container"
cp "$world/out" "$world/before-label"
cp "$metadata" "$world/before-record"
invoke prepare "$ID" demo deploy
success 'a deployment without APP_SECRET was refused'
{ cmp -s "$env" "$world/edited.env" && cmp -s "$metadata" "$world/before-record"; } ||
	fail 'preparing a deployment changed the live file or its record'
generated "$staged/candidate.env" 'candidate'
head -n "$(wc -l < "$world/edited.env")" "$staged/candidate.env" | cmp -s - "$world/edited.env" || fail 'the other lines changed'
cmp -s "$staged/before.env" "$world/edited.env" || fail 'the rollback snapshot holds the generated secret'
invoke check "$ID" demo deploy; success 'the generated candidate failed the precheck'
invoke install "$ID" demo deploy; success 'the generated candidate failed to install'
generated "$env" 'deployment'
cmp -s "$env" "$staged/candidate.env" || fail 'install did not write the generated candidate'
cp "$env" "$world/generated.env"
invoke revision demo; success 'the generated revision is unreadable'
cmp -s "$world/out" "$world/before-label" && fail 'the generated secret kept the previous revision'
cp "$world/out" "$world/label"
invoke verify "$ID" demo; success 'the generated candidate did not verify'
invoke restore "$ID" demo; success 'the generated candidate did not roll back'
cmp -s "$env" "$world/edited.env" || fail 'rollback kept the generated secret'
cp "$world/before-label" "$world/label"
invoke restored "$ID" demo; success 'the restored file does not match the previous label'
invoke discard "$ID" demo; success 'generated snapshot cleanup failed'
invoke prepare "$ID" demo deploy; success 'the repeated deployment was refused'
invoke install "$ID" demo deploy; success 'the repeated candidate failed to install'
generated "$env" 'repeated deployment'
cp "$env" "$world/generated.env"
invoke revision demo; cp "$world/out" "$world/label"
invoke verify "$ID" demo; success 'the repeated candidate did not verify'
invoke applied "$ID" demo; success 'the repeated candidate was not applied'
invoke discard "$ID" demo; success 'applied snapshot cleanup failed'
invoke prepare "$ID" demo deploy; success 'a deployment with its generated secret was refused'
invoke install "$ID" demo deploy; success 'a deployment with its generated secret failed to install'
cmp -s "$env" "$world/generated.env" || fail 'a present APP_SECRET was replaced'
# A deployment that stops before replacement leaves the file and its record
# exactly as they were, whether it was present or absent.
secret_case secret-discard
invoke project demo; cp "$metadata" "$world/before-record"
invoke prepare "$ID" demo deploy; success 'a deployment without APP_SECRET was refused'
invoke discard "$ID" demo; success 'unreplaced snapshot cleanup failed'
{ cmp -s "$env" "$world/edited.env" && cmp -s "$metadata" "$world/before-record"; } ||
	fail 'a deployment stopped before replacement changed the file or its record'
rm "$env"
invoke prepare "$ID" demo deploy; success 'a first deployment was refused'
invoke discard "$ID" demo; success 'unreplaced first snapshot cleanup failed'
[ ! -e "$env" ] || fail 'a first deployment stopped before replacement left a file'
# A rollback that finds the file as prepare read it restores the applied pair,
# even when that file is an SSH edit the candidate extends.
secret_case secret-prior
invoke project demo; invoke revision demo; cp "$world/out" "$world/label"; : > "$world/container"
invoke prepare "$ID" demo deploy; success 'the first deployment was refused'
invoke install "$ID" demo deploy; success 'the first deployment failed to install'
invoke revision demo; cp "$world/out" "$world/label"
invoke verify "$ID" demo; success 'the first deployment did not verify'
invoke applied "$ID" demo; success 'the first deployment was not applied'
invoke discard "$ID" demo; success 'the first snapshot cleanup failed'
cp "$env" "$world/applied.env"
cat "$world/edited.env" > "$env"
printf 'SSH_EDIT=desired\n' >> "$env"
invoke prepare "$ID" demo deploy; success 'an SSH edit without APP_SECRET was refused'
cmp -s "$staged/before.env" "$world/applied.env" || fail 'the rollback snapshot is not the applied file'
invoke restore "$ID" demo; success 'an uninstalled candidate did not roll back'
cmp -s "$env" "$world/applied.env" || fail 'rollback did not restore the applied file'
secret_case secret-unterminated
printf 'LAST=line' >> "$env"
cp "$env" "$world/edited.env"
invoke prepare "$ID" demo deploy
success 'a file without a final newline was refused'
generated "$staged/candidate.env" 'unterminated file'
grep -Fxq 'LAST=line' "$staged/candidate.env" || fail 'the unterminated last line was joined'
secret_case secret-config
invoke project demo; changes; request
rewrite '.set = [.set[0]]'
invoke prepare "$ID" demo config; success 'a configuration without APP_SECRET was refused'
invoke install "$ID" demo config; success 'a configuration without APP_SECRET failed to install'
! grep -q '^APP_SECRET=' "$env" || fail 'a configuration generated APP_SECRET'
secret_case secret-unserved
printf 'APP_URL=https://other.example\n' > "$env"
cp "$env" "$world/edited.env"
invoke prepare "$ID" demo deploy
[ "$status" -eq 2 ] || fail 'an unserved APP_URL was not refused'
cmp -s "$env" "$world/edited.env" || fail 'a refused deployment wrote APP_SECRET'
secret_case secret-full
: > "$env"
for key in $(seq 64); do printf 'KEY%s=x\n' "$key" >> "$env"; done
cp "$env" "$world/edited.env"
invoke prepare "$ID" demo deploy
failure 'a sixty-fifth name was accepted'
cmp -s "$env" "$world/edited.env" || fail 'a full file gained APP_SECRET'

# An APP_URL is exactly one of the origins the host serves for the App;
# otherwise preparation answers 2, which deployment names app_url_not_served,
# before anything replaces the App. No APP_URL is served.
for url in https://demo.panel.test https://demo.panel.test/ https://other.example http://demo.example https://demo.example/path absent; do
	new_case "app-url-$(printf '%s' "$url" | cksum | cut -d ' ' -f 1)"
	sed '/^APP_URL=/d' "$env" > "$world/edited.env"
	[ "$url" = absent ] || printf 'APP_URL=%s\n' "$url" >> "$world/edited.env"
	cat "$world/edited.env" > "$env"
	invoke prepare "$ID" demo deploy
	case $url in
		https://demo.panel.test | absent) success "a served APP_URL was refused: $url" ;;
		*) [ "$status" -eq 2 ] || fail "an APP_URL outside the manifest was not refused as unserved: $url" ;;
	esac
done
new_case app-url-config
printf 'APP_URL=https://other.example\n' > "$env"
invoke project demo; changes; request
invoke prepare "$ID" demo config
[ "$status" -eq 2 ] || fail 'a configuration kept an APP_URL outside the manifest'
new_case app-url-manifest-missing
rm "$origins"
invoke prepare "$ID" demo deploy
[ "$status" -eq 1 ] || fail 'a missing manifest was reported as an unserved APP_URL'

new_case managed_without_snapshot
: > "$world/container"
invoke project demo; success 'managed ambiguity setup projection failed'
invoke revision demo; success 'managed ambiguity revision unavailable'; cp "$world/out" "$world/label"
cp "$world/label" "$world/managed-label"
printf 'SSH_EDIT=desired\n' >> "$env"
cp "$env" "$world/desired.env"
invoke prepare "$ID" demo deploy
failure 'labeled App without its applied snapshot was accepted'
cmp -s "$env" "$world/desired.env" || fail 'managed ambiguity rejection erased desired SSH edit'
cmp -s "$world/label" "$world/managed-label" || fail 'managed ambiguity rejection changed applied label'

# Every launch labels its container, so an unlabeled one never counts as
# matching any configuration.
new_case unlabeled
: > "$world/container"
invoke project demo; success 'unlabeled setup projection failed'
jq -e '.applied == false' "$view" >/dev/null || fail 'an unlabeled container appears to run the configuration'
invoke prepare "$ID" demo deploy
failure 'an unlabeled existing container was accepted'
cmp -s "$env" "$world/original.env" || fail 'unlabeled refusal changed the environment'

# A private record is exactly what env_state writes, in a private file. Any
# other one is corruption, never a fresh start.
for record in unreadable public '.revision = "short"' '.present = "true"' '. + {extra:true}'; do
	new_case "record-$(printf '%s' "$record" | cksum | cut -d ' ' -f 1)"
	invoke project demo; success 'corrupt record setup projection failed'
	case $record in
		unreadable) printf 'not a record\n' > "$metadata" ;;
		public) chmod 0644 "$metadata" ;;
		*) jq -c "$record" "$metadata" > "$world/record"; mv "$world/record" "$metadata" ;;
	esac
	invoke prepare "$ID" demo deploy
	failure 'a corrupt private record was accepted'
	invoke revision demo
	failure 'a corrupt private record labeled a launch'
done

new_case restore_barrier
invoke project demo; changes; request
invoke prepare "$ID" demo config; success 'prepare failed'
invoke install "$ID" demo config; success 'install failed'
: > "$world/fail-env-sync"
invoke restore "$ID" demo
failure 'failed restore directory barrier was accepted'
[ -f "$staged/before.env" ] || fail 'failed barrier consumed undo'
rm "$world/fail-env-sync"
invoke restore "$ID" demo
success 'restore could not recover after failed barrier'
cmp -s "$env" "$world/original.env" || fail 'recovery failed to restore before bytes'

new_case external_edit
invoke project demo; invoke revision demo; cp "$world/out" "$world/label"; : > "$world/container"
changes; request
invoke prepare "$ID" demo config; success 'prepare failed'
printf 'EXTERNAL=changed\n' > "$env"
cp "$env" "$world/external.env"
invoke install "$ID" demo config
failure 'changed authoritative env silently overwritten'
cmp -s "$env" "$world/external.env" || fail 'failed install overwrote external edit'
invoke project demo
success 'external change view unavailable'
jq -e '.applied == false and .names == ["EXTERNAL"]' "$view" >/dev/null || fail 'external edit appears applied'

# A snapshot is used only while its bytes hash to its unchanged record: neither
# a changed rollback snapshot nor a changed applied pair is ever restored.
new_case tampered_before
invoke project demo; changes; request
invoke prepare "$ID" demo config; success 'prepare failed'
invoke install "$ID" demo config; success 'install failed'
cp "$env" "$world/candidate.env"
printf 'TAMPERED=1\n' >> "$staged/before.env"
invoke restore "$ID" demo
failure 'a changed rollback snapshot was restored'
cmp -s "$env" "$world/candidate.env" || fail 'a changed rollback snapshot reached the live file'
new_case tampered_applied
invoke project demo; invoke revision demo; cp "$world/out" "$world/label"; : > "$world/container"
invoke prepare "$ID" demo deploy; success 'matching applied pair rejected'
invoke verify "$ID" demo; success 'matching deployment verification failed'
invoke applied "$ID" demo; success 'verified deployment did not retain its applied snapshot'
invoke discard "$ID" demo; success 'matching snapshot cleanup failed'
printf 'SSH_EDIT=desired\n' >> "$env"
printf 'TAMPERED=1\n' >> "$world/var/lib/ajo-ops/config/private/demo.applied.env"
invoke prepare "$ID" demo deploy
failure 'a changed applied snapshot became the rollback target'

# A deployment keeps desired SSH edits separate from the one configuration
# proven to belong to the running container, so rollback restores the real pair.
new_case prior_applied_pair
invoke project demo; invoke revision demo; cp "$world/out" "$world/label"; : > "$world/container"
invoke prepare "$ID" demo deploy
success 'matching applied pair rejected'
invoke verify "$ID" demo; success 'matching deployment verification failed'
invoke applied "$ID" demo; success 'verified deployment did not retain its applied snapshot'
invoke discard "$ID" demo; success 'matching snapshot cleanup failed'
printf 'SSH_EDIT=desired\n' >> "$env"
cp "$env" "$world/desired.env"
invoke prepare "$ID" demo deploy
success 'desired SSH edit could not use the applied rollback pair'
cmp -s "$staged/before.env" "$world/original.env" || fail 'rollback snapshot used desired bytes'
cmp -s "$staged/candidate.env" "$world/desired.env" || fail 'deployment candidate lost desired SSH bytes'
invoke check "$ID" demo deploy; success 'desired deploy candidate failed the supervisor precheck'
printf 'LATE_EDIT=must-not-be-overwritten\n' >> "$env"
invoke install "$ID" demo deploy; failure 'late SSH edit after deploy precheck was overwritten'
cp "$world/desired.env" "$env"
invoke check "$ID" demo deploy; success 'restored desired deploy candidate failed precheck'
desired_identity=$(stat -c %d:%i:%Y:%Z "$env")
invoke install "$ID" demo deploy; success 'desired candidate install failed'
[ "$(stat -c %d:%i:%Y:%Z "$env")" = "$desired_identity" ] || fail 'deploy install rewrote an unchanged desired candidate'
cmp -s "$env" "$world/desired.env" || fail 'deploy install changed desired candidate bytes'
invoke restore "$ID" demo; success 'applied rollback restore failed'
cmp -s "$env" "$world/original.env" || fail 'rollback did not restore applied bytes'
invoke restored "$ID" demo; success 'restored applied label was rejected'
# A name nobody deployed or configured has no view, and a request made
# without one names no revision. It stores the file for the first deployment:
# applied without a container, with no applied snapshot of a running App.
new_case stored
rm "$env"
changes; request ''
invoke prepare "$ID" demo config; success 'a request for a name with no view was refused'
[ ! -e "$env" ] || fail 'preparing a stored configuration wrote the file'
invoke check "$ID" demo config; success 'the stored configuration failed the precheck'
invoke install "$ID" demo config; success 'the stored configuration failed to install'
grep -q '^API_KEY=' "$env" || fail 'the stored configuration was not written'
! grep -q '^REMOVE=' "$env" || fail 'the stored configuration kept a removed name'
invoke applied "$ID" demo; success 'a stored configuration without a container was not applied'
[ ! -e "$world/var/lib/ajo-ops/config/private/demo.applied.env" ] || fail 'a stored configuration became a running App snapshot'
invoke project demo; success 'the stored configuration view failed'
jq -e '.applied == true and .present == true and (.names | index("API_KEY")) != null' "$view" >/dev/null ||
	fail 'the stored configuration view is not applied with its names'
invoke discard "$ID" demo
# Once a view exists, a request must name its revision.
changes; request ''
invoke prepare "$ID" demo config; failure 'a request without a revision replaced a viewed configuration'

# The names a sealed descriptor requires that neither the platform nor the
# candidate supplies with a value, and nothing else: never a value.
new_case missing
printf 'EMPTY=\n' >> "$env"
invoke prepare "$ID" demo deploy; success 'the missing-names deployment was refused'
printf '%s\n' NODE_ENV APP_URL AJO_ORIGINS_FILE APP_SECRET KEEP EMPTY MAIL_URL MAIL_URL > "$world/required"
: > "$world/defaults"
invoke missing "$ID" demo "$world/required" "$world/defaults"; success 'missing names unavailable'
[ "$(cat "$world/out")" = 'EMPTY MAIL_URL NODE_ENV' ] || fail 'the missing names are not exactly the unsupplied ones'
# The image's value supplies a name the candidate does not list. Launch passes
# the candidate after the image, so an empty line there blanks the image's
# value and leaves the name missing.
printf '%s\n' NODE_ENV EMPTY KEEP > "$world/defaults"
invoke missing "$ID" demo "$world/required" "$world/defaults"; success 'missing names unavailable'
[ "$(cat "$world/out")" = 'EMPTY MAIL_URL' ] ||
	fail 'an image value did not supply an unlisted name, or an empty candidate line did not blank it'
: > "$world/required"
invoke missing "$ID" demo "$world/required" "$world/defaults"; success 'no required names failed'
[ -z "$(cat "$world/out")" ] || fail 'an empty requirement reported missing names'
new_case missing-first
rm "$env"
invoke prepare "$ID" demo deploy; success 'a first deployment was refused'
printf '%s\n' APP_SECRET APP_URL > "$world/required"
: > "$world/defaults"
invoke missing "$ID" demo "$world/required" "$world/defaults"; success 'missing names unavailable'
[ -z "$(cat "$world/out")" ] || fail 'the generated APP_SECRET or the platform APP_URL was reported missing'

new_case orphan
invoke project demo; changes; request
# The sweep never reads values. A journal reserves its source even after expiry.
touch -t 202001010000 "$request"
printf '{}\n' > "$world/var/lib/ajo-ops/deploy/journals/$ID.json"
invoke sweep; success 'journal-owned request sweep failed'
[ -f "$request" ] || fail 'sweep deleted a journal-owned payload'
rm "$world/var/lib/ajo-ops/deploy/journals/$ID.json"
invoke sweep; success 'orphan request sweep failed'
[ ! -e "$request" ] || fail 'expired unadmitted payload survived'
for opening in 1 2; do
	new_case "fifo-open-$opening"
	invoke project demo; success 'initial revision projection'
	changes; request
	AJO_FIFO_OPEN=$opening
	export AJO_FIFO_OPEN
	# First-open race: stat reports the regular leaf, then the publisher swaps
	# it before the copy process can perform its first open. This also targets
	# a proposed descriptor open, which must have its own effective timeout.
	rm "$world/bin/stat"
	cat > "$world/bin/stat" <<'STAT'
#!/bin/sh
set -eu
world=$AJO_ENV_WORLD
source=$world/var/lib/ajo-ops/config/requests/$ID.json
case $2 in
	%u:%g:%a:%h) printf '1000:1000:%s\n' "$(/bin/busybox stat -c %a:%h "$3")" ;;
	%u:%g:%a) printf '1000:1000:%s\n' "$(/bin/busybox stat -c %a "$3")" ;;
	*) /bin/busybox stat "$@" ;;
esac
if [ "$AJO_FIFO_OPEN" = 1 ] && [ "$2" = '%d:%i:%u:%g:%a:%h:%s:%Y:%Z' ] &&
	[ "$3" = "$source" ] && [ ! -e "$world/raced" ]; then
	mv "$source" "$world/request-before-race"
	mkfifo -m 0600 "$source"
	printf '%s\n' "$PPID" > "$world/copier-pid"
	: > "$world/raced"
fi
STAT
	# Second-open race: swap only after the first complete bounded read. A
	# descriptor-bound implementation must continue reading the same inode and
	# reject the changed pathname after copying, without opening this FIFO.
	cat > "$world/bin/head" <<'HEAD'
#!/bin/sh
set -eu
world=$AJO_ENV_WORLD
source=$world/var/lib/ajo-ops/config/requests/$ID.json
relevant=false
if [ "$#" = 3 ] && [ "$1 $2" = '-c 65537' ]; then
	if [ "$3" = "$source" ]; then relevant=true;
	elif [ "$(readlink "$3" 2>/dev/null || true)" = "$source" ]; then relevant=true; fi
fi
/bin/busybox head "$@" &
reader=$!
if [ "$relevant" = true ]; then printf '%s\n' "$reader" >> "$world/reader-pids"; fi
wait "$reader"
if [ "$relevant" = true ] && [ "$AJO_FIFO_OPEN" = 2 ] && [ ! -e "$world/raced" ]; then
	mv "$source" "$world/request-before-race"
	mkfifo -m 0600 "$source"
	: > "$world/raced"
fi
HEAD
	chmod 0755 "$world/bin/stat" "$world/bin/head"
	cat > "$world/holder" <<'HOLDER'
#!/bin/sh
set -eu
world=$AJO_ENV_WORLD
exec 9> "$world/var/lib/ajo-ops/deploy/lock"
flock 9
status=0
sh "$world/helper" prepare "$ID" demo config > "$world/copy-out" 2> "$world/copy-err" || status=$?
printf '%s\n' "$status" > "$world/copy-status"
exit "$status"
HOLDER
	chmod 0755 "$world/holder"
	# The test parent must not retain the descriptor being measured.
	exec 9>&-
	PATH=$world/bin:$real_path /bin/busybox setsid sh "$world/holder" &
	job=$!
	attempt=0
	while [ ! -e "$world/raced" ] && [ ! -e "$world/copy-status" ] && [ "$attempt" -lt 100 ]; do
		/bin/busybox sleep 0.1
		attempt=$((attempt + 1))
	done
	if [ ! -e "$world/raced" ]; then
		printf 'SETUP_FAILED: opening %s did not reach the coordinated swap\n' "$opening" >&2
		exit 2
	fi
	attempt=0
	while [ ! -e "$world/copy-status" ] && [ "$attempt" -lt 100 ]; do
		/bin/busybox sleep 0.1
		attempt=$((attempt + 1))
	done
	if [ ! -e "$world/copy-status" ]; then
		if (exec 9> "$world/var/lib/ajo-ops/deploy/lock"; flock -n 9); then
			printf 'SETUP_FAILED: stalled copy did not retain FD9\n' >&2
			exit 2
		fi
		fail "FIFO opening $opening blocked with FD9 retained"
	else
		[ "$(cat "$world/copy-status")" != 0 ] || fail 'changed source accepted'
	fi
	wait "$job" 2>/dev/null || true
	# Process-group cleanup is a watchdog only. Correct behavior must leave no
	# reader behind before this cleanup is attempted.
	if [ -f "$world/reader-pids" ]; then
		while IFS= read -r reader; do
			attempt=0
			while kill -0 "$reader" 2>/dev/null && [ "$attempt" -lt 20 ]; do
				/bin/busybox sleep 0.1; attempt=$((attempt + 1))
			done
			if kill -0 "$reader" 2>/dev/null; then
				fail "FIFO opening $opening left a reader alive"
			fi
		done < "$world/reader-pids"
	fi
	/bin/busybox kill -KILL "-$job" 2>/dev/null || true
	job=
	cmp -s "$env" "$world/original.env" || fail 'FIFO race changed effective env'
	if ! (exec 9> "$world/var/lib/ajo-ops/deploy/lock"; flock -n 9; PATH=$world/bin:$real_path sh "$world/helper" project demo >/dev/null 2>&1); then
		fail 'FD9 or the next private operation remained blocked after completion'
	fi
done
printf '[ajo] private App configuration contracts passed\n'
