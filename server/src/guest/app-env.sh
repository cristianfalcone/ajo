#!/bin/sh
# Private environment files and deployment snapshots for the operator's
# lifecycle programs. A caller sources lib.sh and this file, runs env_open
# once and holds the deployment lock for everything but env_revision. Container
# replacement and recovery belong to app-deploy; nothing here starts or
# removes an App. Sourcing does no I/O.
# jq programs own their literal dollars; env_deadline is for the caller.
# shellcheck disable=SC2016,SC2034

env_config=/var/lib/ajo-ops/config
env_snapshots=/var/lib/ajo-ops/deploy/env
env_journals=/var/lib/ajo-ops/deploy/journals
env_environments=/var/lib/ajo-env
env_origins=/var/lib/ajo-origins

env_directory() { [ -d "$1" ] && [ ! -L "$1" ] && [ "$(stat -c %u:%g:%a "$1")" = 1000:1000:700 ]; }

# The operator's uid and private directories, checked once per process.
env_open() {
	[ "$(id -u)" = 1000 ] || return 1
	for env_path in "$env_config" "$env_config/private" "$env_snapshots" "$env_environments"; do
		env_directory "$env_path" || return 1
	done
}

# env_at <app> [<id>]: the files of one App and of one request's snapshot.
env_at() {
	env_app=$1
	env_file=$env_environments/$1.env
	env_metadata=$env_config/private/$1.json
	env_applied_env=$env_config/private/$1.applied.env
	env_applied_state=$env_config/private/$1.applied.json
	env_work=$env_snapshots/${2-}
}

env_private() {
	[ -f "$1" ] && [ ! -L "$1" ] &&
		[ "$(stat -c %u:%g:%a:%h "$1")" = 1000:1000:600:1 ] &&
		[ "$(stat -c %s "$1")" -le 65536 ]
}

# env_random <bytes>: that many random bytes as lowercase hex.
env_random() {
	env_bytes=$(od -An -N"$1" -tx1 /dev/urandom) || return 1
	printf '%s' "$env_bytes" | tr -d ' \n'
}

