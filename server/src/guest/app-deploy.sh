#!/bin/sh
# One host replacement path for SSH archives, App-scoped verified uploads,
# environment edits and stored-version activation. An environment edit for a
# name no container runs only stores its file.
# Journals are private operator state; only upload and configuration receipts
# reach the admin, through the receipts leaf.
set -eu
LC_ALL=C
export LC_ALL
umask 077
base=/var/lib/ajo-ops/deploy
journals=$base/journals
workspace=/var/lib/ajo-deploy/work
lib=/usr/local/libexec/ajo
durability_failed=
environment=false
cleaned=false

# shellcheck source=lib.sh
. "$lib/lib.sh"
# shellcheck source=app-env.sh
. "$lib/app-env"

fail() { printf 'app-deploy: %s\n' "$*" >&2; exit 1; }
number() { case $1 in '' | *[!0-9]* | 0*) return 1 ;; esac; [ "${#1}" -le 12 ]; }
hex() { case $1 in '' | *[!0-9a-f]*) return 1 ;; esac; [ "${#1}" -eq "$2" ]; }
now() { date -u +%s; }
# quiet <command>: the command's own words (Podman's image and container
# lines, the certificate request) go to syslog, never to the caller, who reads
# only app-deploy's lines, and a warning it shows even after a success when
# syslog refuses them. A file, not a pipe: a straggler that keeps its output
# open cannot hold the supervisor. The command's status is the result.
quiet() {
	quiet_status=0
	"$@" > "$base/output" 2>&1 9>&- || quiet_status=$?
	/bin/busybox logger -t app-deploy < "$base/output" 9>&- ||
		printf '[ajo] [warning] app-deploy: cannot write helper output to syslog\n' >&2
	return "$quiet_status"
}
env_open || fail 'requires the operator uid and private configuration'
for directory in "$base" "$journals" "$receipts"; do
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
		--arg phase "$phase" --arg state "$state" --arg detail "$detail" --arg url "$url" --arg https "$https" \
		--argjson generated "$stamp" --argjson finished "$finished" --argjson environment "$environment" \
		--argjson cleaned "$cleaned" \
		'{schema:"ajo.deploy.journal/v6",id:$id,mode:$mode,target:$target,size:$size,
		sha256:$sha256,deadline:$deadline,version:$version,previous:$previous,ops:$ops,
		previous_ops:$previous_ops,phase:$phase,state:$state,detail:$detail,url:$url,https:$https,
		generated:$generated,finished:$finished,environment:$environment,cleaned:$cleaned}' > "$new" ||
		! sync -f "$new" || ! mv -f "$new" "$journals/$id.json" || ! sync -f "$journals"
	then
		durability_failed=yes
		rm -f -- "$new"
		return 1
	fi
}

