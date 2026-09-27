#!/bin/sh
# Run the real supervisor against private host/Podman fixtures. Never starts a
# container or reaches SSH, a registry, the host filesystem or a real cgroup.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest/app-deploy.sh
real_path=$PATH
ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OLD=1111111111111111111111111111111111111111111111111111111111111111
NEW=2222222222222222222222222222222222222222222222222222222222222222
DIGEST=3333333333333333333333333333333333333333333333333333333333333333
NOW=1789387200
export ID OLD NEW DIGEST NOW

cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
command_name=${0##*/}
world=$AJO_TEST_WORLD
base=$world/var/lib/ajo-ops/deploy
work=$world/var/lib/ajo-deploy/work
journal=$base/journals/$ID.json
printf '%s %s\n' "$command_name" "$*" >> "$world/calls"
bad() { printf 'mock contract: %s\n' "$*" >&2; exit 97; }
persisted() {
	[ -f "$journal" ] || bad 'mutation without durable intent'
	jq -e --arg phase "$1" '.phase == $phase' "$journal" >/dev/null ||
		bad 'mutation before journal phase'
	[ "$(cat "$world/durable-phase")" = "$1" ] || bad 'mutation before directory sync'
	if [ -e "$world/require-previous" ]; then
		jq -e --arg old "$OLD" '.previous == $old or .previous == ("sha256:" + $old)' "$journal" >/dev/null ||
			bad 'previous immutable image was not saved'
	fi
}
closed_lock() {
	[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$base/lock" ] ||
		bad 'persistent child inherited deployment lock'
}
case $command_name in
	id) [ "$*" = '-u' ] || bad 'unexpected id query'; printf '1000\n' ;;
	date) printf '%s\n' "$NOW" ;;
	sleep) : ;;
	timeout)
		case $1 in -k) shift 2 ;; esac
		shift
		exec "$@"
		;;
	doas) exec "$@" ;;
	sync)
		[ "$1" = -f ] || bad 'unexpected sync'
		if [ -e "$world/fail-save" ]; then exit 1; fi
		case $2 in
			"$base/journals/.new."*)
				if [ -e "$world/fail-replace-save" ] &&
					jq -e '.phase == "replacing"' "$2" >/dev/null
				then rm -f "$world/fail-replace-save"; exit 1; fi
				if [ -e "$world/fail-ready-save" ] &&
					jq -e '.phase == "ready"' "$2" >/dev/null
				then rm -f "$world/fail-ready-save"; exit 1; fi
				;;
			"$base/results/.new."*)
				[ ! -e "$world/fail-receipt" ] || exit 1
				if [ -e "$world/fail-terminal-receipt" ] &&
					jq -e '.phase == "terminal"' "$journal" >/dev/null
				then exit 1; fi
				;;
		esac
		if [ "$2" = "$base/journals" ] && [ -f "$journal" ]; then
			if [ -e "$world/fail-replace-directory" ] &&
				jq -e '.phase == "replacing"' "$journal" >/dev/null
			then rm -f "$world/fail-replace-directory"; exit 1; fi
			jq -r .phase "$journal" > "$world/durable-phase"
			cat "$world/durable-phase" >> "$world/durable-phases"
		fi
		;;
	wget)
		closed_lock
		case " $* " in *' --header=Host: demo.panel.test '*) ;; *) bad 'readiness did not use the generated App Host' ;; esac
		[ -f "$world/container" ] || exit 1
		if [ "$(cat "$world/container")" = "$NEW" ] &&
			[ -e "$world/not-ready" ]; then exit 1; fi
		if jq -e '.mode == "config"' "$journal" >/dev/null && [ ! -e "$world/old-restored" ] &&
			[ "$(cat "$world/environment")" = candidate ] && [ -e "$world/not-ready" ]; then exit 1; fi
		[ ! -e "$world/old-not-ready" ] || exit 1
		: > "$world/answered"
		;;
	app-env)
		[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" = "$base/lock" ] || bad 'private helper lost supervisor lock'
		case $1 in
			sweep) : ;;
			prepare)
				[ "$#" = 4 ] && [ "$2" = "$ID" ] && [ "$3" = demo ] || bad 'snapshot identity changed'
				[ ! -e "$world/env-invalid" ] || exit 1
				cp "$world/environment" "$world/before-environment"
				;;
			check) [ "$(cat "$world/environment")" = before ] ;;
			deadline) printf '%s\n' "$((NOW + 120))" ;;
			legacy) if [ -e "$world/legacy" ]; then printf 'true\n'; else printf 'false\n'; fi ;;
			revision) printf 'cccccccccccccccccccccccccccccccc\n' ;;
			install)
				persisted replacing
				printf 'candidate\n' > "$world/environment"
				[ ! -e "$world/env-install-fails" ] || exit 1
				;;
			restore)
				persisted replacing
				[ ! -e "$world/env-restore-fails" ] || exit 1
				cp "$world/before-environment" "$world/environment"
				;;
			verify) [ "$(cat "$world/environment")" = candidate ] && [ ! -e "$world/env-verify-fails" ] ;;
			applied) [ "$(cat "$world/environment")" = candidate ] && [ -f "$world/container" ] && [ ! -e "$world/env-applied-fails" ] ;;
			restored) [ "$(cat "$world/environment")" = before ] && [ ! -e "$world/env-restored-fails" ] ;;
			project) : ;;
			publish)
				if [ -e "$world/fail-config-receipt" ] && jq -e '.phase == "terminal"' "$journal" >/dev/null; then exit 1; fi
				;;
			discard)
				jq -e '.phase == "terminal"' "$journal" >/dev/null || bad 'private snapshot discarded before terminal'
				rm -f "$world/before-environment"
				;;
			*) bad 'unknown environment file operation' ;;
		esac
		;;
	app-domain)
		closed_lock
		case $* in
			reconcile) ;;
			'verify demo') [ ! -e "$world/origin-contract-missing" ] ;;
			*) bad 'unexpected domain helper verb' ;;
		esac
		;;
	app-boundary)
		closed_lock
		case $1 in
			floor) [ ! -e "$world/no-space" ] ;;
			import-finish)
				if [ -e "$world/import-alive" ] && [ -e "$world/drain-fails" ]; then exit 1; fi
				rm -f "$world/import-alive"
				;;
			*) bad 'unexpected boundary verb' ;;
		esac
		;;
	port-claim)
		closed_lock
		printf '%s\n' "$(cat "$world/port")"
		;;
	app-import)
		closed_lock
		persisted prepared
		[ "$#" -eq 6 ] && [ "$2" = "$ID" ] && [ "$3" = demo ] &&
			[ "$4" = 524288 ] && [ "$5" = "$DIGEST" ] &&
			[ "$6" = "v$NOW" ] || bad 'import tuple changed'
		: > "$world/import-alive"
		case $1 in
			normalize)
				mkdir -p "$work"
				printf '%s\n' "$NEW" > "$work/image"
				printf 'normalized fixture\n' > "$work/normalized.oci"
				[ ! -e "$world/import-fails" ] || exit 1
				;;
			load)
				[ -f "$work/normalized.oci" ] || bad 'load precedes normalization'
				[ ! -e "$world/load-fails" ] || exit 1
				printf '%s\n' "$NEW" > "$world/loaded"
				;;
			*) bad 'unknown importer mode' ;;
		esac
		;;
	app-resume)
		closed_lock
		persisted replacing
		[ "$1" = demo ] && [ -f "$world/container" ] && [ -f "$world/stopped" ] ||
			bad 'legacy resume did not receive the stopped restored App'
		[ ! -e "$world/resume-fails" ] || exit 1
		rm -f "$world/stopped"
		;;
	app-launch)
		closed_lock
		persisted replacing
		[ ! -e "$world/import-alive" ] || bad 'launch before importer drain'
		[ "$1" = demo ] || bad 'foreign App launched'
		case $2 in
			"localhost/demo:v$NOW" | localhost/demo:v100)
				printf '%s\n' "$NEW" > "$world/container"
				printf '%s\n' "$2" > "$world/container-name"
				[ ! -e "$world/launch-fails" ] || exit 1
				;;
			"$OLD" | "sha256:$OLD")
				if [ -e "$world/before-environment" ]; then
					if jq -e '.mode == "config"' "$journal" >/dev/null && [ "$(cat "$world/environment")" = candidate ]; then
						[ ! -e "$world/launch-fails" ] || exit 1
					else
						[ "$(cat "$world/environment")" = before ] || bad 'previous image launched with candidate environment'
						[ ! -e "$world/rollback-fails" ] || exit 1
					fi
				fi
				printf '%s\n' "$OLD" > "$world/container"
				if [ -f "$world/rollback-name" ]; then cat "$world/rollback-name" > "$world/container-name"; fi
				;;
			*) bad 'rollback used mutable tag or unknown image' ;;
		esac
		printf '%s\n' "${3-}" > "$world/launched-ops"
		;;
	app-vhost)
		closed_lock
		[ -e "$world/answered" ] || bad 'vhost published before readiness'
		persisted replacing
		[ ! -e "$world/vhost-fails" ] || exit 1
		printf 'PRIVATE_PREVIEW_FIXTURE\n'
		;;
	apps-projection | images-projection) closed_lock ;;
	podman)
		closed_lock
		case "$1 $2" in
			'container exists')
				if [ -e "$world/exists-error" ]; then
					rm -f "$world/exists-error"; exit 125
				fi
				case $3 in
					demo) [ -f "$world/container" ] ;;
					demo.ajo-legacy-$ID) [ -f "$world/held-container" ] ;;
					*) bad 'foreign container existence query' ;;
				esac
				;;
			'inspect --format')
				case $3 in
					*ImageName*)
						printf '%s ' "$(cat "$world/container-name")"
						cat "$world/container"
						;;
					'{{.Image}}') cat "$world/container" ;;
					'{{.State.Running}}') if [ -e "$world/stopped" ]; then printf 'false\n'; else printf 'true\n'; fi ;;
					*config-revision*) : ;;
					*Mounts*) cat "$world/mounts" ;;
					*) bad 'unexpected inspect' ;;
				esac
				;;
			'image exists')
				[ ! -e "$world/image-error" ] || exit 125
				[ -e "$world/version-exists" ]
				;;
			'image inspect')
				case $4 in
					'{{range .RepoTags}}{{println .}}{{end}}')
						[ "$5" = "$(cat "$world/container")" ] || bad 'names inspected for another image'
						[ ! -e "$world/names-unreadable" ] || exit 125
						if [ -e "$world/foreign" ]; then printf 'localhost/foreign:v1\n';
						else printf 'localhost/staging.demo:v100\nlocalhost/demo:v100\n'; fi
						;;
					'{{.Id}}') [ -f "$world/loaded" ] || exit 1; cat "$world/loaded" ;;
					*) bad 'unexpected image inspection' ;;
				esac
				;;
			'load --input')
				persisted prepared
				[ ! -e "$world/load-fails" ] || exit 1
				printf '%s\n' "$NEW" > "$world/loaded"
				printf 'Loaded image: localhost/source:latest\n'
				;;
			'tag '*)
				[ "$2" = localhost/source:latest ] &&
					[ "$3" = "localhost/demo:v$NOW" ] || bad 'SSH tag changed'
				;;
			'rm -f')
				case $3 in
					demo) persisted replacing; rm -f "$world/container" ;;
					demo.ajo-legacy-$ID) persisted terminal; rm -f "$world/held-container" ;;
					*) bad 'foreign container removed' ;;
				esac
				if [ -e "$world/rm-fails-once" ]; then
					rm -f "$world/rm-fails-once"; exit 125
				fi
				;;
			'rename demo')
				[ "$3" = "demo.ajo-legacy-$ID" ] && [ -f "$world/container" ] || bad 'invalid legacy hold rename'
				mv "$world/container" "$world/held-container"
				;;
			'rename demo.ajo-legacy-'*)
				[ "$3" = demo ] && [ -f "$world/held-container" ] || bad 'invalid legacy restore rename'
				mv "$world/held-container" "$world/container"; : > "$world/old-restored"; : > "$world/stopped"
				;;
			'stop demo.ajo-legacy-'*)
				[ -f "$world/held-container" ] || bad 'stopped missing legacy hold'
				if [ -e "$world/legacy-stop-fails-once" ]; then rm "$world/legacy-stop-fails-once"; exit 125; fi
				;;
			'unshare rm')
				[ ! -e "$world/import-alive" ] || bad 'workspace removed before drain'
				[ "$3" = -rf ] && [ "$4" = -- ] && [ "$5" = "$work" ] ||
					bad 'cleanup escaped fixed workspace'
				rm -rf -- "$work"
				;;
			'unshare chown')
				[ "$3" = 1000 ] && [ "$4" = "$world/var/lib/ajo-data/demo" ] ||
					bad 'data owner or destination changed'
				;;
			'unshare sh')
				case $4 in
					*"chgrp 1000 '$world/var/lib/ajo-logs/demo'"*"chmod 2755 '$world/var/lib/ajo-logs/demo'"*) ;;
					*) bad 'log group/setgid contract changed' ;;
				esac
				;;
			'images --format') printf 'v%s\nv104\nv103\nv102\nv101\nv100\n' "$NOW" ;;
			'rmi '*)
				case $2 in
					localhost/source:latest | localhost/demo:v102 | localhost/demo:v101 | localhost/demo:v100) ;;
					*) bad 'retention removed a retained or foreign tag' ;;
				esac
				;;
			*) bad "unexpected Podman command: $*" ;;
		esac
		;;
	*) bad "unknown mock $command_name" ;;