# Copy twice with a byte ceiling and compare identities and bytes. Neither an
# in-place writer nor a growing source can turn the private copy into a stream.
env_copy() {
	env_private "$1" || return 1
	env_identity=$(stat -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$1") || return 1
	head -c 65537 "$1" > "$2" && head -c 65537 "$1" > "$2.again" || return 1
	[ "$(stat -c %s "$2")" -le 65536 ] && cmp -s "$2" "$2.again" &&
		[ "$env_identity" = "$(stat -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$1")" ] || return 1
	rm -f -- "$2.again"
}

# Values stay in private files, including jq input/output. jq diagnostics are
# deliberately discarded because its parser may quote the offending input.
env_parse() {
	jq -Rs '.' "$1" > "$2.raw" 2>/dev/null &&
		jq -jr '.' "$2.raw" > "$2.utf8" 2>/dev/null &&
		cmp -s "$1" "$2.utf8" || return 1
	jq -e 'def key: test("^[A-Z][A-Z0-9_]{0,63}$");
		if test("[\u0000\r]") then error("line") else . end |
		split("\n") | map(select(. != "" and (startswith("#") | not))) |
		map(if test("^[A-Z][A-Z0-9_]{0,63}=") then
			capture("^(?<name>[^=]+)=(?<value>.*)$") else error("line") end) |
		if length > 64 or (map(.name) | unique | length) != length
		then error("keys") else . end |
		if all(.[]; (.name | key) and (.value | test("[\u0000\r\n]") | not))
		then . else error("value") end' "$2.raw" > "$2" 2>/dev/null || return 1
	rm -f -- "$2.raw" "$2.utf8"
}

# env_state <env> <revision> <present> <record>: the revision a container
# carries for these bytes, or for their absence.
env_state() {
	env_sum=$(sha256sum "$1") || return 1
	jq -n --arg revision "$2" --arg digest "${env_sum%% *}" --argjson present "$3" \
		'{revision:$revision,digest:$digest,present:$present}' > "$4"
}

# One read per record: a private file holding exactly what env_state writes.
# Anything else is corruption.
env_read() {
	env_private "$1" || return 1
	env_fields=$(jq -ers 'select(length == 1) | .[0] | select(type == "object" and
		keys == ["digest","present","revision"] and (.present | type == "boolean") and
		(.revision | type == "string" and test("^[0-9a-f]{32}$")) and
		(.digest | type == "string" and test("^[0-9a-f]{64}$"))) |
		[.revision, .digest, .present] | @tsv' "$1") || return 1
	IFS=$(printf '\t') read -r env_record_revision env_record_digest env_record_present <<AJO_ENV_RECORD || return 1
$env_fields
AJO_ENV_RECORD
}

# A snapshot <side> is used only while its bytes still hash to its record.
env_intact() {
	env_read "$env_work/$1.json" && env_private "$env_work/$1.env" || return 1
	env_sum=$(sha256sum "$env_work/$1.env") && [ "${env_sum%% *}" = "$env_record_digest" ]
}

env_atomic() {
	env_new=$(mktemp "$2.new.XXXXXX") || return 1
	if ! cat "$1" > "$env_new" || ! chmod "$3" "$env_new" ||
		! sync -f "$env_new" || ! mv -f -- "$env_new" "$2" || ! sync -f "${2%/*}"
	then rm -f -- "$env_new"; return 1; fi
}

env_label() {
	podman inspect --format '{{index .Config.Labels "io.ajo.config-revision"}}' "$env_app" 9>&- 2>/dev/null
}

# The live file as a private copy with its values and record. A record whose
# digest no longer matches the live bytes gets a fresh revision.
env_current() {
	env_present=false
	if [ -e "$env_file" ] || [ -L "$env_file" ]; then
		env_copy "$env_file" "$env_work/current.env" || return 1
		env_present=true
	else : > "$env_work/current.env"; fi
	env_parse "$env_work/current.env" "$env_work/current.values" || return 1
	env_sum=$(sha256sum "$env_work/current.env") || return 1
	if [ -e "$env_metadata" ] || [ -L "$env_metadata" ]; then
		env_read "$env_metadata" || return 1
		if [ "$env_record_digest" = "${env_sum%% *}" ] && [ "$env_record_present" = "$env_present" ]; then
			cp "$env_metadata" "$env_work/current.json"
			return
		fi
	fi
	env_revision_new=$(env_random 16) || return 1
	env_state "$env_work/current.env" "$env_revision_new" "$env_present" "$env_work/current.json" &&
		env_atomic "$env_work/current.json" "$env_metadata" 0600
}

# The configuration the existing container runs, which a rollback restores.
env_prior() {
	env_container=0
	podman container exists "$env_app" 9>&- || env_container=$?
	case $env_container in
		1) ;;
		0)
			# Every launch labels its container, so an unlabeled one is refused.
			env_observed=$(env_label) && [ -n "$env_observed" ] || return 1
			env_read "$env_work/current.json" || return 1
			if [ "$env_record_revision" != "$env_observed" ]; then
				# The label proves the App is managed, but only its applied
				# snapshot knows the environment it runs.
				env_copy "$env_applied_env" "$env_work/before.env" &&
					env_copy "$env_applied_state" "$env_work/before.json" &&
					env_intact before && [ "$env_record_revision" = "$env_observed" ]
				return
			fi
			;;
		*) return 1 ;;
	esac
	cp "$env_work/current.env" "$env_work/before.env" && cp "$env_work/current.json" "$env_work/before.json"
}

# Whether the live file holds <side>'s bytes, or is absent when <side> was.
env_matches() {
	env_intact "$1" || return 1
	if [ "$env_record_present" = true ]; then
		env_private "$env_file" && cmp -s "$env_file" "$env_work/$1.env"
	else [ ! -e "$env_file" ] && [ ! -L "$env_file" ]; fi
}

# Snapshot bytes are copied, not consumed: recovery may repeat after reboot.
env_apply() {
	env_intact "$1" || return 1
	if [ "$env_record_present" = true ]; then
		env_atomic "$env_work/$1.env" "$env_file" 0600 || return 1
	else
		rm -f -- "$env_file" && sync -f "$env_environments" || return 1
	fi
	env_atomic "$env_work/$1.json" "$env_metadata" 0600 && env_matches "$1"
}

# The live file, its record and the running container's label are <side>'s.
env_running() {
	env_matches "$1" && cmp -s "$env_metadata" "$env_work/$1.json" || return 1
	env_observed=$(env_label) && [ -n "$env_observed" ] && [ "$env_observed" = "$env_record_revision" ]
}

env_snapshot() {
	env_atomic "$env_work/$1.env" "$env_applied_env" 0600 &&
		env_atomic "$env_work/$1.json" "$env_applied_state" 0600
}