# Typed callers observe upload and configuration requests through a receipt;
# a settled one carries the journal's finish time, and a deployment's success
# its URL and HTTPS state. Values and App output never enter it.
kind() { case $mode in upload) printf deploy ;; config) printf config ;; *) return 1 ;; esac; }
report() {
	report_kind=$(kind) || return 0
	report_time=$finished
	[ "$report_time" -gt 0 ] || report_time=$(now)
	report_fields=
	if [ "$report_kind" = deploy ]; then
		report_fields=$(jq -cn --arg version "$version" --arg url "$url" --arg https "$https" --arg state "$state" \
			'{version:$version} + if $state == "succeeded" then {url:$url}
			+ if $https != "" then {https:$https} else {} end else {} end') || return 1
	fi
	receipt "$report_kind" "$id" "$app" "$state" "$detail" "$report_time" "$report_fields"
}
# The operator's outcome: the URL and HTTPS state of a success, then the
# result line that callers read last.
outcome() {
	[ "$state" != succeeded ] || printf 'app-deploy: url %s\n' "$url"
	[ "$state" != succeeded ] || [ -z "$https" ] || printf 'app-deploy: https %s\n' "$https"
	printf 'app-deploy: %s %s %s\n' "$state" "$detail" "$version"
	[ "$state" = succeeded ]
}

# One read per journal, which lib.sh checks whole. The unit separator keeps
# empty fields, which a tab, being IFS white space, would merge.
read_journal() {
	fields=$(deploy_journal "$1" '[.id, .mode, .target, .size, .sha256,
		.deadline, .version, .previous, .ops, .previous_ops, .phase, .state, .detail, .url, .https, .finished,
		.environment, .cleaned] | join("\u001f")') || return 1
	IFS=$(printf '\037') read -r id mode app size digest deadline version previous ops previous_ops \
		phase state detail url https finished environment cleaned <<AJO_JOURNAL || return 1
$fields
AJO_JOURNAL
	[ "$1" = "$journals/$id.json" ]
}

answers() {
	answer_host=$(cat /etc/hostname) && [ -n "$answer_host" ] || return 1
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
	quiet timeout 120 "$lib/app-launch" "$app" "$1" $2
}
rollback() {
	exists=0
	podman container exists "$app" 9>&- || exists=$?
	case $exists in
		0)
			if ! quiet timeout 60 podman rm -f "$app"; then
				detail=rollback_remove_failed
				return 1
			fi
			;;
		1) ;;
		*) detail=rollback_state_unreadable; return 1 ;;
	esac
	# Never recreate the previous image against candidate configuration, even
	# when an earlier restore renamed the file but failed its directory sync.
	if [ "$environment" = true ] && ! env_restore "$id" "$app"; then
		detail=rollback_environment_failed
		return 1
	fi
	if [ -n "$previous" ]; then
		if ! port=$(port_of "$app") || ! launch "$previous" "$previous_ops" || ! answers 15; then
			detail=rollback_failed
			return 1
		fi
		if [ "$environment" = true ] && ! env_restored "$id" "$app"; then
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
		env_applied "$id" "$app" || return 1
	fi
	phase=terminal; finished=$(now)
	save || return 1
	# A failed receipt publication cannot undo an already durable terminal state.
	active=
	if [ "$environment" = true ]; then env_project "$app" || return 1; fi
	report && retire
}
retire() {
	# The journal owns this ID until both its receipt and private cleanup land.
	if [ "$cleaned" = false ]; then
		env_discard "$id" "$app" || return 1
		cleaned=true
		save || return 1
	fi
}
recover() {
	env_sweep || return 1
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
			if [ "$environment" = true ] && [ "$cleaned" = false ]; then env_project "$app" || return 1; fi
			report && retire || return 1
		fi
		retention=3600
		[ "$mode" != config ] || retention=86400
		if [ "$finished" -gt 0 ] && [ "$((finished + retention))" -le "$(now)" ] && [ "$deadline" -lt "$(now)" ]; then
			if report_kind=$(kind); then rm -f -- "$receipts/$report_kind.$id.json" || return 1; fi
			rm -f -- "$journals/$id.json" && sync -f "$receipts" && sync -f "$journals" || return 1
		fi
	done
}