esac
MOCK
chmod 0755 "$work/mock"

new_case() {
	world=$work/$1
	mkdir -p "$world/bin" "$world/lib" "$world/tmp" "$world/etc" "$world/var/lib/ajo-ops/deploy/journals" \
		"$world/var/lib/ajo-ops/deploy/results" "$world/var/lib/ajo-state/ports" \
		"$world/var/lib/ajo-deploy"
	for command_name in id date sleep timeout doas sync wget podman; do
		ln -s "$work/mock" "$world/bin/$command_name"
	done
	for command_name in app-env app-domain app-boundary app-import port-claim app-launch app-resume app-vhost apps-projection images-projection; do
		ln -s "$work/mock" "$world/lib/$command_name"
	done
	# All fixed state and executable roots are relocated in this private copy.
	sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/hostname|$world/etc/hostname|g" \
		-e "s|/usr/local/libexec/ajo|$world/lib|g" \
		-e "s|/tmp/ajo-ssh-deploy-|$world/tmp/ajo-ssh-deploy-|g" \
		"$subject" > "$world/app-deploy"
	sed -e "s|/var/lib/|$world/var/lib/|g" "$root/src/guest/lib.sh" > "$world/lib/lib.sh"
	chmod 0755 "$world/app-deploy"
	printf 'panel.test\n' > "$world/etc/hostname"
	printf '8081\n' > "$world/port"
	printf 'schema\tajo.ports.state/v1\ngenerated\t%s\nresult\tready\nreason\t\nport\tadmin\t8080\nport\tdemo\t8081\n' \
		"$NOW" > "$world/var/lib/ajo-state/ports/ports.tsv"
	: > "$world/calls"
	: > "$world/mounts"
	printf 'before\n' > "$world/environment"
	AJO_TEST_WORLD=$world
	export AJO_TEST_WORLD
	journal=$world/var/lib/ajo-ops/deploy/journals/$ID.json
	receipt=$world/var/lib/ajo-ops/deploy/results/$ID.tsv
}
invoke() {
	invoke_status=0
	PATH=$world/bin:$real_path sh "$world/app-deploy" "$@" > "$world/out" 2> "$world/err" ||
		invoke_status=$?
	if grep -q 'mock contract:' "$world/err"; then cat "$world/err" >&2; fail 'host boundary violated'; fi
}
upload() { invoke upload "$ID" demo 524288 "$DIGEST" "$((NOW + 120))"; }
success() { [ "$invoke_status" -eq 0 ] || { cat "$world/err" >&2; fail "$1"; }; }
failure() { [ "$invoke_status" -ne 0 ] || fail "$1"; }
no_replace() {
	! grep -Eq '^(app-import |app-launch |podman (rm|load|tag) )' "$world/calls" ||
		fail 'refused request changed image or App'
}
state_is() { jq -e --arg state "$1" --arg detail "$2" '.state == $state and .detail == $detail' "$journal" >/dev/null || fail 'wrong durable result'; }
existing() {
	printf '%s\n' "$OLD" > "$world/container"
	printf 'localhost/demo:v100\n' > "$world/container-name"
	: > "$world/require-previous"
}
seed() {
	seed_id=$1; seed_mode=$2; seed_phase=$3; seed_state=$4; seed_previous=$5
	seed_finished=0
	[ "$seed_state" = running ] || seed_finished=$NOW
	seed_deadline=$((NOW + 120))
	[ "$seed_mode" = upload ] || seed_deadline=0
	jq -n --arg id "$seed_id" --arg mode "$seed_mode" --arg phase "$seed_phase" \
		--arg state "$seed_state" --arg previous "$seed_previous" --arg sha "$DIGEST" \
		--argjson generated "$NOW" --argjson finished "$seed_finished" \
		--argjson deadline "$seed_deadline" \
		'{schema:"ajo.deploy.journal/v1",id:$id,mode:$mode,target:"demo",size:524288,
		sha256:$sha,deadline:$deadline,version:"v1789387200",previous:$previous,
		ops:"",phase:$phase,state:$state,detail:"accepted",generated:$generated,finished:$finished}' \
		> "$world/var/lib/ajo-ops/deploy/journals/$seed_id.json"
	printf '%s\n' "$seed_phase" > "$world/durable-phase"
}
# Rewrite a seeded journal as v3, overriding the given fields.
v3() {
	v3_file=$world/var/lib/ajo-ops/deploy/journals/$1.json
	jq --argjson fields "$2" '.schema = "ajo.deploy.journal/v3" |
		. + {environment:false,cleaned:true,legacy:false,held:"",previous_ops:""} + $fields' \
		"$v3_file" > "$world/seeded"
	mv "$world/seeded" "$v3_file"
}

