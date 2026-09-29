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
# The environment kind app-deploy names must match the request: prepare runs
# before the journal exists, check and install read its durable mode.
kind() {
	kind_mode=$(cat "$world/request-mode")
	[ "$1" = prepare ] || kind_mode=$(jq -r .mode "$journal")
	kind_expected=deploy
	[ "$kind_mode" != config ] || kind_expected=config
	[ "$2" = "$kind_expected" ] || bad 'environment kind does not match the request'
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
			"$world/var/lib/ajo-ops/results/.new."*)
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
		if jq -e '.mode == "config"' "$journal" >/dev/null &&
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
				kind prepare "$4"
				[ ! -e "$world/env-invalid" ] || exit 1
				[ ! -e "$world/url-not-served" ] || exit 2
				cp "$world/environment" "$world/before-environment"
				;;
			check)
				kind check "$4"
				[ "$(cat "$world/environment")" = before ]
				;;
			install)
				kind install "$4"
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
			applied)
				# A stored configuration has no container to run it.
				{ [ -f "$world/container" ] || jq -e '.mode == "config" and .previous == ""' "$journal" >/dev/null; } &&
					[ "$(cat "$world/environment")" = candidate ] && [ ! -e "$world/env-applied-fails" ]
				;;
			missing)
				[ "$2" = "$ID" ] && [ "$3" = demo ] && [ "$4" = "$work/required" ] && [ -f "$work/required" ] &&
					[ "$5" = "$work/defaults" ] && [ -f "$work/defaults" ] ||
					bad 'required names read from another request or workspace'
				persisted prepared
				[ ! -f "$world/missing" ] || cat "$world/missing"
				;;
			restored) [ "$(cat "$world/environment")" = before ] && [ ! -e "$world/env-restored-fails" ] ;;
			project) : ;;
			discard)
				jq -e '.phase == "terminal"' "$journal" >/dev/null || bad 'private snapshot discarded before terminal'
				rm -f "$world/before-environment"
				;;
			*) bad 'unknown environment file operation' ;;
		esac
		;;
	app-domain)
		closed_lock
		# Deployment settles domain work and refreshes the App's origin
		# manifest, whose first origin is its URL; it never probes the candidate.
		case $* in
			reconcile) ;;
			'origins demo') [ ! -e "$world/origins-fail" ] || exit 1; printf 'https://demo.panel.test\n' ;;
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
	port)
		closed_lock
		[ "$1" = claim ] || bad 'unexpected port verb'
		printf '%s\n' "$(cat "$world/port")"
		;;
	app-import)
		closed_lock
		persisted prepared
		: > "$world/import-alive"
		case $1 in
			normalize)
				# Both sources bind the journaled size and digest of what they copy.
				[ "$#" -eq 7 ] && [ "$2" = "$(jq -r .mode "$journal")" ] && [ "$3" = "$ID" ] &&
					[ "$4" = demo ] && [ "$7" = "v$NOW" ] || bad 'import tuple changed'
				if [ "$2" = ssh ]; then
					archive=$world/tmp/ajo-ssh-deploy-$ID.oci
					[ "$5" = "$(stat -c %s "$archive")" ] &&
						[ "$6" = "$(sha256sum "$archive" | cut -d ' ' -f 1)" ] || bad 'SSH archive tuple changed'
				else
					[ "$5" = 524288 ] && [ "$6" = "$DIGEST" ] || bad 'upload tuple changed'
				fi
				mkdir -p "$work"
				printf '%s\n' "$NEW" > "$work/image"
				printf 'normalized fixture\n' > "$work/normalized.oci"
				printf 'NODE_ENV\nAPP_URL\nMAIL_URL\n' > "$work/required"
				printf 'NODE_ENV\n' > "$work/defaults"
				[ ! -e "$world/import-fails" ] || exit 1
				[ ! -e "$world/image-refused" ] || exit 3
				;;
			load)
				[ "$#" -eq 1 ] || bad 'load takes no tuple'
				[ -f "$work/normalized.oci" ] || bad 'load precedes normalization'
				[ ! -e "$world/load-fails" ] || exit 1
				printf '%s\n' "$NEW" > "$world/loaded"
				printf 'Getting image source signatures\n' >&2
				printf 'Loaded image: localhost/demo:v%s\n' "$NOW"
				;;
			*) bad 'unknown importer mode' ;;
		esac
		;;
	app-launch)
		closed_lock
		persisted replacing
		[ ! -e "$world/import-alive" ] || bad 'launch before importer drain'
		[ "$1" = demo ] || bad 'foreign App launched'
		case $2 in
			"localhost/demo:v$NOW" | localhost/demo:v100)
				# Conmon appends the candidate's output to the App's one log.
				if [ -f "$world/candidate-log" ]; then
					cat "$world/candidate-log" >> "$world/var/lib/ajo-logs/demo/ctr.log"
				fi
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
		# podman run -d prints the new container's ID.
		printf '%s\n' "$(cat "$world/container")"
		;;
	app-vhost)
		closed_lock
		[ -e "$world/answered" ] || bad 'vhost published before readiness'
		persisted replacing
		[ ! -e "$world/vhost-fails" ] || exit 1
		printf 'app-vhost: demo.panel.test -> 127.0.0.1:8081\n'
		printf 'preview-link: https://demo.panel.test/?preview=PRIVATE_PREVIEW_FIXTURE\n'
		;;
	renew-cert)
		closed_lock
		# The generated name's certificate is requested once the App is live
		# over HTTP; a pending one is the name's row in the certs projection.
		[ "$*" = demo.panel.test ] || bad 'certificate requested for another name'
		grep -q '^app-vhost ' "$world/calls" || bad 'certificate requested before ingress'
		persisted ready
		jq -e '.https == "pending renewal_interrupted"' "$journal" >/dev/null ||
			bad 'readiness was saved without the HTTPS state of an interruption'
		printf '[ajo] fixture acme output\n' >&2
		if [ -e "$world/cert-interrupt" ]; then kill -TERM "$PPID"; exit 0; fi
		if [ -e "$world/cert-pending" ]; then
			printf 'schema\tajo.certs.state/v1\ngenerated\t%s\nresult\tready\nreason\t\ncert\tdemo.panel.test\tfailed\tname_unreachable\n' \
				"$NOW" > "$world/var/lib/ajo-state/certs/certs.tsv"
			exit 1
		fi
		;;
	projections) closed_lock ;;
	podman)
		closed_lock
		case "$1 $2" in
			'container exists')
				if [ -e "$world/exists-error" ]; then
					rm -f "$world/exists-error"; exit 125
				fi
				[ "$3" = demo ] || bad 'foreign container existence query'
				[ -f "$world/container" ]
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
			'rm -f')
				[ "$3" = demo ] || bad 'foreign container removed'
				persisted replacing; rm -f "$world/container"
				if [ -e "$world/rm-fails-once" ]; then
					rm -f "$world/rm-fails-once"; exit 125
				fi
				printf 'demo\n'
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
					localhost/demo:v102 | localhost/demo:v101 | localhost/demo:v100) ;;
					*) bad 'retention removed a retained or foreign tag' ;;
				esac
				printf 'Untagged: %s\n' "$2"
				;;
			*) bad "unexpected Podman command: $*" ;;
		esac
		;;
	logger)
		[ "$*" = '-t app-deploy' ] || bad 'unexpected syslog tag'
		[ ! -e "$world/syslog-fails" ] || exit 1
		cat >> "$world/syslog"
		;;
	*) bad "unknown mock $command_name" ;;