# Save arguments across recovery, whose journal variables are intentionally local
# to this supervisor process. Recovery never reimports or reexecutes a candidate.
recover || fail 'cannot reconcile deployment journals'
[ "${1-}" != recover ] || { [ "$#" -eq 1 ]; exit; }
mode=${1-}; id=${2-}; app=${3-}
if ! hex "$id" 32 || ! app_admissible "$app"; then fail 'invalid request identity'; fi
ops=; previous=; previous_ops=; version=; url=; https=; logged=; phase=prepared; state=running; detail=accepted; finished=0
environment=false; cleaned=false
case $mode in
	config)
		[ "$#" -eq 3 ] || fail 'invalid config arity'
		size=0; digest=; deadline=0
		# Completed IDs stay bound after their private payload has been erased.
		if [ -e "$journals/$id.json" ] || [ -L "$journals/$id.json" ]; then
			requested_app=$app
			read_journal "$journals/$id.json" || fail 'cannot read existing request'
			[ "$mode" = config ] && [ "$app" = "$requested_app" ] || fail 'request identity was already bound'
			if ! report || ! retire; then fail 'cannot publish existing result'; fi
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
		case $app in *.*) [ -z "$ops" ] || fail 'an environment never carries --ops' ;; esac
		archive=/tmp/ajo-ssh-deploy-$id.oci
		[ -f "$archive" ] && [ ! -L "$archive" ] || fail 'SSH archive is unavailable'
		# The same bound as an upload, before anything reads the archive.
		size=$(stat -c %s "$archive")
		number "$size" && [ "$size" -le 134217728 ] || fail 'the SSH archive is empty or over 128 MiB'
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
	report || fail 'cannot publish existing result'
	outcome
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
if ! save || ! report; then fail 'cannot record deployment intent'; fi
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
	outcome
	exit
}
refuse() { finish refused "$1"; }
# Conmon appends every container of an App to one log and starts a new file
# when it rotates, so the candidate's output begins at the size recorded before
# its launch. Each record is `<time> <stream> <P|F> <text>`, P for a part of a
# line. Only the operator's SSH stream sees the output, as printable ASCII
# lines of at most 512 characters: the first engine error and the last 20
# lines. Receipts keep only the code.
log=/var/lib/ajo-logs/$app/ctr.log
cause() {
	[ "$mode" = ssh ] && [ -n "$logged" ] && [ -f "$log" ] || return 0
	cause_size=$(stat -c %s "$log") || return 1
	[ "$cause_size" -ge "$logged" ] || logged=0
	tail -c +"$((logged + 1))" "$log" | tr -c '\011\012\040-\176' '?' |
		awk 'function emit() {
				if (found == "" && index(part, "[ajo] [error] ") == 1) found = part
				last[++count % 20] = part
				part = ""
			}
			{
				text = $0
				for (field = 0; field < 3; field++) text = substr(text, index(text, " ") + 1)
				if (length(part) < 512) part = substr(part text, 1, 512)
				if ($3 != "P") emit()
			}
			END {
				if (part != "") emit()
				if (found != "") print "app-deploy: cause " found
				for (line = count > 20 ? count - 19 : 1; line <= count; line++) print "app-deploy: log " last[line % 20]
			}' >&2
}
failed_replacement() {
	cause || printf 'app-deploy: the candidate log is unreadable\n' >&2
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
elif [ "$mode" = activate ]; then
	doas "$lib/app-boundary" floor deploy 9>&- || refuse storage_reserve
else
	if [ "$mode" = upload ]; then
		[ "$deadline" -gt "$(now)" ] || refuse deadline_expired
		[ "$deadline" -le "$(($(now) + 120))" ] || refuse deadline_invalid
		case ${app##*.} in admin | host) refuse target_protected ;; esac
		# Token uploads need an installed admin: exactly one claim holds the host port.
		awk -F '\t' '$1 == "port" && $3 == "8080" { found++ } END { exit found == 1 ? 0 : 1 }' \
			/var/lib/ajo-state/ports/ports.tsv || refuse host_port_unassigned
	fi
	doas "$lib/app-boundary" floor import 9>&- || refuse storage_reserve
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
stored=
if [ "$mode" = config ] && [ "$exists" -eq 1 ]; then
	# A name nobody runs: its environment file is stored for the first
	# deployment, with no port, launch or restart.
	stored=yes; port=
elif [ "$mode" = config ] || [ "$mode" = activate ]; then
	[ "$exists" -eq 0 ] || refuse target_missing
	# A configuration applies to a running App; an activation replaces the
	# App, running or stopped, as a deployment does.
	if [ "$mode" = config ]; then
		running=$(podman inspect --format '{{.State.Running}}' "$app" 9>&-) || refuse container_unreadable
		[ "$running" = true ] || refuse target_stopped
	fi
	port=$(port_of "$app") || refuse port_unavailable
else port=$("$lib/port" claim "$app" 9>&-) || refuse port_unavailable; fi
[ -n "$stored" ] || port_valid "$port" || refuse port_invalid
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
# The generated origin is the App's URL. Refreshing its origin manifest first
# lets the environment check see every origin the host serves for it.
url=$(doas "$lib/app-domain" origins "$app" 9>&-) || refuse origins_unavailable
env_kind=deploy
[ "$mode" != config ] || env_kind=config
prepared=0
env_prepare "$id" "$app" "$env_kind" || prepared=$?
case $prepared in
	0) ;;
	2) refuse app_url_not_served ;;
	*) refuse configuration_invalid ;;
esac
environment=true
[ "$mode" != config ] || deadline=$env_deadline
if ! save || ! report; then fail 'cannot record previous image'; fi
if [ "$mode" = upload ] || [ "$mode" = ssh ]; then
	# One import path for both sources. The importer is a child; its
	# supervisor remains outside the bounded group.
	if [ -e "$workspace" ] || [ -L "$workspace" ]; then
		[ -d "$workspace" ] && [ ! -L "$workspace" ] || refuse workspace_invalid
		timeout -k 5 30 podman unshare rm -rf -- "$workspace" 9>&- || refuse workspace_unavailable
	fi
	imported=yes
	import_status=0
	quiet timeout -k 5 120 "$lib/app-import" normalize "$mode" "$id" "$app" "$size" "$digest" "$version" || import_status=$?
	doas "$lib/app-boundary" import-finish "$$" 9>&- || fail 'cannot drain importer processes'
	imported=
	case $import_status in
		0) ;;
		3) finish failed import_invalid ;;
		*) finish failed import_failed ;;
	esac
	image=$(cat "$workspace/image")
	hex "${image#sha256:}" 64 || finish failed import_invalid
	[ -f "$workspace/normalized.oci" ] && [ ! -L "$workspace/normalized.oci" ] || finish failed import_invalid
	# Every name the sealed descriptor requires reaches the App from the
	# platform, the candidate environment or the image configuration, or
	# nothing is loaded or replaced. Only the names are printed.
	missing=$(env_missing "$id" "$app" "$workspace/required" "$workspace/defaults") || refuse configuration_invalid
	if [ -n "$missing" ]; then
		printf 'app-deploy: missing %s\n' "$missing"
		refuse env_missing
	fi
	imported=yes
	import_status=0
	quiet timeout -k 5 120 "$lib/app-import" load || import_status=$?
	doas "$lib/app-boundary" import-finish "$$" 9>&- || fail 'cannot drain image loader'
	imported=
	[ "$import_status" -eq 0 ] || finish failed image_load_failed
	loaded=$(podman image inspect --format '{{.Id}}' "localhost/$app:$version" 9>&-) || finish failed image_load_failed
	[ "${loaded#sha256:}" = "${image#sha256:}" ] || finish failed image_mismatch