new_case success
existing
upload
success 'ready upload failed'
state_is succeeded ready
[ "$(cat "$world/container")" = "$NEW" ] || fail 'candidate not running'
[ "$(stat -c %a "$journal")" = 600 ] && [ "$(stat -c %a "$receipt")" = 644 ] ||
	fail 'journal/receipt modes changed'
[ "$(grep -c '^app-import ' "$world/calls")" -eq 2 ] || fail 'both parsers were not delegated'
! grep -q PRIVATE_PREVIEW "$world/out" || fail 'upload response disclosed preview material'
if ! grep -q '^podman rmi localhost/demo:v102$' "$world/calls" ||
	! grep -q '^podman rmi localhost/demo:v101$' "$world/calls" ||
	! grep -q '^podman rmi localhost/demo:v100$' "$world/calls"
then fail 'newest-three retention changed'; fi
[ ! -e "$world/var/lib/ajo-deploy/work" ] || fail 'workspace survived successful cleanup'
cp "$world/calls" "$world/first-calls"
upload
success 'exact replay did not return success'
[ "$(grep -c '^app-import ' "$world/calls")" -eq 2 ] || fail 'replay repeated import'
cp "$journal" "$world/bound.json"
invoke upload "$ID" other 524288 "$DIGEST" "$((NOW + 120))"
failure 'foreign replay tuple accepted'
cmp -s "$journal" "$world/bound.json" || fail 'foreign replay rewrote binding'