esac
MOCK
chmod 0755 "$work/mock"
# The private environment functions the supervisor sources, each one a recorded
# call into the mock's environment model.
cat > "$work/app-env" <<'ENV'
env_mock() { "$AJO_TEST_WORLD/env/app-env" "$@"; }
env_open() { [ "$(id -u)" = 1000 ]; }
env_sweep() { env_mock sweep; }
env_prepare() { env_mock prepare "$@" && env_deadline=$((NOW + 120)); }
env_check() { env_mock check "$@"; }
env_install() { env_mock install "$@"; }
env_restore() { env_mock restore "$@"; }
env_verify() { env_mock verify "$@"; }
env_restored() { env_mock restored "$@"; }
env_applied() { env_mock applied "$@"; }
env_project() { env_mock project "$@"; }
env_discard() { env_mock discard "$@"; }
env_missing() { env_mock missing "$@"; }
ENV

new_case() {
	world=$work/$1
	mkdir -p "$world/bin" "$world/lib" "$world/env" "$world/tmp" "$world/etc" "$world/var/lib/ajo-ops/deploy/journals" \
		"$world/var/lib/ajo-ops/results" "$world/var/lib/ajo-state/ports" "$world/var/lib/ajo-state/certs" \
		"$world/var/lib/ajo-deploy"
	for command_name in id date sleep timeout doas sync wget podman logger; do
		ln -s "$work/mock" "$world/bin/$command_name"
	done
	for command_name in app-domain app-boundary app-import port app-launch app-vhost renew-cert projections; do
		ln -s "$work/mock" "$world/lib/$command_name"
	done
	ln -s "$work/mock" "$world/env/app-env"
	cp "$work/app-env" "$world/lib/app-env"
	# All fixed state and executable roots are relocated in this private copy.
	sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/hostname|$world/etc/hostname|g" \
		-e "s|/usr/local/libexec/ajo|$world/lib|g" -e "s|/bin/busybox logger|logger|g" \
		-e "s|/tmp/ajo-ssh-deploy-|$world/tmp/ajo-ssh-deploy-|g" \
		"$subject" > "$world/app-deploy"
	sed -e "s|/var/lib/|$world/var/lib/|g" "$root/src/guest/lib.sh" > "$world/lib/lib.sh"
	chmod 0755 "$world/app-deploy"
	printf 'panel.test\n' > "$world/etc/hostname"
	printf '8081\n' > "$world/port"
	printf 'schema\tajo.ports.state/v1\ngenerated\t%s\nresult\tready\nreason\t\nport\tadmin\t8080\nport\tdemo\t8081\n' \
		"$NOW" > "$world/var/lib/ajo-state/ports/ports.tsv"
	: > "$world/calls"
	: > "$world/syslog"
	: > "$world/mounts"
	printf 'before\n' > "$world/environment"
	AJO_TEST_WORLD=$world
	export AJO_TEST_WORLD
	journal=$world/var/lib/ajo-ops/deploy/journals/$ID.json
	receipt=$world/var/lib/ajo-ops/results/deploy.$ID.json
}
invoke() {
	invoke_status=0
	printf '%s\n' "$1" > "$world/request-mode"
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
		'{schema:"ajo.deploy.journal/v6",id:$id,mode:$mode,target:"demo",size:524288,
		sha256:$sha,deadline:$deadline,version:"v1789387200",previous:$previous,
		ops:"",previous_ops:"",phase:$phase,state:$state,detail:"accepted",url:"https://demo.panel.test",https:"",generated:$generated,
		finished:$finished,environment:($phase == "replacing" or $phase == "ready"),cleaned:($state != "running")}' \
		> "$world/var/lib/ajo-ops/deploy/journals/$seed_id.json"
	printf '%s\n' "$seed_phase" > "$world/durable-phase"
}
# Override fields of a seeded journal.
amend() {
	amend_file=$world/var/lib/ajo-ops/deploy/journals/$1.json
	jq --argjson fields "$2" '. + $fields' "$amend_file" > "$world/seeded"
	mv "$world/seeded" "$amend_file"
}