# env_revision <app>: the recorded revision while the live file still has its
# bytes, otherwise nothing. A launcher labels its container with it.
env_revision() {
	env_at "$1"
	[ -e "$env_metadata" ] || [ -L "$env_metadata" ] || return 0
	env_read "$env_metadata" || return 1
	if [ "$env_record_present" = true ]; then
		env_private "$env_file" || return 1
		env_sum=$(sha256sum "$env_file") || return 1
	else
		[ ! -e "$env_file" ] && [ ! -L "$env_file" ] || return 0
		env_sum=$(sha256sum /dev/null) || return 1
	fi
	[ "${env_sum%% *}" != "$env_record_digest" ] || printf '%s\n' "$env_record_revision"
}

# env_project <app>: publish the names and applied state, never values. A
# name with no container runs no other revision: its first deployment reads
# the file as it is.
env_project() {
	env_at "$1"
	# Interrupted reads contain no durable state; the lock excludes a live
	# writer while exact helper-owned scratch directories are reclaimed.
	for env_scratch in "$env_snapshots"/.view.*; do
		[ -e "$env_scratch" ] || continue
		env_directory "$env_scratch" && rm -rf -- "$env_scratch" || return 1
	done
	env_work=$(mktemp -d "$env_snapshots/.view.XXXXXX") || return 1
	env_status=0
	if env_current; then
		env_deployed=true
		podman container exists "$env_app" 9>&- || { [ "$?" != 1 ] || env_deployed=false; }
		env_observed=$(env_label) || env_observed=
		jq -n --arg app "$env_app" --arg observed "$env_observed" --argjson deployed "$env_deployed" \
			--argjson generated "$(date -u +%s)" \
			--slurpfile config "$env_work/current.json" --slurpfile values "$env_work/current.values" \
			'{schema:"ajo.env.view/v1",target:$app,revision:$config[0].revision,
			present:$config[0].present,names:($values[0] | map(.name)),
			applied:(($deployed | not) or $observed == $config[0].revision),generated:$generated}' > "$env_work/view.json" 2>/dev/null &&
			env_atomic "$env_work/view.json" "$env_config/views/$env_app.json" 0644 || env_status=1
	else env_status=1; fi
	rm -rf -- "$env_work" || return 1
	return "$env_status"
}

# A request never admitted to a journal expires after the admission window.
# Journal-owned requests remain available until verified terminal cleanup.
env_sweep() {
	podman unshare sh -s -- "$env_config/requests" "$env_journals" "$(date -u +%s)" 9>&- <<'SWEEP'
set -eu
for request in "$1"/*.json; do
	[ -e "$request" ] || continue
	id=${request##*/}; id=${id%.json}
	case $id in '' | *[!0-9a-f]*) continue ;; esac
	[ "${#id}" -eq 32 ] || continue
	[ ! -e "$2/$id.json" ] && [ ! -L "$2/$id.json" ] || continue
	[ -f "$request" ] && [ ! -L "$request" ] &&
		[ "$(stat -c %u:%g:%a:%h "$request")" = 1000:1000:600:1 ] || continue
	modified=$(stat -c %Y "$request")
	[ "$((modified + 120))" -le "$3" ] || continue
	rm -f -- "$request"
done
sync -f "$1"
SWEEP
}