fi
if [ "$mode" != config ]; then
	# The fixed data parent already belongs to the provider; only the App leaf is new.
	# shellcheck disable=SC2174
	mkdir -p -m 0750 "/var/lib/ajo-data/$app" || finish failed data_prepare_failed
	podman unshare chown 1000 "/var/lib/ajo-data/$app" 9>&- || finish failed data_prepare_failed
	mkdir -p "/var/lib/ajo-logs/$app" || finish failed logs_prepare_failed
	podman unshare sh -c "chgrp 1000 '/var/lib/ajo-logs/$app' && chmod 2755 '/var/lib/ajo-logs/$app'" 9>&- || finish failed logs_prepare_failed
fi
env_check "$id" "$app" "$env_kind" || refuse configuration_changed
phase=replacing
if ! save || ! report; then fail 'cannot record replacement boundary'; fi
replace_started=yes
env_install "$id" "$app" "$env_kind" || failed_replacement
if [ -n "$stored" ]; then
	phase=ready
	save || fail 'cannot record readiness'
	ready=yes
	finish succeeded ready
fi
if [ -n "$previous" ] && ! quiet timeout 60 podman rm -f "$app"; then failed_replacement; fi
candidate=localhost/$app:$version
[ "$mode" != config ] || candidate=$previous
# An unreadable size shows no output rather than another container's.
if [ -e "$log" ]; then logged=$(stat -c %s "$log") || logged=; else logged=0; fi
if ! launch "$candidate" "$ops" || ! answers 30 || ! env_verify "$id" "$app"; then
	failed_replacement
fi
if [ "$mode" = config ]; then
	actual=$(podman inspect --format '{{.Image}}' "$app" 9>&-) || failed_replacement
	[ "${actual#sha256:}" = "${previous#sha256:}" ] || failed_replacement
fi
# Ingress is the last readiness step, so ready means the route is live and a
# preview's fresh guard has revoked its previous link. The host's baked vhost
# serves the admin; every other App gets its own here. SSH sees only a
# preview's new link, which nothing logs; typed callers receive only the
# private receipt.
if [ "$app" != admin ]; then
	case $mode in
		upload) doas "$lib/app-vhost" "$app" "$port" 9>&- >/dev/null || failed_replacement ;;
		ssh)
			vhost=$(doas "$lib/app-vhost" "$app" "$port" 9>&-) || failed_replacement
			printf '%s\n' "$vhost" | sed -n '/^preview-link: /p'
			;;
	esac
fi
phase=ready
# Upload and SSH request the name's certificate next: until that answers, an
# interruption or a reboot settles the success with this HTTPS state.
case $mode in upload | ssh) https='pending renewal_interrupted' ;; esac
save || fail 'cannot record readiness'
ready=yes
if [ "$mode" = config ] || [ "$mode" = activate ]; then
	"$lib/projections" apps 9>&- || true
	finish succeeded ready
fi
# The App answers over HTTP. Its name's certificate is requested now, not at
# the next periodic run; a pending one never fails the deployment, and its
# reason is the name's row in the certs projection.
if quiet doas "$lib/renew-cert" "${url#https://}"; then
	https=ready
else
	https=$(awk -F '\t' -v name="${url#https://}" '$1 == "cert" && $2 == name && $3 == "failed" { print $4; exit }' \
		/var/lib/ajo-state/certs/certs.tsv 2>/dev/null) || https=
	case $https in '' | *[!a-z0-9_]*) https=renewal_failed ;; esac
	[ "${#https}" -le 64 ] || https=renewal_failed
	https="pending $https"
fi
prunable=$(podman images --format '{{.Tag}}' "localhost/$app" 9>&-) || prunable=
prunable=$(printf '%s\n' "$prunable" | awk '/^v[1-9][0-9]*$/ { print substr($0, 2) }' | sort -rn | awk 'NR > 3 { print "v" $0 }')
for tag in $prunable; do quiet podman rmi "localhost/$app:$tag" || true; done
"$lib/projections" apps images 9>&- || true
finish succeeded ready