new_case success
existing
upload
success 'ready upload failed'
state_is succeeded ready
[ "$(cat "$world/container")" = "$NEW" ] || fail 'candidate not running'
[ "$(stat -c %a "$journal")" = 600 ] && [ "$(stat -c %a "$receipt")" = 644 ] ||
	fail 'journal/receipt modes changed'
jq -e --arg id "$ID" --arg version "v$NOW" --argjson now "$NOW" 'keys == ["detail","generated","https","id","kind",
	"schema","state","target","url","version"] and .schema == "ajo.receipt/v1" and .kind == "deploy" and .id == $id and
	.target == "demo" and .state == "succeeded" and .detail == "ready" and .version == $version and
	.url == "https://demo.panel.test" and .https == "ready" and .generated == $now' "$receipt" >/dev/null ||
	fail 'the upload receipt does not carry its settled outcome, URL and HTTPS state'
[ "$(cat "$world/out")" = "$(printf 'app-deploy: url https://demo.panel.test\napp-deploy: https ready\napp-deploy: succeeded ready v%s' "$NOW")" ] ||
	fail 'success did not print the URL and HTTPS state before its outcome line'
[ ! -s "$world/err" ] || fail 'a successful upload printed helper output'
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
grep -qx 'app-deploy: url https://demo.panel.test' "$world/out" || fail 'replay lost the URL'
grep -qx 'app-deploy: https ready' "$world/out" || fail 'replay lost the HTTPS state'
[ "$(grep -c '^renew-cert ' "$world/calls")" -eq 1 ] || fail 'replay requested the certificate again'
[ "$(grep -c '^app-import ' "$world/calls")" -eq 2 ] || fail 'replay repeated import'
cp "$journal" "$world/bound.json"
invoke upload "$ID" other 524288 "$DIGEST" "$((NOW + 120))"
failure 'foreign replay tuple accepted'
cmp -s "$journal" "$world/bound.json" || fail 'foreign replay rewrote binding'