# env_prepare <id> <app> <config|deploy>: snapshot the configuration a
# rollback restores and the candidate to install. A config request is
# validated whole here, and its deadline becomes env_deadline; a deployment's
# candidate is the live file with an APP_SECRET. The candidate's APP_URL must
# be exactly an origin of the App's current manifest: the status is 2 when it
# is not. Nothing here writes the live file.
env_prepare() {
	env_at "$2" "$1"
	mkdir -m 0700 "$env_work" && env_current && env_prior || return 1
	env_deadline=0
	if [ "$3" = config ]; then
		# The only writable mount is the mapped App uid's request spool. A
		# bounded stable copy becomes operator-owned before any JSON parsing.
		podman unshare timeout -k 1 5 sh -s -- "$env_config/requests/$1.json" "$env_work/request.json" 9>&- <<'COPY' || return 1
set -eu
umask 077
source=$1; destination=$2
count=0
for request in "${source%/*}"/*.json; do
	[ -e "$request" ] || continue
	count=$((count + 1)); [ "$count" -le 4 ] || exit 1
done
[ -f "$source" ] && [ ! -L "$source" ] &&
	[ "$(stat -c %u:%g:%a:%h "$source")" = 1000:1000:600:1 ] &&
	[ "$(stat -c %s "$source")" -le 65536 ] || exit 1
identity=$(stat -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$source")
exec 3< "$source"
descriptor=/proc/self/fd/3
[ -f "$descriptor" ] || exit 1
opened=$(stat -L -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$descriptor")
[ "$identity" = "$opened" ] || exit 1
head -c 65537 "$descriptor" > "$destination"
head -c 65537 "$descriptor" > "$destination.again"
[ "$(stat -c %s "$destination")" -le 65536 ] && cmp -s "$destination" "$destination.again" &&
	[ "$opened" = "$(stat -L -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$descriptor")" ] &&
	[ "$identity" = "$(stat -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$source")" ] || exit 1
exec 3<&-
rm -f -- "$destination.again"
COPY
		jq -a -c -s 'if length == 1 then .[0] else error("one document required") end' \
			"$env_work/request.json" > "$env_work/canonical.json" 2>/dev/null &&
			cmp -s "$env_work/request.json" "$env_work/canonical.json" || return 1
		# A request names the revision of the view it was made from, or none
		# while the App has no view: an App nobody configured or deployed.
		env_unseen=true
		[ ! -e "$env_config/views/$2.json" ] && [ ! -L "$env_config/views/$2.json" ] || env_unseen=false
		jq -e --arg id "$1" --arg app "$2" --argjson now "$(date -u +%s)" --argjson unseen "$env_unseen" \
			--slurpfile desired "$env_work/current.json" '
			def key: type == "string" and test("^[A-Z][A-Z0-9_]{0,63}$") and (test("[\r\n]") | not) and
				(test("^(APP_URL|NODE_ENV|HOST|PORT|TRUST_PROXY|DATABASE_PATH)$|^AJO_") | not);
			keys == ["actor","deadline","id","remove","revision","schema","set","target"] and
			.schema == "ajo.env.request/v1" and .id == $id and .target == $app and
			(.actor | type == "string" and test("^[A-Za-z0-9_-]{1,64}$") and (test("[\r\n]") | not)) and
			(.revision == $desired[0].revision or (.revision == "" and $unseen)) and
			(.deadline | type == "number" and floor == . and . > $now and . <= $now + 120) and
			(.set | type == "array" and length <= 64 and all(.[];
				keys == ["name","value"] and (.name | key) and
				(.value | type == "string" and length > 0 and (test("[\u0000\r\n]") | not)) and
				(if .name == "APP_SECRET" then (.value | length >= 32 and test("[^[:space:]]") and
					. != "change-in-production" and . != "your-secret-key") else true end))) and
			(.remove | type == "array" and length <= 64 and all(.[]; key)) and
			([(.set[] | .name), .remove[]] as $names | ($names | length) > 0 and
				($names | unique | length) == ($names | length))' "$env_work/canonical.json" >/dev/null 2>&1 || return 1
		jq -n --slurpfile before "$env_work/current.values" --slurpfile request "$env_work/canonical.json" '
			$request[0] as $r | ($r.remove + ($r.set | map(.name))) as $changed |
			[$before[0][] | select(.name as $name | ($changed | index($name)) == null)] + $r.set |
			if length <= 64 then sort_by(.name) else error("keys") end' > "$env_work/candidate.values" 2>/dev/null &&
			jq -jr '.[] | .name + "=" + .value + "\n"' "$env_work/candidate.values" > "$env_work/candidate.env" 2>/dev/null &&
			[ "$(stat -c %s "$env_work/candidate.env")" -le 65536 ] &&
			env_parse "$env_work/candidate.env" "$env_work/validated.values" || return 1
		env_revision_new=$(env_random 16) &&
			env_state "$env_work/candidate.env" "$env_revision_new" true "$env_work/candidate.json" &&
			env_deadline=$(jq -r .deadline "$env_work/canonical.json") || return 1
	else
		env_secret || return 1
	fi
	env_served=0
	jq -e --slurpfile manifest "$env_origins/$2/origins.json" \
		'map(select(.name == "APP_URL") | .value) - $manifest[0].origins == []' \
		"$env_work/candidate.values" >/dev/null 2>&1 || env_served=$?
	case $env_served in 0) ;; 1) return 2 ;; *) return 1 ;; esac
	for env_path in "$env_work"/*; do sync -f "$env_path" || return 1; done
	sync -f "$env_work" && sync -f "$env_snapshots"
}

# A deployment's candidate is the live file, with a random APP_SECRET
# appended when it has none, within the bounds a config request enforces.
# Only the candidate holds the new line until env_install writes it, so a
# deployment that stops before replacement leaves the file as it was, and a
# rollback restores the file without it.
env_secret() {
	env_found=0
	jq -e 'any(.[]; .name == "APP_SECRET")' "$env_work/current.values" >/dev/null 2>&1 || env_found=$?
	case $env_found in
		0)
			cp "$env_work/current.env" "$env_work/candidate.env" && cp "$env_work/current.json" "$env_work/candidate.json" &&
				cp "$env_work/current.values" "$env_work/candidate.values"
			return
			;;
		1) ;;
		*) return 1 ;;
	esac
	env_last=$(tail -c 1 "$env_work/current.env") && env_value=$(env_random 32) || return 1
	cp "$env_work/current.env" "$env_work/candidate.env" || return 1
	[ -z "$env_last" ] || printf '\n' >> "$env_work/candidate.env" || return 1
	printf 'APP_SECRET=%s\n' "$env_value" >> "$env_work/candidate.env" &&
		[ "$(stat -c %s "$env_work/candidate.env")" -le 65536 ] &&
		env_parse "$env_work/candidate.env" "$env_work/candidate.values" || return 1
	env_revision_new=$(env_random 16) &&
		env_state "$env_work/candidate.env" "$env_revision_new" true "$env_work/candidate.json"
}

# env_check <id> <app> <config|deploy>: the live file is still what the
# replacement expects to find.
env_check() {
	env_at "$2" "$1"
	case $3 in config) env_matches before ;; *) env_matches current ;; esac
}

# env_install <id> <app> <config|deploy>: write the candidate. A deploy's
# candidate differs from the live file only by a generated APP_SECRET, and an
# unchanged file is left as it is.
env_install() {
	env_at "$2" "$1"
	case $3 in
		config) env_matches before && env_apply candidate ;;
		*) env_matches current && { env_matches candidate || env_apply candidate; } ;;
	esac
}

# Only a file this request knows (its snapshot, the file prepare read or its
# candidate) is replaced. An out-of-band SSH edit is not an undo target.
# Preserve the journal and require the operator to reconcile it instead of
# erasing new bytes.
env_restore() {
	env_at "$2" "$1"
	{ env_matches before || env_matches current || env_matches candidate; } && env_apply before
}

env_verify() { env_at "$2" "$1"; env_running candidate; }
env_restored() { env_at "$2" "$1"; env_running before && env_snapshot before; }
# A name with no container runs nothing: its candidate is applied once it is
# the live file and record, which its first deployment reads.
env_applied() {
	env_at "$2" "$1"
	env_found=0
	podman container exists "$env_app" 9>&- || env_found=$?
	case $env_found in
		0) env_running candidate && env_snapshot candidate ;;
		1) env_matches candidate && cmp -s "$env_metadata" "$env_work/candidate.json" ;;
		*) return 1 ;;
	esac
}

# env_missing <id> <app> <names> <defaults>: the names listed in the file
# <names>, one per line, that neither the platform nor the candidate supplies
# with a value, sorted and joined by spaces. The image configuration supplies
# a name in the file <defaults> only while the candidate does not list it:
# launch passes the candidate after the image, so an empty line there blanks
# the image's value. Only names leave the private files.
env_missing() {
	env_at "$2" "$1"
	# shellcheck disable=SC2154 # lib.sh assigns platform_names
	jq -Rrn --arg platform "$platform_names" --rawfile defaults "$4" \
		--slurpfile values "$env_work/candidate.values" '
		($values[0] | map(.name)) as $listed |
		(($platform | split(" ")) + ($values[0] | map(select(.value != "") | .name)) +
			($defaults | split("\n") | map(select(. != "" and (IN($listed[]) | not))))) as $supplied |
		[inputs | select(IN($supplied[]) | not)] | unique | join(" ")' "$3" 2>/dev/null
}

# Remove only this immutable request ID, never enumerate other App payloads.
env_discard() {
	env_at "$2" "$1"
	if [ -e "$env_work" ] || [ -L "$env_work" ]; then
		env_directory "$env_work" && rm -rf -- "$env_work" && sync -f "$env_snapshots" || return 1
	fi
	podman unshare sh -s -- "$env_config/requests/$1.json" 9>&- <<'REMOVE'
set -eu
rm -f -- "$1"
sync -f "${1%/*}"
REMOVE
}