new_case inadmissible
long=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
for name in "demo.ajo-legacy-$ID" a.staging.demo "$long" "staging.$long"; do
	for mode in upload config; do
		if [ "$mode" = upload ]; then invoke upload "$ID" "$name" 524288 "$DIGEST" "$((NOW + 120))"
		else invoke config "$ID" "$name"; fi
		failure "inadmissible $mode request for $name accepted"
		grep -q 'invalid request identity' "$world/err" || fail "inadmissible $mode request for $name was not refused by identity"
	done
done
[ -z "$(ls -A "$world/var/lib/ajo-ops/deploy/journals")" ] || fail 'inadmissible request wrote a journal'
! grep -Eq '^(podman|port-claim) ' "$world/calls" || fail 'inadmissible request reached Podman or port-claim'

new_case expired
invoke upload "$ID" demo 524288 "$DIGEST" "$((NOW - 1))"
failure 'expired request succeeded'
state_is refused deadline_expired
no_replace

new_case protected
invoke upload "$ID" preview.admin 524288 "$DIGEST" "$((NOW + 120))"
failure 'platform target accepted'
no_replace
for protected_mount in /var/lib/ajo-ops/requests /var/lib/ajo-bkp /var/lib/ajo-data; do
	new_case "mount-$(printf '%s' "$protected_mount" | tr / -)"
	existing
	# The runtime emits real host mount identities; the relocated subject compares
	# its correspondingly relocated authority paths.
	printf '%s\n' "$world$protected_mount" > "$world/mounts"
	upload
	failure 'privileged mount replacement accepted'
	no_replace
done

new_case host_port
printf '8080\n' > "$world/port"
upload
failure 'upload received host port'
no_replace

new_case no_host_port
printf 'port\tdemo\t8081\n' > "$world/var/lib/ajo-state/ports/ports.tsv"
upload
failure 'upload claimed unassigned host port'
no_replace

new_case unauthorized_capability
invoke upload "$ID" demo 524288 "$DIGEST" "$((NOW + 120))" --ops
failure 'upload capability argument accepted'
no_replace

new_case version_collision
: > "$world/version-exists"
upload
failure 'existing version tag overwritten'
state_is refused version_collision
no_replace

new_case no_space
: > "$world/no-space"
upload
failure 'storage floor refusal ignored'
no_replace

new_case foreign
existing; : > "$world/foreign"
upload
failure 'foreign image ownership accepted'
no_replace
[ "$(cat "$world/container")" = "$OLD" ] || fail 'foreign container changed'

new_case exists_error
existing; : > "$world/exists-error"
upload
failure 'store error interpreted as absent container'
state_is refused container_unreadable
no_replace
[ "$(cat "$world/container")" = "$OLD" ] || fail 'query failure removed prior App'

new_case version_error
: > "$world/image-error"
upload
failure 'image query error interpreted as absence'
no_replace

new_case unsaved
existing; : > "$world/fail-save"
upload
failure 'failed durable write accepted'
no_replace

new_case unpublished_intent
existing; : > "$world/fail-receipt"
upload
failure 'unpublished initial receipt executed work'
no_replace
[ -f "$journal" ] || fail 'receipt failure lost durable intent'
rm -f "$world/fail-receipt"
upload
failure 'interrupted intent retried candidate'
state_is interrupted interrupted_before_replace
no_replace

new_case unsaved_replacement
existing; : > "$world/fail-replace-save"
upload
failure 'uncommitted replacement checkpoint succeeded'
! grep -Eq '^(app-launch |podman rm )' "$world/calls" ||
	fail 'rollback mutated the old App before a durable replacement checkpoint'