# A certificate that cannot be issued yet never fails the deployment: the App
# is live over HTTP and the result says why HTTPS is pending.
new_case https_pending
existing; : > "$world/cert-pending"
upload
success 'a pending certificate failed the deployment'
state_is succeeded ready
jq -e '.https == "pending name_unreachable"' "$journal" "$receipt" >/dev/null ||
	fail 'the pending certificate reason was not recorded'
grep -qx 'app-deploy: https pending name_unreachable' "$world/out" || fail 'the pending HTTPS state was not printed'

# An interruption while the certificate is requested still settles the live
# App as a success, and its HTTPS state says the request never answered.
new_case https_interrupted
existing; : > "$world/cert-interrupt"
upload
[ "$invoke_status" -eq 143 ] || fail 'the interrupted deployment did not report its signal'
state_is succeeded ready
jq -e '.https == "pending renewal_interrupted"' "$journal" "$receipt" >/dev/null ||
	fail 'an interrupted certificate request left no HTTPS state'

new_case inadmissible
long=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
for name in a.staging.demo "$long" "staging.$long"; do
	for mode in upload config; do
		if [ "$mode" = upload ]; then invoke upload "$ID" "$name" 524288 "$DIGEST" "$((NOW + 120))"
		else invoke config "$ID" "$name"; fi
		failure "inadmissible $mode request for $name accepted"
		grep -q 'invalid request identity' "$world/err" || fail "inadmissible $mode request for $name was not refused by identity"
	done
done
[ -z "$(ls -A "$world/var/lib/ajo-ops/deploy/journals")" ] || fail 'inadmissible request wrote a journal'
! grep -Eq '^(podman|port claim) ' "$world/calls" || fail 'inadmissible request reached Podman or the port claim'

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

# Memory, not the port range, bounds the Apps: a claim past the first twenty
# ports deploys, and one past the range is refused.
new_case wide_port
printf '9079\n' > "$world/port"
upload
success 'a claim on the last port was refused'
grep -qx 'app-vhost demo 9079' "$world/calls" || fail 'the App on the last port has no vhost'

new_case past_range
printf '9080\n' > "$world/port"
upload
failure 'a claim past the range deployed'
state_is refused port_invalid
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

# An APP_URL the host does not serve for the App is refused by name before
# anything replaces it, and a refused receipt carries no URL.
new_case url_not_served
existing; : > "$world/url-not-served"
upload
failure 'an unserved APP_URL was deployed'
state_is refused app_url_not_served
no_replace
jq -e 'has("url") | not' "$receipt" >/dev/null || fail 'a refused receipt carried a URL'
# A required name that neither the platform nor the candidate supplies is
# refused by name before the image is loaded or anything replaced; values
# never appear, and the environment stays as it was.
for mode in upload ssh; do
	new_case "env-missing-$mode"
	existing; printf 'MAIL_TOKEN MAIL_URL\n' > "$world/missing"
	if [ "$mode" = upload ]; then upload; else
		printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
		invoke ssh "$ID" demo
	fi
	failure "a $mode deployment missing required names was accepted"
	state_is refused env_missing
	! grep -Eq '^(app-import load|app-launch |podman (rm|load|tag) )' "$world/calls" ||
		fail "a $mode image missing required names was loaded or replaced the App"
	[ "$(cat "$world/environment")" = before ] || fail "a $mode refusal changed the environment"
	[ "$(cat "$world/out")" = "$(printf 'app-deploy: missing MAIL_TOKEN MAIL_URL\napp-deploy: refused env_missing v%s' "$NOW")" ] ||
		fail "the $mode refusal did not name the missing names before its outcome"
