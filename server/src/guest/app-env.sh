#!/bin/sh
# Private environment files and deployment snapshots. Container replacement and
# recovery belong to app-deploy; this helper never starts or removes an App.
# shellcheck disable=SC2016
set -eu
LC_ALL=C
export LC_ALL
umask 077
root=/var/lib/ajo-ops/config
snapshots=/var/lib/ajo-ops/deploy/env
journals=/var/lib/ajo-ops/deploy/journals
environments=/var/lib/ajo-env

fail() { printf 'app-env: invalid or unavailable private configuration\n' >&2; exit 1; }
hold_name() {
	case $1 in
		*.ajo-legacy-*) hold_suffix=${1##*.ajo-legacy-} ;;
		*) return 1 ;;
	esac
	[ "${#hold_suffix}" -eq 32 ] || return 1
	case $hold_suffix in *[!0-9a-f]*) return 1 ;; esac
}
hex() { case $1 in '' | *[!0-9a-f]*) return 1 ;; esac; [ "${#1}" -eq 32 ]; }
name() {
	case $1 in '' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) return 1 ;; esac
	hold_name "$1" && return 1
	case ${1#*.} in *.*) return 1 ;; esac
	first=${1%%.*}; last=${1##*.}
	[ "${#first}" -le 32 ] && [ "${#last}" -le 32 ]
}
private() {
	[ -f "$1" ] && [ ! -L "$1" ] &&
		[ "$(stat -c %u:%g:%a:%h "$1")" = 1000:1000:600:1 ] &&
		[ "$(stat -c %s "$1")" -le 65536 ]
}
directory() { [ -d "$1" ] && [ ! -L "$1" ] && [ "$(stat -c %u:%g:%a "$1")" = 1000:1000:700 ]; }
random() {
	random_bytes=$(od -An -N16 -tx1 /dev/urandom) || return 1
	random_id=$(printf '%s' "$random_bytes" | tr -d ' \n')
	hex "$random_id" && printf '%s\n' "$random_id"
}
# Copy twice with a byte ceiling and compare identities and bytes. Neither an
# in-place writer nor a growing source can turn the private copy into a stream.
copy() {
	private "$1" || return 1
	identity=$(stat -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$1") || return 1
	head -c 65537 "$1" > "$2" && head -c 65537 "$1" > "$2.again" || return 1
	[ "$(stat -c %s "$2")" -le 65536 ] && cmp -s "$2" "$2.again" &&
		[ "$identity" = "$(stat -c %d:%i:%u:%g:%a:%h:%s:%Y:%Z "$1")" ] || return 1
	rm -f -- "$2.again"
}
# Values stay in private files, including jq input/output. jq diagnostics are
# deliberately discarded because its parser may quote the offending input.
parse() {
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
state() {
	sha256sum "$1" > "$4.digest" || return 1
	jq -n --arg target "$app" --arg revision "$2" --rawfile digest "$4.digest" --argjson present "$3" \
		'{schema:"ajo.env.state/v1",target:$target,revision:$revision,digest:($digest | split(" ")[0]),present:$present}' > "$4" 2>/dev/null || return 1
	rm -f -- "$4.digest"
}
validate_state() {
	private "$1" && jq -e --arg app "$app" '
		keys == ["digest","present","revision","schema","target"] and
		.schema == "ajo.env.state/v1" and .target == $app and
		(.revision | type == "string" and test("^[0-9a-f]{32}$")) and
		(.digest | type == "string" and test("^[0-9a-f]{64}$")) and
		(.present | type == "boolean")' "$1" >/dev/null 2>&1
}
atomic() {
	atomic_new=$(mktemp "$2.new.XXXXXX") || return 1
	if ! cat "$1" > "$atomic_new" || ! chmod "$3" "$atomic_new" ||
		! sync -f "$atomic_new" || ! mv -f -- "$atomic_new" "$2" || ! sync -f "${2%/*}"
	then rm -f -- "$atomic_new"; return 1; fi
}
current() {
	present=false
	if [ -e "$env" ] || [ -L "$env" ]; then
		copy "$env" "$work/current.env" || return 1
		present=true
	else : > "$work/current.env"; fi
	parse "$work/current.env" "$work/current.values" || return 1
	state "$work/current.env" 00000000000000000000000000000000 "$present" "$work/observed.json" || return 1
	if [ -e "$metadata" ] || [ -L "$metadata" ]; then
		validate_state "$metadata" || return 1
		if jq -e --slurpfile observed "$work/observed.json" \
			'.digest == $observed[0].digest and .present == $observed[0].present' "$metadata" >/dev/null 2>&1
		then cp "$metadata" "$work/current.json"; return; fi
	fi
	revision=$(random) || return 1
	state "$work/current.env" "$revision" "$present" "$work/current.json" &&
		atomic "$work/current.json" "$metadata" 0600
}
snapshot() {
	side=$1
	atomic "$work/$side.env" "$applied_env" 0600 &&
		atomic "$work/$side.json" "$applied_state" 0600
}
prior() {
	exists=0
	podman container exists "$app" 9>&- || exists=$?
	case $exists in
		1)
			cp "$work/current.env" "$work/before.env" && cp "$work/current.json" "$work/before.json"
			;;
		0)
			observed=$(podman inspect --format '{{index .Config.Labels "io.ajo.config-revision"}}' "$app" 9>&- 2>/dev/null) || return 1
			if [ -z "$observed" ]; then
				legacy=true
				cp "$work/current.env" "$work/before.env" && cp "$work/current.json" "$work/before.json"
				return
			fi
			hex "$observed" || return 1
			if jq -e --arg revision "$observed" '.revision == $revision' "$work/current.json" >/dev/null 2>&1; then
				cp "$work/current.env" "$work/before.env" && cp "$work/current.json" "$work/before.json"
			else
				# A revision label proves this is managed, but without its applied
				# snapshot the previous environment is unknowable. Only an
				# unlabeled container may enter the explicit legacy bootstrap.
				[ -e "$applied_state" ] && [ ! -L "$applied_state" ] &&
					[ -e "$applied_env" ] && [ ! -L "$applied_env" ] || return 1
				validate_state "$applied_state" && copy "$applied_env" "$work/before.env" || return 1
				cp "$applied_state" "$work/before.json" || return 1
				state "$work/before.env" "$observed" "$(jq -r .present "$work/before.json")" "$work/applied-check.json" || return 1
				jq -e --slurpfile check "$work/applied-check.json" --arg revision "$observed" \
					'.revision == $revision and .digest == $check[0].digest and .present == $check[0].present' \
					"$work/before.json" >/dev/null 2>&1 || return 1
			fi
			;;
		*) return 1 ;;
	esac
}
context() {
	directory "$work" && private "$work/context.json" &&
		jq -e --arg id "$id" --arg app "$app" '
		keys == ["deadline","id","kind","legacy","schema","target"] and
		.schema == "ajo.env.snapshot/v2" and .id == $id and .target == $app and
		(.kind == "config" or .kind == "deploy") and (.legacy | type == "boolean") and
		(.deadline | type == "number" and floor == . and . >= 0)' "$work/context.json" >/dev/null 2>&1 &&
		validate_state "$work/before.json" && validate_state "$work/candidate.json" &&
		private "$work/before.env" && private "$work/candidate.env" || return 1
	for side in before candidate; do
		sha256sum "$work/$side.env" > "$work/check.digest" || return 1
		jq -e --rawfile digest "$work/check.digest" '.digest == ($digest | split(" ")[0])' "$work/$side.json" >/dev/null 2>&1 || return 1
	done
	rm -f -- "$work/check.digest"
}
matches() {
	if jq -e .present "$work/$1.json" >/dev/null 2>&1; then
		private "$env" && cmp -s "$env" "$work/$1.env"
	else [ ! -e "$env" ] && [ ! -L "$env" ]; fi
}
apply() {
	# Snapshot bytes are copied, not consumed: recovery may repeat after reboot.
	if jq -e .present "$work/$1.json" >/dev/null 2>&1; then
		atomic "$work/$1.env" "$env" 0600 || return 1
	else
		rm -f -- "$env" && sync -f "$environments" || return 1
	fi
	atomic "$work/$1.json" "$metadata" 0600 && matches "$1"
}
project() {
	current || return 1
	observed=$(podman inspect --format '{{index .Config.Labels "io.ajo.config-revision"}}' "$app" 9>&- 2>/dev/null) || observed=
	hex "$observed" || observed=
	jq -n --arg app "$app" --arg observed "$observed" --argjson generated "$(date -u +%s)" \
		--slurpfile config "$work/current.json" --slurpfile values "$work/current.values" \
		'{schema:"ajo.env.view/v1",target:$app,revision:$config[0].revision,
		present:$config[0].present,names:($values[0] | map(.name)),
		applied:($observed == $config[0].revision),generated:$generated}' > "$work/view.json" 2>/dev/null &&
		atomic "$work/view.json" "$root/views/$app.json" 0644
}