[ "$(cat "$world/container")" = "$OLD" ] ||
	fail 'failed checkpoint changed the old App'

new_case uncertain_rename
existing; : > "$world/fail-replace-directory"
upload
failure 'uncertain replacement rename reported success'
[ "$(cat "$world/container")" = "$OLD" ] || fail 'uncertain rename mutated prior App'
! grep -Eq '^(app-launch |podman rm )' "$world/calls" ||
	fail 'uncertain rename triggered rollback'
# The mocked directory barrier still says prepared. Recovery must synchronize
# the replacing journal it observed before its first destructive operation.
invoke recover
success 'uncertain checkpoint could not be reconciled'
state_is interrupted previous_restored
[ "$(cat "$world/container")" = "$OLD" ] || fail 'recovery lost prior App'

new_case unsaved_ready
existing; : > "$world/fail-ready-save"
upload
failure 'uncommitted ready checkpoint reported success'
[ "$(cat "$world/container")" = "$NEW" ] || fail 'uncertain ready write guessed rollback'
[ "$(grep -c '^podman rm ' "$world/calls")" -eq 1 ] || fail 'uncertain ready write repeated removal'
invoke recover
success 'prior replacing checkpoint was not recoverable'
state_is interrupted previous_restored
[ "$(cat "$world/container")" = "$OLD" ] || fail 'recovery lost previous immutable image'

new_case unpublished_terminal
existing; : > "$world/fail-terminal-receipt"
upload
failure 'unpublished terminal result appeared confirmed'
state_is succeeded ready
[ "$(cat "$world/container")" = "$NEW" ] || fail 'terminal publication failure rolled back success'
[ "$(grep -c '^podman rm ' "$world/calls")" -eq 1 ] || fail 'terminal publication failure removed App again'
rm -f "$world/fail-terminal-receipt"
upload
success 'terminal receipt could not be republished'
[ "$(grep -c '^app-import ' "$world/calls")" -eq 2 ] || fail 'terminal replay repeated parser'
[ "$(grep -c '^podman rm ' "$world/calls")" -eq 1 ] || fail 'terminal replay repeated removal'

for fault in import-fails load-fails; do
	new_case "$fault"
	existing; : > "$world/$fault"
	upload
	failure 'failed parser accepted'
	! grep -q '^app-launch ' "$world/calls" || fail 'parser failure launched candidate'
	[ "$(cat "$world/container")" = "$OLD" ] || fail 'parser failure changed old App'
done

for fault in launch-fails not-ready rm-fails-once origin-contract-missing vhost-fails; do
	new_case "$fault"
	existing; : > "$world/$fault"
	if [ "$fault" = origin-contract-missing ]; then
		printf 'demo\tproduct.test\n' > "$world/aliases"
		cp "$world/aliases" "$world/aliases-before"
	fi
	upload
	failure 'failed replacement reported success'
	state_is failed previous_restored
	[ "$(cat "$world/container")" = "$OLD" ] || fail 'old immutable image not restored'
	grep -q "^app-launch demo $OLD" "$world/calls" || fail 'rollback did not use recorded ID'
	if [ "$fault" = origin-contract-missing ]; then
		grep -q '^app-domain verify demo$' "$world/calls" || fail 'candidate bypassed origin contract gate'
		cmp "$world/aliases-before" "$world/aliases" || fail 'failed candidate changed registered aliases'
	fi
	if [ "$fault" = vhost-fails ]; then
		grep -q '^app-vhost demo 8081$' "$world/calls" || fail 'candidate bypassed its ingress step'
		! grep -qx ready "$world/durable-phases" || fail 'ready recorded before ingress was live'
	fi
done

# Real Podman can name an ID-launched rollback after another tag or the ID.
# A second operation must still recognize its App's immutable previous image.
for display in localhost/staging.demo:v100 "sha256:$OLD"; do
	new_case "rollback-identity-${display%%:*}"
	existing
	printf '%s\n' "$display" > "$world/rollback-name"
	: > "$world/not-ready"
	upload
	failure 'unready candidate unexpectedly succeeded'
	state_is failed previous_restored
	[ "$(cat "$world/container-name")" = "$display" ] || fail 'rollback did not preserve observed Podman naming'
	rm "$world/not-ready"
	saved_id=$ID
	ID=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
	export ID
	journal=$world/var/lib/ajo-ops/deploy/journals/$ID.json
	receipt=$world/var/lib/ajo-ops/deploy/results/$ID.tsv
	upload
	success 'a rolled-back image prevented the next deployment'
	state_is succeeded ready
	ID=$saved_id
	export ID
done

new_case names_unreadable
existing; : > "$world/names-unreadable"
upload
failure 'unreadable image names accepted'
state_is refused container_unreadable
no_replace

new_case fresh_not_ready
: > "$world/not-ready"
upload
failure 'unready new App succeeded'
state_is failed candidate_removed
[ ! -e "$world/container" ] || fail 'unready new candidate survived'

new_case undrained
existing; : > "$world/drain-fails"
upload
failure 'undrained importer accepted'
[ -d "$world/var/lib/ajo-deploy/work" ] || fail 'undrained workspace removed'
! grep -q '^app-launch ' "$world/calls" || fail 'App launched with live importer'

for phase in prepared replacing ready; do
	new_case "recover-$phase"
	seed "$ID" upload "$phase" running "$OLD"
	printf '%s\n' "$NEW" > "$world/container"
	invoke recover
	success 'journal recovery failed'
	! grep -q '^app-import ' "$world/calls" || fail 'recovery reexecuted candidate'
	case $phase in
		prepared)
			state_is interrupted interrupted_before_replace
			! grep -q '^app-launch ' "$world/calls" || fail 'prepared recovery replaced App'
			;;
		replacing)
			state_is interrupted previous_restored
			[ "$(cat "$world/container")" = "$OLD" ] || fail 'recovery lost old image'
			;;
		ready)
			state_is succeeded ready
			[ "$(cat "$world/container")" = "$NEW" ] || fail 'ready recovery rolled back'
			! grep -q '^app-launch ' "$world/calls" || fail 'ready recovery reexecuted App'
			;;
	esac