done
new_case env-supplied
existing; : > "$world/missing"
upload
success 'a deployment with every required name was refused'
grep -q '^app-env missing ' "$world/calls" || fail 'the required names were not checked'

new_case origins_unavailable
existing; : > "$world/origins-fail"
upload
failure 'an unavailable origin manifest was deployed'
state_is refused origins_unavailable
no_replace
! grep -q '^app-env prepare ' "$world/calls" || fail 'the environment was prepared without a current manifest'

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

for fault in launch-fails not-ready rm-fails-once vhost-fails; do
	new_case "$fault"
	existing; : > "$world/$fault"
	upload
	failure 'failed replacement reported success'
	state_is failed previous_restored
	[ "$(cat "$world/container")" = "$OLD" ] || fail 'old immutable image not restored'
	grep -q "^app-launch demo $OLD" "$world/calls" || fail 'rollback did not use recorded ID'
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
	receipt=$world/var/lib/ajo-ops/results/deploy.$ID.json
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
	printf 'candidate\n' > "$world/environment"; printf 'before\n' > "$world/before-environment"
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
	printf 'upload\n' > "$world/request-mode"
	PATH=$world/bin:$real_path /bin/busybox timeout 20 sh "$world/app-deploy" \
		upload "$ID" demo 524288 "$DIGEST" "$((NOW + 120))" \
		8>&- > "$world/out" 2> "$world/err" &
	waiter=$!
	/bin/busybox sleep 0.1
	[ ! -e "$journal" ] || fail 'concurrent deploy passed shared lock'
	flock -u 8
	wait "$waiter" || { cat "$world/err" >&2; fail 'waiting deploy failed after unlock'; }
)

# An SSH archive takes the upload's import path: the bounded normalizer checks
# the image, then the loader moves it into the shared store.
new_case ssh
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo --ops
success 'trusted SSH path failed'
[ "$(grep '^app-import ' "$world/calls" | cut -d ' ' -f 2-3)" = "$(printf 'normalize ssh\nload')" ] ||
	fail 'SSH archive bypassed the image import'
grep -qx 'app-boundary floor import' "$world/calls" || fail 'SSH import skipped the import storage reserve'
[ "$(cat "$world/container")" = "$NEW" ] || fail 'SSH candidate is not the imported image'
[ "$(cat "$world/launched-ops")" = --ops ] || fail 'SSH capability assertion lost'
[ ! -e "$world/tmp/ajo-ssh-deploy-$ID.oci" ] || fail 'SSH staging archive survived'
# The operator's SSH stream carries only app-deploy's lines and a preview's
# link; the helpers' own words go to syslog, which never sees the link.
[ "$(cat "$world/out")" = "$(printf 'preview-link: https://demo.panel.test/?preview=PRIVATE_PREVIEW_FIXTURE\napp-deploy: url https://demo.panel.test\napp-deploy: https ready\napp-deploy: succeeded ready v%s' "$NOW")" ] ||
	{ cat "$world/out" >&2; fail 'SSH output carried more than the preview link and the outcome'; }
[ ! -s "$world/err" ] || { cat "$world/err" >&2; fail 'a successful SSH deployment printed helper output'; }
[ "$(cat "$world/syslog")" = "$(printf 'Getting image source signatures\nLoaded image: localhost/demo:v%s\n%s\n[ajo] fixture acme output\nUntagged: localhost/demo:v102\nUntagged: localhost/demo:v101\nUntagged: localhost/demo:v100' "$NOW" "$NEW")" ] ||
	{ cat "$world/syslog" >&2; fail 'helper output did not reach syslog'; }
# Output syslog refuses leaves a warning line, which kit deploy shows after a
# success too.
new_case ssh-syslog
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
: > "$world/syslog-fails"
invoke ssh "$ID" demo --ops
success 'a refused syslog failed the SSH deployment'
if ! grep -Fqx '[ajo] [warning] app-deploy: cannot write helper output to syslog' "$world/err" ||
	grep -Fqvx '[ajo] [warning] app-deploy: cannot write helper output to syslog' "$world/err"
