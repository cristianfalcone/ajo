#!/bin/sh
# One host replacement path for SSH archives, App-scoped verified uploads,
# environment edits and stored-version activation.
# Journals are private operator state; only the bounded result is mounted in admin.
set -eu
LC_ALL=C
export LC_ALL
umask 077
base=/var/lib/ajo-ops/deploy
journals=$base/journals
results=$base/results
workspace=/var/lib/ajo-deploy/work
lib=/usr/local/libexec/ajo
durability_failed=
environment=false
cleaned=false
journal_schema=ajo.deploy.journal/v3

fail() { printf 'app-deploy: %s\n' "$*" >&2; exit 1; }
hold_name() {
	case $1 in
		*.ajo-legacy-*) hold_suffix=${1##*.ajo-legacy-} ;;
		*) return 1 ;;
	esac
	[ "${#hold_suffix}" -eq 32 ] || return 1
	case $hold_suffix in *[!0-9a-f]*) return 1 ;; esac
}
number() { case $1 in '' | *[!0-9]* | 0*) return 1 ;; esac; [ "${#1}" -le 12 ]; }
hex() { case $1 in '' | *[!0-9a-f]*) return 1 ;; esac; [ "${#1}" -eq "$2" ]; }
name() {
	case $1 in '' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) return 1 ;; esac
	hold_name "$1" && return 1
	case ${1#*.} in *.*) return 1 ;; esac
	name_first=${1%%.*}; name_last=${1##*.}
	[ "${#name_first}" -le 32 ] && [ "${#name_last}" -le 32 ]
}
now() { date -u +%s; }
[ "$(id -u)" = 1000 ] || fail 'requires the operator uid'
for directory in "$base" "$journals" "$results"; do
	[ -d "$directory" ] && [ ! -L "$directory" ] || fail 'private state is unavailable'
done
# Related lifecycle callers may pass this same open file description. Podman
# and launchers explicitly close it, so a persistent child cannot retain the lock.
if [ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$base/lock" ]; then
	exec 9> "$base/lock"
fi
flock 9 || fail 'cannot lock deployment state'
# Domain undo owns only ingress; this waiting parent retains deployment order.
doas "$lib/app-domain" reconcile 9>&- || fail 'domain recovery is incomplete'
# An orphaned importer cannot outlive its lock and race the next operation.
doas "$lib/app-boundary" import-finish "$$" 9>&- || fail 'importer recovery is incomplete'

save() {
	stamp=$(now)
	new=$(mktemp "$journals/.new.XXXXXX") || { durability_failed=yes; return 1; }
	if ! jq -n --arg id "$id" --arg mode "$mode" --arg target "$app" \
		--argjson size "$size" --arg sha256 "$digest" --argjson deadline "$deadline" \
		--arg version "$version" --arg previous "$previous" --arg ops "$ops" --arg previous_ops "$previous_ops" \
		--arg phase "$phase" --arg state "$state" --arg detail "$detail" \
		--argjson generated "$stamp" --argjson finished "$finished" --argjson environment "$environment" \
		--arg schema "$journal_schema" --argjson cleaned "$cleaned" --argjson legacy "$legacy" --arg held "$held" \
		'{schema:$schema,id:$id,mode:$mode,target:$target,size:$size,
		sha256:$sha256,deadline:$deadline,version:$version,previous:$previous,ops:$ops,
		phase:$phase,state:$state,detail:$detail,generated:$generated,finished:$finished}
		| if $schema == "ajo.deploy.journal/v2" then . + {environment:$environment,cleaned:$cleaned}
		elif $schema == "ajo.deploy.journal/v3" then . + {environment:$environment,cleaned:$cleaned,legacy:$legacy,held:$held,previous_ops:$previous_ops}
		else . end' > "$new" ||
		! sync -f "$new" || ! mv -f "$new" "$journals/$id.json" || ! sync -f "$journals"
	then
		durability_failed=yes
		rm -f -- "$new"
		return 1
	fi
}

publish() {
	if [ "$mode" = config ]; then "$lib/app-env" publish "$id" "$app"; return; fi
	[ "$mode" = upload ] || return 0
	new=$(mktemp "$results/.new.XXXXXX") || return 1
	if ! printf 'schema\tajo.deploy.result/v1\nid\t%s\ntarget\t%s\nsize\t%s\nsha256\t%s\ndeadline\t%s\ngenerated\t%s\nstate\t%s\ndetail\t%s\nversion\t%s\nfinished\t%s\n' \
		"$id" "$app" "$size" "$digest" "$deadline" "$(now)" "$state" "$detail" "$version" "$finished" > "$new" ||
		! chmod 0644 "$new" || ! sync -f "$new" ||
		! mv -f "$new" "$results/$id.tsv" || ! sync -f "$results"
	then
		rm -f -- "$new"
		return 1
	fi
}

read_journal() {
	journal=$1
	[ -f "$journal" ] && [ ! -L "$journal" ] && [ "$(stat -c %s "$journal")" -le 8192 ] || return 1
	jq -e 'type == "object" and
		(if .schema == "ajo.deploy.journal/v1" then
			keys == ["deadline","detail","finished","generated","id","mode","ops","phase","previous","schema","sha256","size","state","target","version"] and
			(.mode == "upload" or .mode == "ssh")
		elif .schema == "ajo.deploy.journal/v2" then
			keys == ["cleaned","deadline","detail","environment","finished","generated","id","mode","ops","phase","previous","schema","sha256","size","state","target","version"] and
			(.environment | type == "boolean") and (.cleaned | type == "boolean") and
			(if .state == "running" then .cleaned == false else true end) and
			(.mode == "upload" or .mode == "ssh" or .mode == "config") and
			(if .phase == "replacing" or .phase == "ready" then .environment == true else true end)
		elif .schema == "ajo.deploy.journal/v3" then
			keys - ["previous_ops"] == ["cleaned","deadline","detail","environment","finished","generated","held","id","legacy","mode","ops","phase","previous","schema","sha256","size","state","target","version"] and
			(.environment | type == "boolean") and (.cleaned | type == "boolean") and (.legacy | type == "boolean") and
			((.previous_ops // "") == "" or .previous_ops == "--ops") and
			(.held | type == "string" and test("^$|^[a-z0-9.-]+[.]ajo-legacy-[0-9a-f]{32}$")) and
			(.held == "" or .held == (.target + ".ajo-legacy-" + .id)) and
			(if .legacy then .environment == true else .held == "" end) and
			(if .state == "running" then .cleaned == false else true end) and
			(.mode == "upload" or .mode == "ssh" or .mode == "config" or .mode == "activate") and
			(if .phase == "replacing" or .phase == "ready" then .environment == true else true end)
		else false end)
		and (.id | type == "string" and test("^[0-9a-f]{32}$"))
		and (.target | type == "string" and test("^[a-z0-9][a-z0-9.-]*$"))
		and (if .mode == "config" or .mode == "activate" then .size == 0 and .sha256 == "" and .ops == "" and
			(.version == "") == (.mode == "config")
			else (.size | type == "number" and . >= 1 and floor == .) and
			(.sha256 | type == "string" and test("^[0-9a-f]{64}$")) end)
		and (.deadline | type == "number" and . >= 0 and floor == .)
		and (.version | type == "string" and test("^$|^v[1-9][0-9]{0,11}$"))
		and (.previous | type == "string" and test("^$|^(sha256:)?[0-9a-f]{64}$"))
		and (.ops == "" or .ops == "--ops")
		and (.phase == "prepared" or .phase == "replacing" or .phase == "ready" or .phase == "terminal")
		and (.state == "running" or .state == "succeeded" or .state == "failed" or .state == "refused" or .state == "interrupted")
		and (.detail | type == "string" and test("^[a-z][a-z0-9_]{0,79}$"))
		and (.generated | type == "number" and . > 0 and floor == .)
		and (.finished | type == "number" and . >= 0 and floor == .)
		and (if .state == "running" then .finished == 0 and .phase != "terminal" else .finished > 0 and .phase == "terminal" end)
		and (if .mode == "upload" then .ops == "" and .size <= 134217728 and .deadline > 0 else true end)' \
		"$journal" >/dev/null || return 1
	journal_schema=$(jq -r .schema "$journal"); environment=$(jq -r '.environment // false' "$journal"); cleaned=$(jq -r '.cleaned // false' "$journal")
	legacy=$(jq -r '.legacy // false' "$journal"); held=$(jq -r '.held // ""' "$journal")
	previous_ops=$(jq -r '.previous_ops // ""' "$journal")
	id=$(jq -r .id "$journal"); mode=$(jq -r .mode "$journal")
	app=$(jq -r .target "$journal"); size=$(jq -r .size "$journal")
	digest=$(jq -r .sha256 "$journal"); deadline=$(jq -r .deadline "$journal")
	version=$(jq -r .version "$journal"); previous=$(jq -r .previous "$journal")
	ops=$(jq -r .ops "$journal"); phase=$(jq -r .phase "$journal")
	state=$(jq -r .state "$journal"); detail=$(jq -r .detail "$journal")
	finished=$(jq -r .finished "$journal")
	[ "$journal" = "$journals/$id.json" ] && name "$app"
}

answers() {
	answer_host=$(cat /etc/hostname) || return 1
	case $answer_host in '' | *[!a-z0-9.-]* | [-.]* | *[-.]) return 1 ;; esac
	[ "$app" = admin ] || answer_host=$app.$answer_host
	attempt=0
	while [ "$attempt" -lt "$1" ]; do
		if timeout 6 wget -q -O /dev/null -T 5 --header="Host: $answer_host" "http://127.0.0.1:$port/" 9>&-; then return 0; fi
		attempt=$((attempt + 1))
		sleep 2
	done
	return 1
}
launch() {
	# The only optional argument is a journaled capability: asserted by SSH for
	# the candidate, observed on the previous container's own mounts for rollback.
	# shellcheck disable=SC2086
	timeout 120 "$lib/app-launch" "$app" "$1" $2 9>&-
}
port_for_app() {
	port=$(awk -F '\t' -v app="$app" '$1 == "port" && $2 == app { print $3 }' \
		/var/lib/ajo-state/ports/ports.tsv) || return 1
	case $port in 80[8-9][0-9]) return 0 ;; *) return 1 ;; esac
}
rollback_legacy() {
	app_exists=0; held_exists=0; resume_legacy=
	podman container exists "$app" 9>&- || app_exists=$?
	podman container exists "$held" 9>&- || held_exists=$?
	case $app_exists:$held_exists in
		0:1)
			observed=$(podman inspect --format '{{index .Config.Labels "io.ajo.config-revision"}}' "$app" 9>&- 2>/dev/null) || return 1
			desired=$("$lib/app-env" revision "$app") || return 1
			hex "$desired" 32 || { detail=rollback_legacy_missing; return 1; }
			[ "$observed" != "$desired" ] || { detail=rollback_legacy_missing; return 1; }
			running=$(podman inspect --format '{{.State.Running}}' "$app" 9>&-) ||
				{ detail=rollback_state_unreadable; return 1; }
			case $running in
				true) ;;
				false) resume_legacy=yes ;;
				*) detail=rollback_state_unreadable; return 1 ;;
			esac
			;;
		0:0) timeout 60 podman rm -f "$app" 9>&- || { detail=rollback_remove_failed; return 1; } ;;
		1:0) ;;
		*) detail=rollback_state_unreadable; return 1 ;;
	esac
	if [ "$held_exists" -eq 0 ]; then
		podman rename "$held" "$app" 9>&- || { detail=rollback_legacy_rename_failed; return 1; }
		resume_legacy=yes
	fi
	if [ -n "$resume_legacy" ] &&
		! timeout 120 "$lib/app-resume" "$app" 9>&- >/dev/null
	then
		detail=rollback_legacy_start_failed
		return 1
	fi
	if ! port_for_app || ! answers 15; then detail=rollback_failed; return 1; fi
	held=
	detail=legacy_restored
}
rollback() {
	if [ "$legacy" = true ]; then rollback_legacy; return; fi
	exists=0
	podman container exists "$app" 9>&- || exists=$?
	case $exists in
		0)
			if ! timeout 60 podman rm -f "$app" 9>&-; then
				detail=rollback_remove_failed
				return 1
			fi
			;;
		1) ;;
		*) detail=rollback_state_unreadable; return 1 ;;
	esac
	# Never recreate the previous image against candidate configuration, even
	# when an earlier restore renamed the file but failed its directory sync.
	if [ "$environment" = true ] && ! "$lib/app-env" restore "$id" "$app"; then
		detail=rollback_environment_failed
		return 1
	fi
	if [ -n "$previous" ]; then
		if ! port_for_app || ! launch "$previous" "$previous_ops" || ! answers 15; then
			detail=rollback_failed
			return 1
		fi
		if [ "$environment" = true ] && ! "$lib/app-env" restored "$id" "$app"; then
			detail=rollback_environment_mismatch
			return 1
		fi
		detail=previous_restored
	else
		detail=candidate_removed
	fi
}
terminal() {
	state=$1; detail=$2
	if [ "$state" = succeeded ] && [ "$detail" = ready ] && [ "$environment" = true ]; then
		"$lib/app-env" applied "$id" "$app" || return 1
	fi
	phase=terminal; finished=$(now)
	save || return 1
	# A failed receipt publication cannot undo an already durable terminal state.
	active=
	if [ "$environment" = true ]; then "$lib/app-env" project "$app" || return 1; fi
	publish && retire
}
retire() {
	# A verified legacy bootstrap keeps the opaque previous container only until
	# the ready checkpoint is durable. Missing means an interrupted cleanup may resume.
	if [ -n "$held" ]; then
		held_exists=0; podman container exists "$held" 9>&- || held_exists=$?
		case $held_exists in
			0) timeout 60 podman rm -f "$held" 9>&- || return 1 ;;
			1) ;;
			*) return 1 ;;
		esac
		held=
	fi
	# The journal owns this ID until both its receipt and private cleanup land.
	if { [ "$journal_schema" = ajo.deploy.journal/v2 ] || [ "$journal_schema" = ajo.deploy.journal/v3 ]; } && [ "$cleaned" = false ]; then
		"$lib/app-env" discard "$id" "$app" || return 1
		cleaned=true
		save || return 1
	fi
}
recover() {
	"$lib/app-env" sweep || return 1
	for journal in "$journals"/*.json; do
		[ -e "$journal" ] || continue
		read_journal "$journal" || fail 'invalid deployment journal'
		if [ "$state" = running ]; then
			case $phase in
				prepared) terminal interrupted interrupted_before_replace || return 1 ;;
				replacing)
					# A prior writer may have renamed then failed directory sync.
					# Make the observed checkpoint durable before recovery mutates.
					sync -f "$journal" && sync -f "$journals" || return 1
					if ! rollback; then save || return 1; return 1; fi
					terminal interrupted "$detail" || return 1
					;;
				ready) terminal succeeded ready || return 1 ;;
				*) return 1 ;;
			esac
		else
			if [ "$environment" = true ] && [ "$cleaned" = false ]; then "$lib/app-env" project "$app" || return 1; fi
			publish && retire || return 1
		fi
		retention=3600
		[ "$mode" != config ] || retention=86400
		if [ "$finished" -gt 0 ] && [ "$((finished + retention))" -le "$(now)" ] && [ "$deadline" -lt "$(now)" ]; then
			rm -f -- "$journals/$id.json" "$results/$id.tsv" || return 1
			if [ "$mode" = config ]; then
				rm -f -- "/var/lib/ajo-ops/config/results/$id.json" && sync -f /var/lib/ajo-ops/config/results || return 1
			fi
			sync -f "$journals" && sync -f "$results" || return 1
		fi
	done
}

# Save arguments across recovery, whose journal variables are intentionally local
# to this supervisor process. Recovery never reimports or reexecutes a candidate.
recover || fail 'cannot reconcile deployment journals'
[ "${1-}" != recover ] || { [ "$#" -eq 1 ]; exit; }
mode=${1-}; id=${2-}; app=${3-}
if ! hex "$id" 32 || ! name "$app"; then fail 'invalid request identity'; fi
ops=; previous=; previous_ops=; version=; phase=prepared; state=running; detail=accepted; finished=0
legacy=false; held=
environment=false; cleaned=false; journal_schema=ajo.deploy.journal/v3
case $mode in
	config)
		[ "$#" -eq 3 ] || fail 'invalid config arity'
		size=0; digest=; deadline=0
		# Completed IDs stay bound after their private payload has been erased.
		if [ -e "$journals/$id.json" ] || [ -L "$journals/$id.json" ]; then
			requested_app=$app
			read_journal "$journals/$id.json" || fail 'cannot read existing request'
			[ "$mode" = config ] && [ "$app" = "$requested_app" ] || fail 'request identity was already bound'
			if ! publish || ! retire; then fail 'cannot publish existing result'; fi
			[ "$state" = succeeded ]; exit
		fi
		;;
	upload)
		[ "$#" -eq 6 ] || fail 'invalid upload arity'
		size=$4; digest=$5; deadline=$6
		if ! number "$size" || [ "$size" -gt 134217728 ] || ! hex "$digest" 64 || ! number "$deadline"; then
			fail 'invalid upload tuple'
		fi
		;;
	ssh)
		[ "$#" -eq 3 ] || { [ "$#" -eq 4 ] && [ "$4" = --ops ]; } || fail 'invalid SSH arity'
		ops=${4-}; deadline=0
		archive=/tmp/ajo-ssh-deploy-$id.oci
		[ -f "$archive" ] && [ ! -L "$archive" ] || fail 'SSH archive is unavailable'
		size=$(stat -c %s "$archive"); number "$size" || fail 'invalid archive size'
		digest=$(sha256sum "$archive"); digest=${digest%% *}
		;;
	activate)
		# A stored, minted version of this App; activation never carries a capability.
		[ "$#" -eq 4 ] || fail 'invalid activate arity'
		version=$4; size=0; digest=; deadline=0
		case ${version#v} in '' | *[!0-9]* | 0*) fail 'invalid version' ;; esac
		[ "$version" != "${version#v}" ] && [ "${#version}" -le 13 ] || fail 'invalid version'
		;;
	*) fail 'unknown deployment mode' ;;
esac
if [ -e "$journals/$id.json" ]; then
	# An activation binds its requested version; other modes mint theirs later.
	bound() {
		printf '%s\t%s\t%s\t%s\t%s\t%s' "$mode" "$app" "$size" "$digest" "$deadline" "$ops"
		[ "$mode" != activate ] || printf '\t%s' "$version"
	}
	requested=$(bound)
	read_journal "$journals/$id.json" || fail 'cannot read existing request'
	[ "$requested" = "$(bound)" ] || fail 'request identity was already bound'
	publish || fail 'cannot publish existing result'
	printf 'app-deploy: %s %s %s\n' "$state" "$detail" "$version"
	[ "$state" = succeeded ]
	exit
fi
count=0
for journal in "$journals"/*.json; do
	[ -e "$journal" ] || continue
	retained_mode=$(jq -er .mode "$journal") || fail 'journal mode is unreadable'
	[ "$retained_mode" != "$mode" ] || count=$((count + 1))
done
# Admin retains at most256 upload intents. SSH has its own smaller allowance so
# operator deployments cannot consume a bearer request's receipt reservation.
capacity=256
[ "$mode" != ssh ] && [ "$mode" != activate ] || capacity=32
[ "$mode" != config ] || capacity=128
[ "$count" -lt "$capacity" ] || fail 'deployment journal capacity exhausted'
if ! save || ! publish; then fail 'cannot record deployment intent'; fi
active=yes
imported=
replace_started=
rollback_pending=
ready=
# Invoked by EXIT and signal traps.
# shellcheck disable=SC2329
cleanup() {
	status=$?
	trap - EXIT HUP INT TERM
	drained=yes
	if [ -n "$imported" ]; then
		if ! doas "$lib/app-boundary" import-finish "$$" 9>&-; then status=1; drained=; fi
	fi
	if [ -n "$drained" ] && [ -d "$workspace" ] && [ ! -L "$workspace" ]; then
		timeout -k 5 30 podman unshare rm -rf -- "$workspace" 9>&- || status=1
	fi
	if [ "$mode" = ssh ]; then rm -f -- "$archive" || status=1; fi
	# After an uncertain journal write, preserve the last durable phase and stop
	# mutations. Recovery can decide from disk; guessing here can destroy the
	# previous App before a replacing checkpoint or contradict a ready checkpoint.
	if [ -n "$active" ] && [ -z "$durability_failed" ]; then
		if [ -z "$drained" ]; then
			terminal interrupted import_cleanup_failed || status=1
		elif [ -n "$ready" ]; then
			terminal succeeded ready || status=1
		elif [ -n "$replace_started" ]; then
			if [ -n "$rollback_pending" ]; then
				status=1
			elif ! rollback; then
				save || status=1
				status=1
			else terminal interrupted "$detail" || status=1; fi
		else
			terminal interrupted interrupted_before_replace || status=1
		fi
	fi
	exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
finish() {
	terminal "$1" "$2" || fail 'cannot record deployment result'
	active=
	printf 'app-deploy: %s %s %s\n' "$state" "$detail" "$version"
	[ "$state" = succeeded ]
	exit
}
refuse() { finish refused "$1"; }
failed_replacement() {
	if ! rollback; then
		# Leave replacing/running durable. A later recovery retries restoration;
		# neither EXIT nor another lifecycle request may guess a terminal result.
		rollback_pending=yes
		save || fail 'cannot record incomplete rollback'
		fail 'rollback is incomplete'
	fi
	finish failed "$detail"
}
if [ "$mode" = config ]; then
	case $app in *.* | admin | host | ops | backup | bkp) refuse target_protected ;; esac
	doas "$lib/app-boundary" floor deploy 9>&- || refuse storage_reserve
elif [ "$mode" = upload ]; then
	[ "$deadline" -gt "$(now)" ] || refuse deadline_expired
	[ "$deadline" -le "$(($(now) + 120))" ] || refuse deadline_invalid
	case ${app##*.} in admin | host) refuse target_protected ;; esac
	# Claiming the first available port must never promote a bearer App to host.
	awk -F '\t' '$1 == "port" && $3 == "8080" { found++ } END { exit found == 1 ? 0 : 1 }' \
		/var/lib/ajo-state/ports/ports.tsv || refuse host_port_unassigned
	doas "$lib/app-boundary" floor import 9>&- || refuse storage_reserve
else
	doas "$lib/app-boundary" floor deploy 9>&- || refuse storage_reserve
fi
exists=0
podman container exists "$app" 9>&- || exists=$?
case $exists in 0 | 1) ;; *) refuse container_unreadable ;; esac
if [ "$exists" -eq 0 ]; then
	previous=$(podman inspect --format '{{.Image}}' "$app" 9>&-) || refuse container_unreadable
	hex "${previous#sha256:}" 64 || refuse container_unreadable
	# Rollback launches the immutable ID. Podman may then report another App's
	# tag (or the ID itself) as ImageName; inspect this image's own names instead.
	names=$(podman image inspect --format '{{range .RepoTags}}{{println .}}{{end}}' "$previous" 9>&-) || refuse container_unreadable
	printf '%s\n' "$names" | awk -v prefix="localhost/$app:" '
		index($0, prefix) == 1 { owned = 1 } END { exit owned ? 0 : 1 }' || refuse container_foreign
	mounts=$(podman inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$app" 9>&-) || refuse container_unreadable
	# Rollback restores the previous container's own capability, never the candidate's.
	if printf '%s\n' "$mounts" | grep -qx '/var/lib/ajo-ops/requests'; then previous_ops=--ops; fi
	# Only SSH may replace a capability container; capabilities never reach another image.
	if [ "$mode" != ssh ] &&
		printf '%s\n' "$mounts" | grep -Eq '^(/var/lib/ajo-ops(/|$)|/var/lib/ajo-bkp(/|$)|/var/lib/ajo-data$)'
	then
		refuse target_protected
	fi
fi
if [ "$mode" = config ] || [ "$mode" = activate ]; then
	[ "$exists" -eq 0 ] || refuse target_missing
	running=$(podman inspect --format '{{.State.Running}}' "$app" 9>&-) || refuse container_unreadable
	# Activation keeps the lifecycle verbs' explicit stop-first contract.
	case $mode:$running in
		config:true | activate:false) ;;
		config:*) refuse target_stopped ;;
		*) refuse target_running ;;
	esac
	port_for_app || refuse port_unavailable
else port=$("$lib/port-claim" "$app" 9>&-) || refuse port_unavailable; fi
case $port in 80[8-9][0-9]) ;; *) refuse port_invalid ;; esac
if [ "$port" = 8080 ]; then
	[ "$mode" = ssh ] || [ "$mode" = activate ] || refuse target_protected
	case $app in *.*) refuse environment_host_port ;; esac
fi
if [ "$mode" = activate ]; then
	exists=0
	podman image exists "localhost/$app:$version" 9>&- || exists=$?
	case $exists in 0) ;; 1) refuse image_unknown ;; *) refuse image_state_unreadable ;; esac
elif [ "$mode" != config ]; then
	version=v$(now)
	exists=0
	podman image exists "localhost/$app:$version" 9>&- || exists=$?
	case $exists in 0) refuse version_collision ;; 1) ;; *) refuse image_state_unreadable ;; esac
fi
env_kind=deploy
[ "$mode" != config ] || env_kind=config
"$lib/app-env" prepare "$id" "$app" "$env_kind" || refuse configuration_invalid
environment=true
legacy=$("$lib/app-env" legacy "$id" "$app") || refuse configuration_invalid
[ "$legacy" = true ] || [ "$legacy" = false ] || refuse configuration_invalid
[ "$legacy" != true ] || held="$app.ajo-legacy-$id"
if [ "$mode" = config ]; then deadline=$("$lib/app-env" deadline "$id" "$app") || refuse configuration_invalid; fi
if ! save || ! publish; then fail 'cannot record previous image'; fi
if [ "$mode" = upload ]; then
	# The importer is a child; its supervisor remains outside the bounded group.
	if [ -e "$workspace" ] || [ -L "$workspace" ]; then
		[ -d "$workspace" ] && [ ! -L "$workspace" ] || refuse workspace_invalid
		timeout -k 5 30 podman unshare rm -rf -- "$workspace" 9>&- || refuse workspace_unavailable
	fi
	imported=yes
	import_status=0
	timeout -k 5 120 "$lib/app-import" normalize "$id" "$app" "$size" "$digest" "$version" 9>&- || import_status=$?
	doas "$lib/app-boundary" import-finish "$$" 9>&- || fail 'cannot drain importer processes'
	imported=
	[ "$import_status" -eq 0 ] || finish failed import_failed
	image=$(cat "$workspace/image")
	hex "${image#sha256:}" 64 || finish failed import_invalid
	[ -f "$workspace/normalized.oci" ] && [ ! -L "$workspace/normalized.oci" ] || finish failed import_invalid
	imported=yes
	import_status=0
	timeout -k 5 120 "$lib/app-import" load "$id" "$app" "$size" "$digest" "$version" 9>&- || import_status=$?
	doas "$lib/app-boundary" import-finish "$$" 9>&- || fail 'cannot drain image loader'
	imported=
	[ "$import_status" -eq 0 ] || finish failed image_load_failed
	loaded=$(podman image inspect --format '{{.Id}}' "localhost/$app:$version" 9>&-) || finish failed image_load_failed
	[ "${loaded#sha256:}" = "${image#sha256:}" ] || finish failed image_mismatch
elif [ "$mode" = ssh ]; then
	loaded=$(timeout -k 5 120 podman load --input "$archive" 9>&-) || finish failed image_load_failed
	loaded=$(printf '%s\n' "$loaded" | tail -n 1); image=${loaded##*: }
	case $image in '' | -* | *[!A-Za-z0-9._/:@-]*) finish failed image_unknown ;; esac
	podman tag "$image" "localhost/$app:$version" 9>&- || finish failed image_tag_failed
	podman rmi "$image" 9>&- || finish failed image_tag_failed
fi
if [ "$mode" != config ]; then
	# The fixed data parent already belongs to the provider; only the App leaf is new.
	# shellcheck disable=SC2174
	mkdir -p -m 0750 "/var/lib/ajo-data/$app" || finish failed data_prepare_failed
	podman unshare chown 1000 "/var/lib/ajo-data/$app" 9>&- || finish failed data_prepare_failed
	mkdir -p "/var/lib/ajo-logs/$app" || finish failed logs_prepare_failed
	podman unshare sh -c "chgrp 1000 '/var/lib/ajo-logs/$app' && chmod 2755 '/var/lib/ajo-logs/$app'" 9>&- || finish failed logs_prepare_failed
fi
"$lib/app-env" check "$id" "$app" || refuse configuration_changed
phase=replacing
if ! save || ! publish; then fail 'cannot record replacement boundary'; fi
replace_started=yes
"$lib/app-env" install "$id" "$app" || failed_replacement
if [ -n "$previous" ]; then
	if [ "$legacy" = true ]; then
		podman rename "$app" "$held" 9>&- || failed_replacement
		timeout 60 podman stop "$held" 9>&- >/dev/null || failed_replacement
	elif ! timeout 60 podman rm -f "$app" 9>&-; then
		failed_replacement
	fi
fi
candidate=localhost/$app:$version
[ "$mode" != config ] || candidate=$previous
if ! launch "$candidate" "$ops" || ! answers 30 ||
	! doas "$lib/app-domain" verify "$app" 9>&- >/dev/null ||
	! "$lib/app-env" verify "$id" "$app"; then
	failed_replacement
fi
if [ "$mode" = config ]; then
	actual=$(podman inspect --format '{{.Image}}' "$app" 9>&-) || failed_replacement
	[ "${actual#sha256:}" = "${previous#sha256:}" ] || failed_replacement
fi
# Ingress is the last readiness step, so ready means the route is live and a
# preview's fresh guard has revoked its previous link. SSH can see the new link;
# typed callers receive only the private TSV.
if [ "$port" != 8080 ]; then
	case $mode in
		upload) doas "$lib/app-vhost" "$app" "$port" 9>&- >/dev/null || failed_replacement ;;
		ssh) doas "$lib/app-vhost" "$app" "$port" 9>&- || failed_replacement ;;
	esac
fi
phase=ready
save || fail 'cannot record readiness'
ready=yes
if [ "$mode" = config ] || [ "$mode" = activate ]; then
	"$lib/apps-projection" 9>&- || true
	finish succeeded ready
fi
prunable=$(podman images --format '{{.Tag}}' "localhost/$app" 9>&-) || prunable=
prunable=$(printf '%s\n' "$prunable" | awk '/^v[1-9][0-9]*$/ { print substr($0, 2) }' | sort -rn | awk 'NR > 3 { print "v" $0 }')
for tag in $prunable; do podman rmi "localhost/$app:$tag" 9>&- || true; done
"$lib/apps-projection" 9>&- || true
"$lib/images-projection" 9>&- || true
finish succeeded ready