done

new_case inherited_lock
(
	exec 9>"$world/var/lib/ajo-ops/deploy/lock"
	flock -n 9 || fail 'cannot acquire inherited fixture lock'
	upload
	success 'shared open-description lock deadlocked'
)

new_case competing_lock
(
	exec 8>"$world/var/lib/ajo-ops/deploy/lock"
	flock -n 8 || fail 'cannot acquire competing fixture lock'
	PATH=$world/bin:$real_path /bin/busybox timeout 20 sh "$world/app-deploy" \
		upload "$ID" demo 524288 "$DIGEST" "$((NOW + 120))" \
		8>&- > "$world/out" 2> "$world/err" &
	waiter=$!
	/bin/busybox sleep 0.1
	[ ! -e "$journal" ] || fail 'concurrent deploy passed shared lock'
	flock -u 8
	wait "$waiter" || { cat "$world/err" >&2; fail 'waiting deploy failed after unlock'; }
)

new_case ssh
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo --ops
success 'trusted SSH path failed'
[ "$(cat "$world/launched-ops")" = --ops ] || fail 'SSH capability assertion lost'
[ ! -e "$world/tmp/ajo-ssh-deploy-$ID.oci" ] || fail 'SSH staging archive survived'
grep -q PRIVATE_PREVIEW "$world/out" || fail 'SSH preview output lost'

# A capability is asserted for one image. Rollback relaunches the previous
# image with the capability its own container held, never the candidate's.
new_case ssh_capability_rollback
existing; : > "$world/not-ready"
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo --ops
failure 'unready SSH candidate succeeded'
state_is failed previous_restored
grep -qx "app-launch demo localhost/demo:v$NOW --ops" "$world/calls" || fail 'SSH capability assertion lost'
grep -qx "app-launch demo $OLD" "$world/calls" || fail 'rollback granted the candidate capability to the previous image'
jq -e '.ops == "--ops" and .previous_ops == ""' "$journal" >/dev/null || fail 'journal lost the previous container capability'
new_case ssh_capability_restored
existing; : > "$world/not-ready"
printf '%s\n' "$world/var/lib/ajo-ops/requests" > "$world/mounts"
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo
failure 'unready SSH candidate succeeded'
state_is failed previous_restored
grep -qx "app-launch demo localhost/demo:v$NOW" "$world/calls" || fail 'SSH candidate acquired a capability'
grep -qx "app-launch demo $OLD --ops" "$world/calls" || fail 'rollback dropped the previous container capability'
jq -e '.ops == "" and .previous_ops == "--ops"' "$journal" >/dev/null || fail 'journal lost the previous container capability'
# Crash recovery rolls back with the journaled capability of the previous
# container, never the candidate's, in either direction.
for capability in plain ops; do
	new_case "recover_capability_$capability"
	if [ "$capability" = plain ]; then candidate_ops=--ops; previous_ops=; else candidate_ops=; previous_ops=--ops; fi
	seed "$ID" ssh replacing running "$OLD"
	v3 "$ID" "$(jq -n --arg ops "$candidate_ops" --arg previous_ops "$previous_ops" \
		'{ops:$ops,previous_ops:$previous_ops,environment:true,cleaned:false}')"
	printf '%s\n' "$NEW" > "$world/container"
	printf 'candidate\n' > "$world/environment"; printf 'before\n' > "$world/before-environment"
	invoke recover
	success 'capability recovery failed'
	state_is interrupted previous_restored
	[ "$(grep '^app-launch ' "$world/calls")" = "app-launch demo $OLD${previous_ops:+ $previous_ops}" ] ||
		fail 'recovery relaunched the previous image with the candidate capability'
	jq -e --arg ops "$previous_ops" '.previous_ops == $ops' "$journal" >/dev/null || fail 'recovery rewrote the journaled capability'
done

# Activation replaces a stopped App with a stored version of itself through
# the same journal, verified launch and rollback, and never with a capability.
activation() { existing; : > "$world/stopped"; : > "$world/version-exists"; }
new_case activate
activation
invoke activate "$ID" demo v100
success 'stored version activation failed'
state_is succeeded ready
jq -e '.mode == "activate" and .version == "v100" and .previous_ops == ""' "$journal" >/dev/null ||
	fail 'activation journal changed'
grep -qx 'app-launch demo localhost/demo:v100' "$world/calls" || fail 'plain activation acquired a capability'
grep -qx 'app-deploy: succeeded ready v100' "$world/out" || fail 'activation outcome changed'
new_case activate_rollback
activation; : > "$world/not-ready"
invoke activate "$ID" demo v100
failure 'unready activation succeeded'
state_is failed previous_restored
grep -qx "app-launch demo $OLD" "$world/calls" || fail 'activation did not restore the immutable previous image'
for protected_mount in /var/lib/ajo-ops/requests /var/lib/ajo-bkp; do
	new_case "activate-mount-$(printf '%s' "$protected_mount" | tr / -)"
	activation
	printf '%s\n' "$world$protected_mount" > "$world/mounts"
	invoke activate "$ID" demo v100
	failure 'capability container activation accepted'
	state_is refused target_protected
	no_replace
done
new_case activate_running
activation; rm "$world/stopped"
invoke activate "$ID" demo v100
failure 'running App activation accepted'
state_is refused target_running
no_replace
new_case activate_unknown
existing; : > "$world/stopped"
invoke activate "$ID" demo v100
failure 'absent version activation accepted'
state_is refused image_unknown
no_replace