then
	cat "$world/err" >&2
	fail 'a refused syslog did not leave only warning lines'
fi
# A failed SSH candidate shows the operator its own output before rollback:
# the first engine error and the last 20 lines, from its launch on, as
# printable text, with partial records joined and each line bounded. Neither
# the previous container's lines nor App output in upload mode, receipts or
# journals.
long=$(printf '%600s' '' | tr ' ' x)
candidate_log() {
	mkdir -p "$world/var/lib/ajo-logs/demo"
	printf '2026-09-27T12:00:00.000000000+00:00 stderr F [ajo] [error] previous container\n' > "$world/var/lib/ajo-logs/demo/ctr.log"
	{
		printf '2026-09-27T12:00:01.000000000+00:00 stdout F starting\n'
		printf '2026-09-27T12:00:01.100000000+00:00 stderr P [ajo] [error] \n'
		printf '2026-09-27T12:00:01.100000000+00:00 stderr F Error: Invalid APP_URL\n'
		index=1
		while [ "$index" -le 24 ]; do
			printf '2026-09-27T12:00:02.000000000+00:00 stderr F trace %s \033]52;c;AAAA\007\n' "$index"
			index=$((index + 1))
		done
		printf '2026-09-27T12:00:03.000000000+00:00 stdout F %s\n' "$long"
	} > "$world/candidate-log"
	: > "$world/not-ready"
}
new_case ssh_cause
existing; candidate_log
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo
failure 'unready SSH candidate succeeded'
state_is failed previous_restored
{
	printf 'app-deploy: cause [ajo] [error] Error: Invalid APP_URL\n'
	index=6
	while [ "$index" -le 24 ]; do
		printf 'app-deploy: log trace %s ?]52;c;AAAA?\n' "$index"
		index=$((index + 1))
	done
	printf 'app-deploy: log %.512s\n' "$long"
} > "$world/expected-cause"
cmp -s "$world/err" "$world/expected-cause" || { cat "$world/err" >&2; fail 'SSH failure did not show the candidate cause and log tail'; }
! grep -q 'previous container' "$world/err" || fail 'the previous container log reached the candidate cause'
grep -qx 'app-deploy: failed previous_restored v'"$NOW" "$world/out" || fail 'the SSH outcome line changed'
! grep -q -e 'app-deploy: url' -e 'app-deploy: https' "$world/out" || fail 'a failed deployment printed a URL or HTTPS state'
! grep -q '^renew-cert ' "$world/calls" || fail 'a failed deployment requested a certificate'
new_case upload_cause
existing; candidate_log
upload
failure 'unready upload candidate succeeded'
state_is failed previous_restored
! grep -q -e 'Invalid APP_URL' -e trace "$world/out" "$world/err" "$receipt" "$journal" ||
	fail 'App output left the operator SSH stream'

# The first App over SSH on a fresh host, through the real port registry,
# claims past the admin's host port and gets its own vhost.
new_case first_ssh_app
rm "$world/lib/port" "$world/var/lib/ajo-state/ports/ports.tsv"
sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/usr/local/libexec/ajo|$world/lib|g" \
	"$root/src/guest/port.sh" > "$world/lib/port"
chmod 0755 "$world/lib/port"
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo
success 'the first SSH App failed'
state_is succeeded ready
[ "$(awk -F '\t' '$1 == "port" { print $2, $3 }' "$world/var/lib/ajo-state/ports/ports.tsv")" = 'demo 8081' ] ||
	fail 'the first SSH App did not claim past the host port'