[ "$(id -u)" = 1000 ] || fail
for path in "$root" "$root/private" "$snapshots" "$journals" "$environments"; do directory "$path" || fail; done
verb=${1-}
case $verb in
	sweep) [ "$#" -eq 1 ] || fail; app=; id= ;;
	revision | project)
		if [ "$#" -ne 2 ] || ! name "$2"; then fail; fi
		app=$2; id=
		;;
	prepare | check | install | restore | verify | restored | applied | publish | discard | deadline | legacy)
		if [ "$verb" = prepare ]; then [ "$#" -eq 4 ] || fail; else [ "$#" -eq 3 ] || fail; fi
		id=$2; app=$3
		if ! hex "$id" || ! name "$app"; then fail; fi
		;;
	*) fail ;;
esac
env=$environments/$app.env
metadata=$root/private/$app.json
applied_env=$root/private/$app.applied.env
applied_state=$root/private/$app.applied.json
work=$snapshots/$id
# A launcher may only read a revision. All writes run under the supervisor's
# lock; helpers inherit it briefly, while persistent Podman children do not.
if [ "$verb" != revision ]; then
	if [ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != /var/lib/ajo-ops/deploy/lock ] || ! flock 9; then fail; fi
fi
if [ "$verb" = sweep ]; then
	# A request never admitted to a journal expires after the admission window.
	# Journal-owned requests remain available until verified terminal cleanup.
	podman unshare sh -s -- "$root/requests" "$journals" "$(date -u +%s)" 9>&- <<'SWEEP' || fail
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
	exit 0