# Counts are independent: operator journals cannot consume upload admission.
new_case ssh_capacity
index=1
while [ "$index" -le 32 ]; do
	seed "$(printf '%032x' "$index")" ssh terminal succeeded ''
	index=$((index + 1))
done
upload
success 'SSH journals consumed upload capacity'

# Activation has the operator allowance, and exhaustion never reaches the App.
new_case activate_capacity
index=1
while [ "$index" -le 32 ]; do
	seed "$(printf '%032x' "$index")" activate terminal succeeded "$OLD"
	v3 "$(printf '%032x' "$index")" '{"mode":"activate","size":0,"sha256":"","version":"v100"}'
	index=$((index + 1))
done
activation
invoke activate "$ID" demo v100
failure 'activate journal cap not enforced'
grep -q 'deployment journal capacity exhausted' "$world/err" || fail 'activation capacity refusal changed'
[ ! -e "$journal" ] || fail 'full capacity admitted an activation'
no_replace

new_case upload_capacity
index=1
while [ "$index" -le 256 ]; do
	seed "$(printf '%032x' "$index")" upload terminal succeeded ''
	index=$((index + 1))
done
upload
failure 'upload journal cap not enforced'
no_replace
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo
success 'upload journals consumed SSH capacity'
# Admin releases terminal receipt slots at exactly one hour, not one second later.
for age in 3599 3600; do
	new_case "upload_retention_$age"
	old_id=$(printf '%032x' 1)
	retention_now=$NOW
	NOW=$((retention_now - age))
	seed "$old_id" upload terminal succeeded ''
	NOW=$retention_now
	index=2
	while [ "$index" -le 256 ]; do
		seed "$(printf '%032x' "$index")" upload terminal succeeded ''
		index=$((index + 1))
	done
	upload
	old_journal=$world/var/lib/ajo-ops/deploy/journals/$old_id.json
	old_receipt=$world/var/lib/ajo-ops/deploy/results/$old_id.tsv
	if [ "$age" -eq 3600 ]; then
		success 'the exact one-hour boundary did not release upload capacity'
		state_is succeeded ready
		[ -f "$receipt" ] || fail 'admitted upload has no receipt'
		[ ! -e "$old_journal" ] && [ ! -e "$old_receipt" ] || fail 'expired terminal journal or receipt was retained'
	else
		failure 'upload capacity was released before one hour'
		no_replace
		[ ! -e "$journal" ] && [ ! -e "$receipt" ] || fail 'full capacity admitted a new upload'
		[ -f "$old_journal" ] && [ -f "$old_receipt" ] || fail 'terminal result disappeared before its retention boundary'
	fi
	index=2
	while [ "$index" -le 256 ]; do
		retained_id=$(printf '%032x' "$index")
		[ -f "$world/var/lib/ajo-ops/deploy/journals/$retained_id.json" ] &&
			[ -f "$world/var/lib/ajo-ops/deploy/results/$retained_id.tsv" ] || fail 'retention removed a recent result'
		index=$((index + 1))
	done
done

new_case config_success
existing
invoke config "$ID" demo
success 'configuration replacement failed'
state_is succeeded ready
[ "$(cat "$world/container")" = "$OLD" ] || fail 'configuration changed immutable image'
[ "$(cat "$world/environment")" = candidate ] || fail 'candidate environment missing'
[ "$(cat "$world/launched-ops")" = '' ] || fail 'config acquired an operations capability'
! grep -Eq '^(app-import |port-claim |app-vhost |podman (load|tag|rmi|images|unshare))' "$world/calls" || fail 'config used archive/deploy preparation'
[ ! -e "$world/before-environment" ] || fail 'confirmed operation retained secret copy'
invoke config "$ID" demo
success 'config replay failed after payload deletion'
[ "$(grep -c '^app-env prepare ' "$world/calls")" = 1 ] || fail 'config replay consumed payload again'
[ "$(grep -c '^app-launch ' "$world/calls")" = 1 ] || fail 'config replay launched again'

for target in admin host ops bkp backup preview.demo staging.demo; do
	new_case "config-protected-$target"
	invoke config "$ID" "$target"
	failure 'protected configuration target accepted'
	no_replace
done
for fault in stopped env-invalid; do
	new_case "config-$fault"
	existing; : > "$world/$fault"
	invoke config "$ID" demo
	failure 'invalid configuration target replaced'
	no_replace
	[ "$(cat "$world/environment")" = before ] || fail 'refused config changed environment'
done
for protected_mount in /var/lib/ajo-ops/requests /var/lib/ajo-bkp /var/lib/ajo-data; do
	new_case "config-mount-$(printf '%s' "$protected_mount" | tr / -)"
	existing
	printf '%s\n' "$world$protected_mount" > "$world/mounts"
	invoke config "$ID" demo
	failure 'privileged App configuration accepted'
	no_replace
done
new_case config_host_port
existing
sed 's/port\tdemo\t8081/port\tdemo\t8080/' "$world/var/lib/ajo-state/ports/ports.tsv" > "$world/ports"
mv "$world/ports" "$world/var/lib/ajo-state/ports/ports.tsv"
invoke config "$ID" demo
failure 'port8080 configuration accepted'
no_replace

for fault in env-install-fails launch-fails not-ready env-verify-fails; do
	new_case "config-$fault"
	existing; : > "$world/$fault"
	invoke config "$ID" demo
	failure 'failed configuration reported success'
	state_is failed previous_restored
	[ "$(cat "$world/environment")" = before ] || fail 'failed config did not restore env before image'
	[ "$(cat "$world/container")" = "$OLD" ] || fail 'failed config did not restore immutable image'
done