grep -qx 'app-vhost demo 8081' "$world/calls" || fail 'the first SSH App has no vhost'
# An image the normalizer refuses (not linux/amd64, or not USER 1000:1000)
# never loads or launches.
new_case ssh_image_refused
existing; : > "$world/image-refused"
printf 'root image fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo
failure 'refused SSH image deployed'
state_is failed import_invalid
[ "$(grep -c '^app-import ' "$world/calls")" -eq 1 ] || fail 'refused SSH image reached the loader'
! grep -Eq '^(app-launch |podman rm )' "$world/calls" || fail 'refused SSH image replaced the App'
[ "$(cat "$world/container")" = "$OLD" ] || fail 'refused SSH image changed the running App'
[ ! -e "$world/tmp/ajo-ssh-deploy-$ID.oci" ] || fail 'refused SSH archive survived'
# Over the upload bound, an SSH archive is refused before anything reads it.
new_case ssh_oversize
truncate -s 134217729 "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" demo
failure 'oversized SSH archive accepted'
grep -q 'over 128 MiB' "$world/err" || fail 'oversized SSH archive refused for the wrong reason'
[ ! -e "$journal" ] || fail 'oversized SSH archive was journaled'
no_replace
# The operator capability never reaches an environment, even from a hand-run helper.
new_case ssh_environment_ops
printf 'trusted SSH fixture\n' > "$world/tmp/ajo-ssh-deploy-$ID.oci"
invoke ssh "$ID" staging.demo --ops
failure 'an environment received the operator capability'
grep -q 'never carries --ops' "$world/err" || fail 'environment capability refused for the wrong reason'
[ ! -e "$journal" ] || fail 'environment capability request was journaled'
no_replace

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
	amend "$ID" "$(jq -n --arg ops "$candidate_ops" --arg previous_ops "$previous_ops" \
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

# Activation replaces an App, running or stopped, with a stored version of
# itself through the same journal, verified launch and rollback, and never
# with a capability.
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
! grep -q '^renew-cert ' "$world/calls" || fail 'activation requested a certificate for a served name'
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
# A running App is replaced only after the replacing checkpoint, as a deploy
# replaces it, and a failed candidate brings its previous image back.
new_case activate_running
activation; rm "$world/stopped"
invoke activate "$ID" demo v100
success 'running App activation failed'
state_is succeeded ready
grep -qx 'podman rm -f demo' "$world/calls" || fail 'running App was not replaced'
grep -qx 'app-launch demo localhost/demo:v100' "$world/calls" || fail 'running App did not launch the stored version'
[ "$(cat "$world/container")" = "$NEW" ] || fail 'running App does not run the activated version'
new_case activate_running_rollback
activation; rm "$world/stopped"; : > "$world/not-ready"
invoke activate "$ID" demo v100
failure 'unready activation of a running App succeeded'
state_is failed previous_restored
grep -qx "app-launch demo $OLD" "$world/calls" || fail 'running App activation did not restore the immutable previous image'
[ "$(cat "$world/container")" = "$OLD" ] || fail 'running App does not run its previous image after rollback'
[ "$(cat "$world/environment")" = before ] || fail 'running App rollback kept the candidate environment'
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
	amend "$(printf '%032x' "$index")" '{"mode":"activate","size":0,"sha256":"","version":"v100"}'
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
	old_receipt=$world/var/lib/ajo-ops/results/deploy.$old_id.json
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
			[ -f "$world/var/lib/ajo-ops/results/deploy.$retained_id.json" ] || fail 'retention removed a recent result'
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
jq -e --arg id "$ID" 'keys == ["detail","generated","id","kind","schema","state","target"] and
	.kind == "config" and .id == $id and .target == "demo" and .state == "succeeded" and .detail == "ready"' \
	"$world/var/lib/ajo-ops/results/config.$ID.json" >/dev/null || fail 'the configuration receipt changed shape'
! grep -Eq '^(app-import |port claim |app-vhost |renew-cert |podman (load|tag|rmi|images|unshare))' "$world/calls" || fail 'config used archive/deploy preparation'
[ ! -e "$world/before-environment" ] || fail 'confirmed operation retained secret copy'
invoke config "$ID" demo
success 'config replay failed after payload deletion'
[ "$(grep -c '^app-env prepare ' "$world/calls")" = 1 ] || fail 'config replay consumed payload again'
[ "$(grep -c '^app-launch ' "$world/calls")" = 1 ] || fail 'config replay launched again'

# A name no container runs stores its configuration for the first
# deployment: the journal covers the file, and nothing is claimed, launched,
# removed or routed.
new_case config_stored
invoke config "$ID" demo
success 'a configuration for a name with no container failed'
state_is succeeded ready
jq -e '.previous == "" and .environment == true' "$journal" >/dev/null || fail 'the stored configuration was not journaled'
[ "$(cat "$world/environment")" = candidate ] || fail 'the stored configuration was not written'
! grep -Eq '^(app-launch |app-import |port |app-vhost |renew-cert |podman (rm|load|inspect))' "$world/calls" ||
	fail 'a stored configuration claimed, launched or replaced something'