fi
if [ "$verb" = revision ]; then
	if [ ! -e "$metadata" ] && [ ! -L "$metadata" ]; then exit 0; fi
	validate_state "$metadata" || fail
	digest_file=$(mktemp "$root/private/.digest.XXXXXX") || fail
	trap 'rm -f -- "$digest_file"' EXIT HUP INT TERM
	if jq -e .present "$metadata" >/dev/null 2>&1; then
		private "$env" || fail
		sha256sum "$env" > "$digest_file" || fail
	else
		[ ! -e "$env" ] && [ ! -L "$env" ] || exit 0
		sha256sum /dev/null > "$digest_file" || fail
	fi
	jq -er --rawfile digest "$digest_file" 'select(.digest == ($digest | split(" ")[0])) | .revision' "$metadata" 2>/dev/null || true
	exit 0
fi
if [ "$verb" = project ]; then
	# Interrupted reads contain no durable state; the lock excludes a live
	# writer while exact helper-owned scratch directories are reclaimed.
	for scratch in "$snapshots"/.view.*; do
		[ -e "$scratch" ] || continue
		if ! directory "$scratch" || ! rm -rf -- "$scratch"; then fail; fi
	done
	work=$(mktemp -d "$snapshots/.view.XXXXXX") || fail
	trap 'rm -rf -- "$work"' EXIT HUP INT TERM
	project || fail
	exit 0