for fault in env-restore-fails rollback-fails old-not-ready env-restored-fails; do
	new_case "config-recovery-$fault"
	existing; : > "$world/not-ready"; : > "$world/$fault"
	invoke config "$ID" demo
	failure 'unconfirmed rollback reported success'
	jq -e '.phase == "replacing" and .state == "running" and .environment == true' "$journal" >/dev/null || fail 'unconfirmed rollback became terminal'
	[ -f "$world/before-environment" ] || fail 'unconfirmed rollback lost undo'
	cp "$world/calls" "$world/before-recover-calls"
	invoke recover
	failure 'recovery ignored persistent rollback failure'
	jq -e '.phase == "replacing" and .state == "running"' "$journal" >/dev/null || fail 'failed recovery cleared journal'
	if [ "$fault" = env-restore-fails ]; then
		[ "$(grep -c '^app-launch ' "$world/calls")" = 1 ] || fail 'previous image launched before env was restored'
	fi
	rm "$world/$fault"
	invoke recover
	success 'repaired rollback was not recoverable'
	state_is interrupted previous_restored
	[ "$(cat "$world/environment")" = before ] && [ "$(cat "$world/container")" = "$OLD" ] || fail 'recovery pair mismatch'
done

new_case config_unpublished_terminal
existing; : > "$world/fail-config-receipt"
invoke config "$ID" demo
failure 'unpublished config terminal reported confirmed'
state_is succeeded ready
[ -f "$world/before-environment" ] || fail 'unpublished terminal lost cleanup ownership'
[ "$(cat "$world/environment")" = candidate ] || fail 'unpublished terminal guessed rollback'
rm "$world/fail-config-receipt"
invoke config "$ID" demo
success 'terminal config could not be republished'
[ "$(grep -c '^app-launch ' "$world/calls")" = 1 ] || fail 'receipt repair relaunched candidate'
[ ! -e "$world/before-environment" ] || fail 'confirmed receipt left private snapshot'

new_case legacy_applied_commit_recovery
existing; : > "$world/legacy"; : > "$world/env-applied-fails"
invoke config "$ID" demo
failure 'failed applied snapshot commit reported success'
jq -e '.phase == "ready" and .state == "running" and .held != ""' "$journal" >/dev/null || fail 'failed applied commit lost ready recovery state'
[ -f "$world/held-container" ] || fail 'failed applied commit discarded legacy rollback container'
rm "$world/env-applied-fails"
invoke recover
success 'ready applied snapshot commit did not recover'
state_is succeeded ready
[ ! -e "$world/held-container" ] || fail 'recovered applied commit retained legacy container'

new_case legacy_bootstrap_success
existing; : > "$world/legacy"
invoke config "$ID" demo
success 'legacy bootstrap failed'
state_is succeeded ready
[ ! -e "$world/held-container" ] || fail 'verified bootstrap retained the old container'
jq -e '.schema == "ajo.deploy.journal/v3" and .legacy == true and .held == "" and .cleaned == true' "$journal" >/dev/null || fail 'legacy success journal not cleaned'

new_case legacy_bootstrap_hold_failure
existing; : > "$world/legacy"; : > "$world/legacy-stop-fails-once"
invoke config "$ID" demo
failure 'failed legacy hold reported success'
state_is failed legacy_restored
[ -f "$world/container" ] && [ ! -e "$world/held-container" ] || fail 'hold failure did not restore opaque container'

new_case legacy_bootstrap_unpublished
existing; : > "$world/legacy"; : > "$world/fail-config-receipt"
invoke config "$ID" demo
failure 'unpublished legacy success reported confirmed'
jq -e '.state == "succeeded" and .phase == "terminal" and .held != "" and .cleaned == false' "$journal" >/dev/null || fail 'legacy hold lost before terminal publication'
[ -f "$world/held-container" ] || fail 'unpublished terminal discarded legacy hold early'
rm "$world/fail-config-receipt"
invoke config "$ID" demo
success 'legacy terminal could not finish publication and cleanup'
[ ! -e "$world/held-container" ] || fail 'published terminal retained legacy hold'

new_case legacy_bootstrap_rollback
existing; : > "$world/legacy"; : > "$world/not-ready"
invoke config "$ID" demo
failure 'unready legacy bootstrap reported success'
state_is failed legacy_restored
[ -f "$world/container" ] && [ ! -e "$world/held-container" ] || fail 'legacy rollback did not restore opaque container'
[ "$(cat "$world/environment")" = candidate ] || fail 'legacy rollback erased desired host configuration'
jq -e '.legacy == true and .held == "" and .cleaned == true' "$journal" >/dev/null || fail 'legacy rollback journal not recoverable'
[ "$(grep -c '^app-resume demo$' "$world/calls")" = 1 ] || fail 'legacy rollback bypassed the prepared resume seam'
! grep -Eq '^podman start([[:space:]]|$)' "$world/calls" || fail 'legacy rollback called podman start directly'

new_case legacy_bootstrap_resume_retry
existing; : > "$world/legacy"; : > "$world/not-ready"; : > "$world/resume-fails"
invoke config "$ID" demo
failure 'failed prepared legacy resume reported success'
jq -e '.phase == "replacing" and .state == "running" and .detail == "rollback_legacy_start_failed" and .held != ""' "$journal" >/dev/null || fail 'failed prepared resume lost recoverable state'
[ -f "$world/container" ] && [ -f "$world/stopped" ] || fail 'failed prepared resume lost stopped restored App'
rm "$world/not-ready" "$world/resume-fails"
invoke recover
success 'prepared legacy resume was not retryable'
state_is interrupted legacy_restored
[ ! -e "$world/stopped" ] && [ ! -e "$world/held-container" ] || fail 'retry left legacy container stopped or held'
[ "$(grep -c '^app-resume demo$' "$world/calls")" = 2 ] || fail 'legacy recovery did not retry the prepared resume seam'
! grep -Eq '^podman start([[:space:]]|$)' "$world/calls" || fail 'legacy recovery called podman start directly'

printf '[ajo] app-deploy host contract tests passed\n'