grep -q '^app-env project demo$' "$world/calls" || fail 'the stored configuration was not projected'
jq -e '.state == "succeeded" and .detail == "ready"' "$world/var/lib/ajo-ops/results/config.$ID.json" >/dev/null ||
	fail 'the stored configuration receipt is not a success'
new_case config_stored_install_fails
: > "$world/env-install-fails"
invoke config "$ID" demo
failure 'a failed stored configuration reported success'
state_is failed candidate_removed
[ "$(cat "$world/environment")" = before ] || fail 'a failed stored configuration kept its file'
! grep -q '^app-launch ' "$world/calls" || fail 'a failed stored configuration launched something'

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
existing; : > "$world/fail-terminal-receipt"
invoke config "$ID" demo
failure 'unpublished config terminal reported confirmed'
state_is succeeded ready
[ -f "$world/before-environment" ] || fail 'unpublished terminal lost cleanup ownership'
[ "$(cat "$world/environment")" = candidate ] || fail 'unpublished terminal guessed rollback'
rm "$world/fail-terminal-receipt"
invoke config "$ID" demo
success 'terminal config could not be republished'
[ "$(grep -c '^app-launch ' "$world/calls")" = 1 ] || fail 'receipt repair relaunched candidate'
[ ! -e "$world/before-environment" ] || fail 'confirmed receipt left private snapshot'

new_case applied_commit_recovery
existing; : > "$world/env-applied-fails"
invoke config "$ID" demo
failure 'failed applied snapshot commit reported success'
jq -e '.phase == "ready" and .state == "running"' "$journal" >/dev/null || fail 'failed applied commit lost ready recovery state'
rm "$world/env-applied-fails"
invoke recover
success 'ready applied snapshot commit did not recover'
state_is succeeded ready

# Recovery trusts only a whole journal of the current format. An earlier v3
# journal still holding a legacy container, a terminal state in a replacing
# phase, a missing, retyped or extra field, an unknown schema or a record that
# does not parse stops it before any rollback, receipt or snapshot cleanup.
for journal_fault in \
	'.schema = "ajo.deploy.journal/v3" | .phase = "terminal" | .state = "succeeded" | .detail = "ready" |
		.finished = 1789387200 | . + {legacy:true,held:("demo.ajo-legacy-" + .id)}' \
	'.state = "failed" | .detail = "previous_restored" | .finished = 1789387200' \
	'.phase = "terminal"' '.environment = false' 'del(.previous_ops)' '.size = "524288"' '. + {held:""}' \
	'.target = "a.b.demo"' \
	'.url = "http://demo.panel.test"' '.state = "succeeded" | .phase = "terminal" | .detail = "ready" | .finished = 1789387200 | .url = ""' \
	'.https = "pending"' '.schema = "ajo.deploy.journal/v7"' unreadable
do
	new_case "journal-$(printf '%s' "$journal_fault" | cksum | cut -d ' ' -f 1)"
	seed "$ID" upload replacing running "$OLD"
	printf '%s\n' "$NEW" > "$world/container"
	printf 'candidate\n' > "$world/environment"; printf 'before\n' > "$world/before-environment"
	if [ "$journal_fault" = unreadable ]; then printf 'not a journal\n' > "$journal"
	else jq "$journal_fault" "$journal" > "$world/seeded" && mv "$world/seeded" "$journal"; fi
	cp "$journal" "$world/invalid.json"
	invoke recover
	failure 'an earlier, inconsistent or corrupt journal was recovered'
	grep -q 'invalid deployment journal' "$world/err" || fail 'journal corruption did not stop recovery'
	! grep -Eq '^(app-env (restore|applied|discard)|app-launch |podman rm )' "$world/calls" ||
		fail 'an invalid journal drove recovery'
	cmp -s "$journal" "$world/invalid.json" && [ ! -e "$receipt" ] || fail 'an invalid journal was rewritten or published'
	[ "$(cat "$world/container")" = "$NEW" ] && [ -f "$world/before-environment" ] ||
		fail 'an invalid journal changed the App or discarded its rollback'
done

printf '[ajo] app-deploy host contract tests passed\n'