fi
if [ "$verb" = prepare ]; then
	kind=$4
	case $kind in config | deploy) ;; *) fail ;; esac
	if [ -e "$work" ] || [ -L "$work" ] || ! mkdir -m 0700 "$work"; then fail; fi
	legacy=false
	if ! current || ! prior; then fail; fi
	deadline=0
	if [ "$kind" = config ]; then
		# The only writable mount is the mapped App uid's request spool. A
		# bounded stable copy becomes operator-owned before any JSON parsing.
		podman unshare timeout -k 1 5 sh -s -- "$root/requests/$id.json" "$work/request.json" 9>&- <<'COPY' || fail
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
		if ! jq -a -c -s 'if length == 1 then .[0] else error("one document required") end' \
			"$work/request.json" > "$work/canonical.json" 2>/dev/null ||
			! cmp -s "$work/request.json" "$work/canonical.json"
		then
			fail
		fi
		jq -e --arg id "$id" --arg app "$app" --argjson now "$(date -u +%s)" --slurpfile desired "$work/current.json" '
			def key: type == "string" and test("^[A-Z][A-Z0-9_]{0,63}$") and (test("[\r\n]") | not) and
				(test("^(APP_URL|NODE_ENV|HOST|PORT|TRUST_PROXY|DATABASE_PATH)$|^AJO_") | not);
			keys == ["actor","deadline","id","remove","revision","schema","set","target"] and
			.schema == "ajo.env.request/v1" and .id == $id and .target == $app and
			(.actor | type == "string" and test("^[A-Za-z0-9_-]{1,64}$") and (test("[\r\n]") | not)) and
			.revision == $desired[0].revision and
			(.deadline | type == "number" and floor == . and . > $now and . <= $now + 120) and
			(.set | type == "array" and length <= 64 and all(.[];
				keys == ["name","value"] and (.name | key) and
				(.value | type == "string" and length > 0 and (test("[\u0000\r\n]") | not)) and
				(if .name == "APP_SECRET" then (.value | length >= 32 and test("[^[:space:]]") and
					. != "change-in-production" and . != "your-secret-key") else true end))) and
			(.remove | type == "array" and length <= 64 and all(.[]; key)) and
			([(.set[] | .name), .remove[]] as $names | ($names | length) > 0 and
				($names | unique | length) == ($names | length))' "$work/canonical.json" >/dev/null 2>&1 || fail
		jq -n --slurpfile before "$work/current.values" --slurpfile request "$work/canonical.json" '
			$request[0] as $r | ($r.remove + ($r.set | map(.name))) as $changed |
			[$before[0][] | select(.name as $name | ($changed | index($name)) == null)] + $r.set |
			if length <= 64 then sort_by(.name) else error("keys") end' > "$work/candidate.values" 2>/dev/null || fail
		jq -jr '.[] | .name + "=" + .value + "\n"' "$work/candidate.values" > "$work/candidate.env" 2>/dev/null || fail
		[ "$(stat -c %s "$work/candidate.env")" -le 65536 ] || fail
		parse "$work/candidate.env" "$work/validated.values" || fail
		revision=$(random) || fail
		state "$work/candidate.env" "$revision" true "$work/candidate.json" || fail
		deadline=$(jq -r .deadline "$work/canonical.json") || fail
	else
		if ! cp "$work/current.env" "$work/candidate.env" || ! cp "$work/current.json" "$work/candidate.json"; then fail; fi
	fi
	jq -n --arg id "$id" --arg app "$app" --arg kind "$kind" --argjson deadline "$deadline" --argjson legacy "$legacy" \
		'{schema:"ajo.env.snapshot/v2",id:$id,target:$app,kind:$kind,deadline:$deadline,legacy:$legacy}' > "$work/context.json" 2>/dev/null || fail
	for file in "$work"/*; do sync -f "$file" || fail; done
	if ! sync -f "$work" || ! sync -f "$snapshots"; then fail; fi
	exit 0
fi
if [ "$verb" = discard ]; then
	if [ -e "$work" ] || [ -L "$work" ]; then
		if ! directory "$work" || ! rm -rf -- "$work" || ! sync -f "$snapshots"; then fail; fi
	fi
	# Remove only this immutable request ID, never enumerate other App payloads.
	podman unshare sh -s -- "$root/requests/$id.json" 9>&- <<'REMOVE' || fail
set -eu
rm -f -- "$1"
sync -f "${1%/*}"
REMOVE
	exit 0
fi
if [ "$verb" = publish ]; then
	journal=$journals/$id.json
	private "$journal" || fail
	jq -n --arg id "$id" --arg app "$app" --slurpfile journal "$journal" \
		'{schema:"ajo.env.result/v1",id:$id,target:$app,state:$journal[0].state,
		detail:$journal[0].detail,generated:$journal[0].generated,finished:$journal[0].finished}' \
		> "$root/results/.$id.json" 2>/dev/null || fail
	if ! atomic "$root/results/.$id.json" "$root/results/$id.json" 0644 ||
		! rm -f -- "$root/results/.$id.json"
	then
		fail
	fi
	# Values are deliberately absent from this receipt. A separate private view
	# is refreshed after a verified replacement or on an explicit Owner read.
	exit 0
fi
context || fail
kind=$(jq -r .kind "$work/context.json") || fail
case $verb in
	deadline) jq -r .deadline "$work/context.json" ;;
	legacy) jq -r .legacy "$work/context.json" ;;
	check)
		case $kind in config) matches before ;; deploy) matches candidate ;; *) false ;; esac || fail
		;;
	install)
		case $kind in
			config) matches before && apply candidate ;;
			deploy) matches candidate ;;
			*) false ;;
		esac || fail
		;;
	restore)
		# An out-of-band SSH edit is not an undo target. Preserve the journal
		# and require the operator to reconcile it instead of erasing new bytes.
		if ! { matches before || matches candidate; } || ! apply before; then fail; fi
		;;
	verify | restored | applied)
		side=candidate
		[ "$verb" != restored ] || side=before
		if ! matches "$side" || ! validate_state "$metadata" || ! cmp -s "$metadata" "$work/$side.json"; then fail; fi
		observed=$(podman inspect --format '{{index .Config.Labels "io.ajo.config-revision"}}' "$app" 9>&- 2>/dev/null) || fail
		hex "$observed" || fail
		jq -e --arg revision "$observed" '.revision == $revision' "$work/$side.json" >/dev/null 2>&1 || fail
		[ "$verb" = verify ] || snapshot "$side" || fail
		;;
esac
