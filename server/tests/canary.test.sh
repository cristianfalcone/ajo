#!/bin/sh
# Contract suite for the canary tooling. Runs against a fake doctl and a fake
# curl, so it never touches an account, never touches a zone, and never costs
# anything.
#
# The property under test is the one the safety floor cares about: the eraser can
# only reach resources the state file names and its session marks as its own. A
# live host is safe not because the script is careful with names, but because
# the only path from a name to a delete is a DNS name the receipt declared before
# creating it, and that path deletes one exact match or nothing.
#
# That property has a creating half, and it is an ORDERING: a resource that came
# into existence before the state file could name it is a resource nothing can
# erase, which is the one-session cleanup broken at the only moment it matters.
# Order is not visible in the files afterwards -- both orders leave the same two
# lines on disk -- so the fakes log every call and snapshot the state file at the
# instant of the create, and the assertions read that.
set -eu

export LC_ALL=C

case $0 in
	*/*) test_parent=${0%/*} ;;
	*) test_parent=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_parent" && pwd -P) ||
	{ printf '[ajo] [error] canary test: cannot resolve test directory\n' >&2; exit 1; }
canary_dir=$test_dir/../canary

fail() {
	printf '[ajo] [error] canary test: %s\n' "$*" >&2
	exit 1
}

for canary_script in cleanup.sh verify.sh; do
	[ -f "$canary_dir/$canary_script" ] && [ ! -L "$canary_dir/$canary_script" ] ||
		fail "canary/$canary_script is missing or unsafe"
done

for required_command in awk grep jq mktemp printf rm sh sort; do
	command -v "$required_command" >/dev/null 2>&1 ||
		fail "required command not found: $required_command"
done

umask 077
test_root=$(mktemp -d /tmp/ajo-canary-test.XXXXXX) || fail 'cannot create test directory'
case $test_root in
	/tmp/ajo-canary-test.*) ;;
	*) fail 'unexpected test directory' ;;
esac

cleanup_test_root() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	case ${test_root:-} in
		/tmp/ajo-canary-test.*) rm -rf -- "$test_root" || cleanup_status=1 ;;
		*) cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup_test_root EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

fake_bin=$test_root/bin
world=$test_root/world
calls=$test_root/calls
argv=$test_root/argv
headers=$test_root/headers
mkdir -p "$fake_bin" "$world"

# A fake doctl backed by files. Existing resources are files under $world named
# <kind>.<id> holding the resource name, with a Droplet's tags in
# tags.droplet.<id>; a delete removes one, and deleting a tag untags every
# Droplet, as DigitalOcean does. Every invocation is appended to $calls, so a
# test can assert not only what happened but what was ATTEMPTED.
cat > "$fake_bin/doctl" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >> "$AJO_FAKE_CALLS"

world=$AJO_FAKE_WORLD
[ "$1" = compute ] || { [ "$1" = account ] && exit 0; exit 1; }
kind=$2
verb=$3
shift 3

target=
tag_filter=
previous=
for arg in "$@"; do
	[ "$previous" != --tag-name ] || tag_filter=$arg
	case $arg in
		-*) ;;
		*) [ -n "$target" ] || target=$arg ;;
	esac
	previous=$arg
done

case $kind in
	droplet) endpoint=droplets ;;
	image) endpoint=images ;;
	ssh-key) endpoint=account/keys ;;
	tag) endpoint=tags ;;
	*) endpoint=$kind ;;
esac
query_url=https://api.digitalocean.com/v2/$endpoint/$target

case $verb in
	get)
		if [ -n "${AJO_FAKE_QUERY_ERROR_FILE:-}" ]; then
			cat "$AJO_FAKE_QUERY_ERROR_FILE" >&2
			exit 1
		fi
		if [ "${AJO_FAKE_QUERY_FAIL:-0}" = 1 ] || [ -e "$world/.blind" ]; then
			printf 'Error: GET %s: 401 Unauthorized\n' "$query_url" >&2
			exit 1
		fi
		[ -f "$world/$kind.$target" ] || {
			case ${AJO_FAKE_ABSENT_FORMAT:-text} in
				json) printf '{"errors":[{"detail":"GET %s: 404 (request fixture) Not Found"}]}\n' "$query_url" >&2 ;;
				plain) printf 'GET %s: 404 Not Found\n' "$query_url" >&2 ;;
				text) printf 'Error: GET %s: 404 Not Found\n' "$query_url" >&2 ;;
				*) exit 2 ;;
			esac
			exit 1
		}
		name=$(cat -- "$world/$kind.$target")
		tags='[]'
		[ ! -f "$world/tags.$kind.$target" ] ||
			tags=$(jq -Rsc 'split("\n") | map(select(length > 0))' "$world/tags.$kind.$target")
		case $kind in
			tag)
				count=0
				for entry in "$world"/tags.droplet.*; do
					[ -e "$entry" ] || continue
					! grep -Fqx -- "$name" "$entry" || count=$((count + 1))
				done
				jq -cn --arg name "$name" --argjson count "$count" \
					'[{name: $name, resources: {count: $count}}]'
				;;
			image) jq -cn --arg id "$target" --arg name "$name" \
				'[{id: ($id | tonumber), name: $name, status: "available"}]' ;;
			*) jq -cn --arg id "$target" --arg name "$name" --argjson tags "$tags" \
				'[{id: ($id | tonumber), name: $name, tags: $tags}]' ;;
		esac
		;;
	delete)
		[ -f "$world/$kind.$target" ] || exit 1
		if [ "${AJO_FAKE_DELETE_LIES:-0}" = 1 ]; then
			exit 0
		fi
		# A delete that fails while the resource changes under it: the operator
		# removes the session tag, or the account stops answering.
		case ${AJO_FAKE_DELETE_FAIL:-} in
			untag) rm -f -- "$world/tags.$kind.$target"; exit 1 ;;
			blind) : > "$world/.blind"; exit 1 ;;
		esac
		rm -f -- "$world/$kind.$target" "$world/tags.$kind.$target"
		if [ "$kind" = tag ]; then
			for entry in "$world"/tags.droplet.*; do
				[ -e "$entry" ] || continue
				grep -Fvx -- "$target" "$entry" > "$entry.new" || :
				mv -- "$entry.new" "$entry"
			done
		fi
		[ "${AJO_FAKE_DELETE_REPLY_LOST:-0}" != 1 ] || exit 1
		;;
	list | list-user)
		for entry in "$world/$kind".*; do
			[ -e "$entry" ] || continue
			id=${entry##*/}
			id=${id#"$kind".}
			if [ -n "$tag_filter" ] &&
				! grep -Fqx -- "$tag_filter" "$world/tags.$kind.$id" 2>/dev/null
			then
				continue
			fi
			name=$(cat -- "$entry")
			printf '%s    %s\n' "$id" "$name"
		done
		# A producer that fails after partial output.
		[ "${AJO_FAKE_LIST_FAIL:-}" != "$kind" ] || exit 1
		# An empty list is a successful list. Without this the loop leaves the
		# failed [ -e ] as the exit status and every empty resource type looks
		# like an API error.
		exit 0
		;;
	*) exit 1 ;;
esac
FAKE
chmod 0755 "$fake_bin/doctl"

# Poll-count contracts do not need real wall-clock delays.
printf '#!/bin/sh\nexit 0\n' > "$fake_bin/sleep"
chmod 0755 "$fake_bin/sleep"

# A flush is part of the ordering dns.sh promises, so it is logged like a call.
cat > "$fake_bin/sync" <<'FAKE'
#!/bin/sh
printf 'sync %s\n' "$*" >> "$AJO_FAKE_CALLS"
FAKE
chmod 0755 "$fake_bin/sync"

# The Cloudflare half, same shape: the world is files holding each record's
# JSON, every invocation is logged, nothing leaves the machine. Its argv and the
# headers it reads from stdin are kept apart, so a test can prove where the token
# travelled. It also copies the state file at the moment a record is created,
# because that is the only place the ordering is observable -- after the call
# returns, "recorded then created" and "created then recorded" look identical.
cat > "$fake_bin/curl" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >> "$AJO_FAKE_ARGV"
method=GET
url=
body=
response_status=200
write_status=
trap '[ -z "$write_status" ] || printf "%s\n" "$response_status"' EXIT
while [ "$#" -gt 0 ]; do
	case $1 in
		-X) shift; method=${1:-GET} ;;
		-H) shift; [ "${1:-}" != @- ] || cat >> "$AJO_FAKE_HEADERS" ;;
		--data) shift; body=${1:-} ;;
		-w) shift; write_status=yes ;;
		--connect-timeout | --max-time) shift ;;
		-sS) ;;
		-s) ;;
		*) url=$1 ;;
	esac
	shift
done
printf 'curl %s %s\n' "$method" "$url" >> "$AJO_FAKE_CALLS"

world=$AJO_FAKE_WORLD

if [ "${AJO_FAKE_DNS_QUERY_FAIL:-0}" = 1 ] && [ "$method" = GET ]; then
	response_status=403
	printf '{"result":null,"success":false}\n'
	exit 0
fi

case $url in
	*'zones?name='*)
		# Losing the state file here rather than at the POST is what makes the
		# guard on the pending row observable: dns.sh resolves the zone before it
		# writes that row, so this fires while the row is still ahead of it
		# and no record exists yet.
		if [ "${AJO_FAKE_LOSE_STATE_EARLY:-0}" = 1 ] &&
			[ -n "${AJO_FAKE_WATCH:-}" ]
		then
			rm -f -- "$AJO_FAKE_WATCH"
			mkdir -p -- "$AJO_FAKE_WATCH"
		fi
		printf '{"result":[{"id":"aa11bb22cc33dd44ee55ff6600000001","name":"ajo.dev"}],"success":true}\n'
		exit 0
		;;
esac

record=${url##*/dns_records}
record=${record#/}

case $method in
	POST)
		if [ -n "${AJO_FAKE_WATCH:-}" ] && [ -f "${AJO_FAKE_WATCH:-}" ]; then
			cp -- "$AJO_FAKE_WATCH" "$AJO_FAKE_WATCH.at-create"
		fi
		# Losing the state file exactly here is the failure the ordering exists
		# for: the record is about to be real and its id has nowhere to go.
		if [ "${AJO_FAKE_LOSE_STATE:-0}" = 1 ]; then
			rm -f -- "$AJO_FAKE_WATCH"
			mkdir -p -- "$AJO_FAKE_WATCH"
		fi
		seq=$(cat "$world/.dns-seq" 2>/dev/null || echo 0)
		seq=$((seq + 1))
		printf '%s' "$seq" > "$world/.dns-seq"
		new=$(printf 'ff00ee11dd22cc33bb44aa5500000%03d' "$seq")
		printf '%s' "$body" > "$world/dnsrecord.$new"
		printf '{"result":{"id":"%s"},"success":true}\n' "$new"
		;;
	DELETE)
		if [ "${AJO_FAKE_DNS_DELETE_FAIL:-0}" = 1 ]; then
			response_status=403
			printf '{"result":null,"success":false}\n'
			exit 0
		fi
		[ -f "$world/dnsrecord.$record" ] || {
			response_status=404
			printf '{"result":null,"success":false}\n'
			exit 0
		}
		rm -f -- "$world/dnsrecord.$record"
		printf '{"result":{"id":"%s"},"success":true}\n' "$record"
		;;
	GET)
		case $record in
			'?'*)
				if [ "${AJO_FAKE_DNS_LIST_FAIL:-0}" = 1 ]; then
					response_status=403
					printf '{"result":null,"success":false}\n'
					exit 0
				fi
				query_type=
				query_name=
				query_content=
				saved_ifs=$IFS
				IFS='&'
				for pair in ${record#\?}; do
					case $pair in
						type=*) query_type=${pair#type=} ;;
						name=*) query_name=${pair#name=} ;;
						content=*) query_content=${pair#content=} ;;
						*) exit 1 ;;
					esac
				done
				IFS=$saved_ifs
				for entry in "$world"/dnsrecord.*; do
					[ -e "$entry" ] || continue
					jq -c --arg id "${entry##*/dnsrecord.}" '. + {id: $id}' "$entry"
				done | jq -sc --arg type "$query_type" --arg name "$query_name" \
					--arg content "$query_content" '{success: true, result: map(select(
						.type == $type and .name == $name and
						($content == "" or .content == $content)))}'
				;;
			*)
				[ -f "$world/dnsrecord.$record" ] || {
					response_status=404
					printf '{"result":null,"success":false}\n'
					exit 0
				}
				jq -c --arg id "$record" '{success: true, result: (. + {id: $id})}' \
					"$world/dnsrecord.$record"
				;;
		esac
		;;
	*) exit 1 ;;
esac
FAKE
chmod 0755 "$fake_bin/curl"

PATH=$fake_bin:$PATH
export PATH AJO_FAKE_CALLS AJO_FAKE_WORLD AJO_FAKE_ARGV AJO_FAKE_HEADERS
AJO_FAKE_CALLS=$calls
AJO_FAKE_WORLD=$world
AJO_FAKE_ARGV=$argv
AJO_FAKE_HEADERS=$headers

reset_world() {
	rm -rf -- "$world" "$calls" "$argv" "$headers"
	mkdir -p "$world"
	: > "$calls"
	unset AJO_FAKE_DELETE_LIES AJO_FAKE_WATCH AJO_FAKE_LOSE_STATE AJO_FAKE_LIST_FAIL
	unset AJO_FAKE_QUERY_FAIL AJO_FAKE_DNS_QUERY_FAIL AJO_FAKE_DNS_DELETE_FAIL
	unset AJO_FAKE_QUERY_ERROR_FILE AJO_FAKE_ABSENT_FORMAT AJO_FAKE_DELETE_REPLY_LOST
	unset AJO_FAKE_DELETE_FAIL AJO_FAKE_DNS_LIST_FAIL
}

# Every receipt here belongs to one session. Its mark is the tag without the
# trailing -<digits>.
session=fixture.canary-1
mark=fixture.canary
token=fixture-cf-token

# receipt <file> [rows]: the session row, then rows given with \t and \n escapes.
receipt() { printf 'session\t%s\n%b' "$session" "${2:-}" > "$1"; }

named() { printf '%s' "$3" > "$world/$1.$2"; }
tagged() { printf '%s\n' "$2" >> "$world/tags.droplet.$1"; }
# A resource that carries this session's mark: the session tag on a Droplet,
# the session tag as an SSH key's or tag's name, the mark leading an image name.
exists() {
	case $1 in
		droplet) named droplet "$2" "fixture-$2"; tagged "$2" "$session" ;;
		image) named image "$2" "$mark-$2" ;;
		ssh-key) named ssh-key "$2" "$session" ;;
		*) named "$1" "$2" "$2" ;;
	esac
}
# record <id> <name> <address>: an A record in the zone.
record() {
	jq -cn --arg name "$2" --arg content "$3" \
		'{type: "A", name: $name, content: $content, ttl: 60, proxied: false}' \
		> "$world/dnsrecord.$1"
}

passed=0
ok() {
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$1"
}

run_cleanup() {
	set +e
	CF_API_TOKEN=$token sh "$canary_dir/cleanup.sh" "$@" > "$test_root/out" 2> "$test_root/err"
	cleanup_status=$?
	set -e
}

run_verify() {
	set +e
	CF_API_TOKEN=$token sh "$canary_dir/verify.sh" "$@" > "$test_root/out" 2> "$test_root/err"
	verify_status=$?
	set -e
}

# --- cleanup.sh -------------------------------------------------------------

reset_world
exists droplet 111
exists image 222
receipt "$test_root/state.tsv" 'droplet\t111\nimage\t222\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'cleanup rejected a state file it should have erased'
[ ! -e "$world/droplet.111" ] || fail 'cleanup left the droplet behind'
[ ! -e "$world/image.222" ] || fail 'cleanup left the image behind'
if grep -q '^curl ' "$calls"; then fail 'cleanup queried Cloudflare for a receipt without DNS'; fi
ok 'cleanup deletes every recorded resource'

# The floor property. A live host is in the world but not in the state file, and
# no invocation may so much as mention it.
reset_world
exists droplet 111
exists droplet 900000001
receipt "$test_root/state.tsv" 'droplet\t111\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'cleanup failed on a valid state file'
[ -e "$world/droplet.900000001" ] ||
	fail 'CLEANUP DELETED A RESOURCE THAT WAS NOT IN THE STATE FILE'
grep -Fq 900000001 "$calls" &&
	fail 'cleanup referred to a resource outside the state file'
ok 'cleanup cannot touch, or even name, a resource outside the state file'

reset_world
receipt "$test_root/state.tsv" 'droplet\t111\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] ||
	fail 'cleanup failed when the resource was already gone'
ok 'cleanup is idempotent: an absent resource is success, not an error'

reset_world
exists droplet 111
receipt "$test_root/state.tsv" 'droplet\t111\n'
run_cleanup "$test_root/state.tsv"
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'a second cleanup run failed'
ok 'cleanup can be run twice'

# A delete that returns success and changes nothing is the failure mode the
# whole design exists to catch, so it must not be reported as a clean teardown.
reset_world
exists droplet 111
AJO_FAKE_DELETE_LIES=1
export AJO_FAKE_DELETE_LIES
receipt "$test_root/state.tsv" 'droplet\t111\n'
run_cleanup "$test_root/state.tsv"
unset AJO_FAKE_DELETE_LIES
[ "$cleanup_status" -ne 0 ] ||
	fail 'cleanup reported success while the resource still existed'
grep -Fq 'still exists' "$test_root/err" ||
	fail 'cleanup did not say the resource survived'
ok 'cleanup fails loudly when a delete reports success and does nothing'

reset_world
run_cleanup "$test_root/does-not-exist.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup accepted a missing state file'
ok 'cleanup refuses a state file that is not there'

reset_world
: > "$test_root/empty.tsv"
run_cleanup "$test_root/empty.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'cleanup failed on an empty state file'
ok 'cleanup accepts an empty state file'

# A regular file, deliberately: the eraser has to be re-runnable from a cold
# shell tomorrow, and a pipe or a device cannot be read twice.
reset_world
run_cleanup /dev/null
[ "$cleanup_status" -ne 0 ] || fail 'cleanup accepted a state file it cannot re-read'
ok 'cleanup refuses a state file that is not a regular file'

# Actual doctl error formats must confirm the exact resource, both after a
# successful delete and on a repeated cleanup. The four API paths differ.
for absent_format in json text plain; do
	reset_world
	AJO_FAKE_ABSENT_FORMAT=$absent_format
	export AJO_FAKE_ABSENT_FORMAT
	receipt "$test_root/state.tsv" 'droplet\t111\nimage\t222\nssh-key\t333\ntag\tfixture.canary-1\n'
	exists droplet 111
	exists image 222
	exists ssh-key 333
	exists tag fixture.canary-1
	run_cleanup "$test_root/state.tsv"
	[ "$cleanup_status" -eq 0 ] ||
		fail "cleanup could not confirm deletion from doctl $absent_format errors"
	[ "$(grep -c ' delete ' "$calls")" -eq 4 ] ||
		fail "cleanup used an unexpected deletion count with $absent_format"
	for resource in droplet.111 image.222 ssh-key.333 tag.fixture.canary-1; do
		[ ! -e "$world/$resource" ] || fail "cleanup left $resource behind"
	done
	run_cleanup "$test_root/state.tsv"
	[ "$cleanup_status" -eq 0 ] ||
		fail "repeated cleanup rejected confirmed absence in $absent_format"
	[ "$(grep -c ' delete ' "$calls")" -eq 4 ] ||
		fail 'repeated cleanup attempted another deletion of an absent resource'
done
ok 'exact JSON and legacy 404s confirm all four resource types and repeated cleanup'

# Error bodies and unrelated endpoints are not authority for this resource.
# Keep the resource present: no rejected response may reach DELETE.
while IFS='|' read -r query_case query_error; do
	reset_world
	exists droplet 111
	receipt "$test_root/state.tsv" 'droplet\t111\n'
	printf '%s\n' "$query_error" > "$test_root/query-error"
	AJO_FAKE_QUERY_ERROR_FILE=$test_root/query-error
	export AJO_FAKE_QUERY_ERROR_FILE
	run_cleanup "$test_root/state.tsv"
	[ "$cleanup_status" -ne 0 ] || fail "cleanup accepted unconfirmed query: $query_case"
	[ -f "$world/droplet.111" ] || fail "cleanup deleted after unconfirmed query: $query_case"
	if grep -q ' delete ' "$calls"; then fail "cleanup attempted deletion after $query_case"; fi
	grep -Fq 'cannot query' "$test_root/err" || fail "cleanup hid query failure: $query_case"
done <<'QUERY_ERRORS'
json-auth|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 401 Unauthorized"}]}
json-forbidden|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 403 Forbidden"}]}
json-server-body404|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 500 Internal Server Error; upstream returned 404"}]}
json-network|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: dial tcp: timeout; status 404 unavailable"}]}
json-wrong-id|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/112: 404 Not Found"}]}
json-wrong-kind|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/images/111: 404 Not Found"}]}
json-wrong-origin|{"errors":[{"detail":"GET https://other.example/v2/droplets/111: 404 Not Found"}]}
json-wrong-method|{"errors":[{"detail":"DELETE https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}]}
json-status-prefix|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 4040 Unknown"}]}
json-empty|{"errors":[]}
json-object|{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}
json-bare-array|[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}]
json-errors-not-array|{"errors":{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}}
json-null-detail|{"errors":[{"detail":null}]}
json-malformed|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}}
json-multiple-errors|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"},{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 500 Internal Server Error"}]}
json-multiple-values|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}]} {"errors":[]}
json-body-newline|{"errors":[{"detail":"GET https://api.digitalocean.com/v2/droplets/111: 500 Internal Server Error\nGET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"}]}
legacy-auth|Error: GET https://api.digitalocean.com/v2/droplets/111: 401 Unauthorized
legacy-server-body404|Error: GET https://api.digitalocean.com/v2/droplets/111: 500 Internal Server Error; upstream returned 404
legacy-network|Error: GET https://api.digitalocean.com/v2/droplets/111: dial tcp: timeout; status 404 unavailable
legacy-wrong-id|Error: GET https://api.digitalocean.com/v2/droplets/112: 404 Not Found
legacy-wrong-kind|Error: GET https://api.digitalocean.com/v2/images/111: 404 Not Found
legacy-wrong-origin|Error: GET https://other.example/v2/droplets/111: 404 Not Found
legacy-wrong-method|Error: DELETE https://api.digitalocean.com/v2/droplets/111: 404 Not Found
legacy-status-prefix|Error: GET https://api.digitalocean.com/v2/droplets/111: 4040 Unknown
legacy-body-quote|Error: upstream failure mentioning "GET https://api.digitalocean.com/v2/droplets/111: 404 Not Found"
QUERY_ERRORS
ok 'malformed, ambiguous, unrelated and non-404 query errors preserve the resource'

# A DELETE reply can be lost after its mutation. JSON absence then finishes
# cleanup without repeating DELETE or changing its dependency order.
reset_world
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
exists droplet 111
receipt "$test_root/state.tsv" 'droplet\t111\ndns-pending\tcanary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000001\n'
AJO_FAKE_ABSENT_FORMAT=json
AJO_FAKE_DELETE_REPLY_LOST=1
export AJO_FAKE_ABSENT_FORMAT AJO_FAKE_DELETE_REPLY_LOST
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'cleanup could not confirm a lost DELETE reply through JSON'
[ ! -e "$world/dnsrecord.ff00ee11dd22cc33bb44aa5500000001" ] &&
	[ ! -e "$world/droplet.111" ] || fail 'cleanup left a recorded resource behind'
[ "$(grep -c '^compute droplet delete ' "$calls")" -eq 1 ] || fail 'cleanup repeated a completed deletion'
awk '
	/^curl DELETE / { dns_deleted = 1 }
	/^compute droplet delete / { if (!dns_deleted) bad = 1; host_deleted = 1 }
	END { exit !host_deleted || bad }
' "$calls" || fail 'cleanup released the host before deleting its DNS'
ok 'JSON confirmation resolves a lost DELETE reply once, preserving DNS-first order'

reset_world
exists droplet 111
receipt "$test_root/state.tsv" 'droplet\t111\n'
export AJO_FAKE_QUERY_FAIL=1
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup treated an authentication failure as confirmed absence'
[ -e "$world/droplet.111" ] || fail 'cleanup mutated a resource after a failed query'
grep -Fq 'cannot query' "$test_root/err" || fail 'cleanup did not explain its query failure'
ok 'query errors are not absence and do not authorize deletion'

reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000001\ndroplet\t111\n'
export AJO_FAKE_DNS_QUERY_FAIL=1
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup treated failed DNS lookup as absence'
[ -e "$world/droplet.111" ] || fail 'cleanup released the host after an unverified DNS lookup'
grep -Fq 'cannot query' "$test_root/err" || fail 'cleanup did not explain its DNS query failure'
ok 'failed DNS verification prevents host deletion'

reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000001\ndroplet\t111\n'
export AJO_FAKE_DNS_DELETE_FAIL=1
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup ignored failed DNS deletion'
[ -e "$world/droplet.111" ] || fail 'cleanup released the host while its DNS survived'
ok 'failed DNS deletion preserves the referenced host'

# --- cleanup.sh: ownership ----------------------------------------------------

# A receipt names its session first, and every resource must carry that
# session's mark on the same GET that proves it exists. A mistyped or foreign ID
# is refused and never deleted; the rows that are the session's still go.
reset_world
exists droplet 111
named image 222 prod-2026
named droplet 333 fixture-333
named ssh-key 444 production-key
exists tag other.canary-2
receipt "$test_root/state.tsv" 'droplet\t111\nimage\t222\ndroplet\t333\nssh-key\t444\ntag\tother.canary-2\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup reported success after refusing foreign resources'
[ -e "$world/image.222" ] || fail 'CLEANUP DELETED AN IMAGE WHOSE NAME LACKS THE SESSION MARK'
[ -e "$world/droplet.333" ] || fail 'CLEANUP DELETED A DROPLET WITHOUT THE SESSION TAG'
[ -e "$world/ssh-key.444" ] || fail 'CLEANUP DELETED AN SSH KEY NOT NAMED FOR THE SESSION'
[ -e "$world/tag.other.canary-2" ] || fail 'CLEANUP DELETED A TAG THAT IS NOT THE SESSION TAG'
[ ! -e "$world/droplet.111" ] || fail 'cleanup stopped instead of refusing only the foreign rows'
for refused in 'image 222' 'droplet 333' 'ssh-key 444' 'tag other.canary-2'; do
	grep -Fq "refusing $refused" "$test_root/err" || fail "cleanup did not refuse $refused"
	if grep -Fq "compute ${refused% *} delete -f ${refused#* }" "$calls"; then
		fail "cleanup attempted to delete $refused"
	fi
done
ok 'cleanup refuses an image, Droplet, SSH key or tag without the session mark'

reset_world
exists droplet 111
printf 'droplet\t111\n' > "$test_root/state.tsv"
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup accepted a receipt without a session row'
[ -e "$world/droplet.111" ] && [ ! -s "$calls" ] ||
	fail 'cleanup reached the API for a receipt without a session row'
ok 'cleanup refuses a receipt that does not start with its session row'

# Deleting a tag untags every resource, and the session tag is how verify.sh
# finds a Droplet whose create reply was lost. While the tag still tags one,
# cleanup keeps it and fails, and verify reports the stray.
reset_world
exists droplet 111
exists droplet 900000003
exists tag "$session"
receipt "$test_root/state.tsv" "droplet\t111\ntag\t$session\n"
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup reported success while its tag still tagged a Droplet'
[ -e "$world/tag.$session" ] || fail 'CLEANUP DELETED THE SESSION TAG WHILE IT STILL TAGGED A DROPLET'
[ ! -e "$world/droplet.111" ] || fail 'cleanup left the recorded droplet behind'
grep -Fq "refusing tag $session: it still tags 1 resources" "$test_root/err" ||
	fail 'cleanup did not say the tag still tags a resource'
if grep -Fq 'compute tag delete' "$calls"; then fail 'cleanup attempted to delete a tag in use'; fi
run_verify "$test_root/state.tsv"
[ "$verify_status" -ne 0 ] || fail 'VERIFY PASSED AFTER CLEANUP WITH A STRAY TAGGED DROPLET'
grep -Fq 'SURVIVED in droplets' "$test_root/err" || fail 'verify did not report the stray Droplet'
ok 'cleanup keeps a session tag that still tags a Droplet, so verify finds it'

# A retry is a delete like the first one: it needs the same ownership proof. A
# resource that lost the session mark, or a GET that failed, after a failed
# DELETE stops the row instead of repeating it.
for delete_failure in untag blind; do
	reset_world
	exists droplet 111
	receipt "$test_root/state.tsv" 'droplet\t111\n'
	AJO_FAKE_DELETE_FAIL=$delete_failure
	export AJO_FAKE_DELETE_FAIL
	run_cleanup "$test_root/state.tsv"
	unset AJO_FAKE_DELETE_FAIL
	[ "$cleanup_status" -ne 0 ] || fail "cleanup reported success after a failed delete ($delete_failure)"
	[ -e "$world/droplet.111" ] || fail "cleanup deleted the droplet after a failed delete ($delete_failure)"
	[ "$(grep -c '^compute droplet delete ' "$calls")" -eq 1 ] ||
		fail "CLEANUP RETRIED A DELETE WITHOUT OWNERSHIP PROOF ($delete_failure)"
done
ok 'a retry after a failed delete requires the session mark again'

reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 www.ajo.dev 203.0.113.9
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000001\ndroplet\t111\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup accepted a DNS record the receipt never declared'
[ -e "$world/dnsrecord.ff00ee11dd22cc33bb44aa5500000001" ] ||
	fail 'CLEANUP DELETED A DNS RECORD THE RECEIPT NEVER DECLARED'
[ -e "$world/droplet.111" ] || fail 'cleanup released the host after refusing its DNS row'
grep -Fq 'refusing dns ff00ee11dd22cc33bb44aa5500000001' "$test_root/err" ||
	fail 'cleanup did not refuse the undeclared DNS record'
ok 'cleanup refuses a DNS record with an undeclared name and preserves hosts'

# --- cleanup.sh: pending DNS --------------------------------------------------

# A crash after the POST leaves only the pending row. The record is found by
# exact name and address and deleted before any Droplet; a record with the same
# name and another address is not this session's.
reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
record ee00dd11cc22bb33aa44ff5500000002 canary.ajo.dev 203.0.113.10
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndroplet\t111\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] ||
	fail "cleanup failed on a pending DNS row: $(cat "$test_root/err")"
[ ! -e "$world/dnsrecord.ff00ee11dd22cc33bb44aa5500000001" ] ||
	fail 'CLEANUP LEFT THE RECORD A PENDING ROW DECLARED'
[ -e "$world/dnsrecord.ee00dd11cc22bb33aa44ff5500000002" ] ||
	fail 'cleanup deleted a record whose address the receipt did not declare'
[ ! -e "$world/droplet.111" ] || fail 'cleanup left the droplet behind'
awk '
	/^curl DELETE / { dns_deleted = 1 }
	/^compute droplet delete / { if (!dns_deleted) bad = 1; host_deleted = 1 }
	END { exit !host_deleted || bad }
' "$calls" || fail 'cleanup released the host before deleting its pending DNS'
ok 'a pending row alone deletes its exact record before any Droplet'

reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
record ff00ee11dd22cc33bb44aa5500000002 canary.ajo.dev 203.0.113.9
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndroplet\t111\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup accepted an ambiguous pending DNS row'
[ -e "$world/dnsrecord.ff00ee11dd22cc33bb44aa5500000001" ] &&
	[ -e "$world/dnsrecord.ff00ee11dd22cc33bb44aa5500000002" ] ||
	fail 'cleanup deleted a record from an ambiguous match'
[ -e "$world/droplet.111" ] || fail 'cleanup released the host after an ambiguous DNS match'
if grep -q 'DELETE\| delete ' "$calls"; then fail 'cleanup deleted after an ambiguous DNS match'; fi
grep -Fq 'more than one record' "$test_root/err" || fail 'cleanup did not name the ambiguity'
ok 'two records matching a pending row stop cleanup with the host preserved'

reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
record ff00ee11dd22cc33bb44aa5500000002 app.canary.ajo.dev 203.0.113.9
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000001\ndns-pending\tapp.canary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000002\ndroplet\t111\n'
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail "cleanup failed on two DNS rows: $(cat "$test_root/err")"
[ "$(grep -c 'zones?name=' "$calls")" -eq 1 ] || fail 'cleanup resolved the zone more than once'
ok 'cleanup resolves the zone once for every DNS row'

# The token travels on curl's stdin and only to the one Cloudflare origin and
# zone; the former environment overrides must not redirect it.
reset_world
exists droplet 111
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
receipt "$test_root/state.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\ndns\tff00ee11dd22cc33bb44aa5500000001\ndroplet\t111\n'
AJO_DNS_API=http://127.0.0.1:1
AJO_DNS_ZONE=example.com
export AJO_DNS_API AJO_DNS_ZONE
run_cleanup "$test_root/state.tsv"
unset AJO_DNS_API AJO_DNS_ZONE
[ "$cleanup_status" -eq 0 ] || fail "cleanup failed on a DNS receipt: $(cat "$test_root/err")"
grep -q '^curl ' "$calls" || fail 'nothing reached the fake Cloudflare API'
if grep '^curl ' "$calls" | grep -Fqv ' https://api.cloudflare.com/client/v4/'; then
	fail 'A CLOUDFLARE REQUEST LEFT FOR ANOTHER ORIGIN'
fi
grep -Fq 'zones?name=ajo.dev' "$calls" || fail 'cleanup did not query the ajo.dev zone'
if grep -Fq example.com "$calls"; then fail 'cleanup followed a zone override'; fi
if grep -Fq "$token" "$argv"; then fail 'A CLOUDFLARE REQUEST CARRIED THE TOKEN IN ITS ARGUMENTS'; fi
grep -Fqx "Authorization: Bearer $token" "$headers" || fail 'the token did not reach curl on stdin'
ok 'the Cloudflare token stays off argv and goes only to the literal origin and zone'

# --- verify.sh --------------------------------------------------------------

reset_world
named droplet 900000001 ajo-server
receipt "$test_root/receipt.tsv"
run_verify "$test_root/receipt.tsv"
[ "$verify_status" -eq 0 ] || fail "verify failed on a clean account: $(cat "$test_root/err")"
ok 'verify passes when nothing of the session survives'

reset_world
named droplet 900000001 ajo-server
named image 999 fixture.canary-7
receipt "$test_root/receipt.tsv"
run_verify "$test_root/receipt.tsv"
[ "$verify_status" -ne 0 ] || fail 'verify passed with a surviving canary image'
grep -Fq 'SURVIVED in images' "$test_root/err" || fail 'verify did not name the survivor'
ok 'verify fails when a resource matching the session mark survives'

# A Droplet whose create reply was lost has no ID in the receipt, and its name
# need not carry the mark; the session tag still finds it.
reset_world
named droplet 900000002 canary.ajo.dev
tagged 900000002 "$session"
receipt "$test_root/receipt.tsv"
run_verify "$test_root/receipt.tsv"
[ "$verify_status" -ne 0 ] || fail 'VERIFY MISSED A TAGGED DROPLET WHOSE NAME LACKS THE MARK'
grep -Fq 'SURVIVED in droplets' "$test_root/err" || fail 'verify did not name the tagged survivor'
ok 'verify finds a surviving Droplet by the session tag'

# And a Droplet that carries the mark in its name without the tag.
reset_world
named droplet 900000002 fixture.canary-web
receipt "$test_root/receipt.tsv"
run_verify "$test_root/receipt.tsv"
[ "$verify_status" -ne 0 ] || fail 'VERIFY MISSED AN UNTAGGED DROPLET NAMED WITH THE MARK'
grep -Fq 'SURVIVED in named droplets' "$test_root/err" || fail 'verify did not name the marked survivor'
ok 'verify finds a surviving Droplet by the session mark in its name'

reset_world
record ff00ee11dd22cc33bb44aa5500000001 canary.ajo.dev 203.0.113.9
receipt "$test_root/receipt.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\n'
run_verify "$test_root/receipt.tsv"
[ "$verify_status" -ne 0 ] || fail 'VERIFY MISSED A SURVIVING DNS RECORD'
grep -Fq 'SURVIVED in dns: canary.ajo.dev' "$test_root/err" ||
	fail 'verify did not name the surviving DNS record'
ok 'verify finds a surviving DNS record by the name the receipt declared'

# A failed Cloudflare query is not a clean zone: neither the zone lookup nor the
# record listing.
for dns_failure in AJO_FAKE_DNS_QUERY_FAIL:'cannot query the ajo.dev zone' \
	AJO_FAKE_DNS_LIST_FAIL:'cannot list DNS records named canary.ajo.dev'
do
	reset_world
	receipt "$test_root/receipt.tsv" 'dns-pending\tcanary.ajo.dev\t203.0.113.9\n'
	export "${dns_failure%%:*}=1"
	run_verify "$test_root/receipt.tsv"
	unset "${dns_failure%%:*}"
	[ "$verify_status" -ne 0 ] || fail "VERIFY PASSED WITH A FAILED DNS QUERY (${dns_failure%%:*})"
	grep -Fq "${dns_failure#*:}" "$test_root/err" || fail "verify did not report: ${dns_failure#*:}"
done
ok 'verify fails when the zone lookup or the DNS record listing fails'

reset_world
named droplet 900000001 ajo-server
receipt "$test_root/receipt.tsv"
printf 'droplet\t900000001\n' > "$test_root/protected.tsv"
run_verify "$test_root/receipt.tsv" "$test_root/protected.tsv"
[ "$verify_status" -eq 0 ] || fail 'verify failed with the protected droplet present'
ok 'verify accepts an account whose protected resources are intact'

# The other half of clean. A canary that destroyed the live host would otherwise
# report a beautifully empty account.
reset_world
receipt "$test_root/receipt.tsv"
printf 'droplet\t900000001\n' > "$test_root/protected.tsv"
run_verify "$test_root/receipt.tsv" "$test_root/protected.tsv"
[ "$verify_status" -ne 0 ] || fail 'verify passed while the protected droplet was gone'
grep -Fq 'PROTECTED DROPLET' "$test_root/err" ||
	fail 'verify did not name the missing protected droplet'
ok 'verify fails when a protected resource was destroyed'

# A file whose last line has no trailing newline is what an editor, a heredoc or
# a `printf` without the final \n produces. Read without the `|| [ -n ... ]`
# guard, that row is read into the variables and then dropped -- and it is the
# LAST row, so the resource nobody checked is whichever one was added most
# recently. The droplet exists here so only the unterminated row can fail.
reset_world
named droplet 900000001 ajo-server
receipt "$test_root/receipt.tsv"
printf 'droplet\t900000001\nssh-key\t222' > "$test_root/protected.tsv"
run_verify "$test_root/receipt.tsv" "$test_root/protected.tsv"
[ "$verify_status" -ne 0 ] ||
	fail 'VERIFY SKIPPED THE LAST PROTECTED ROW BECAUSE IT HAD NO TRAILING NEWLINE'
grep -Fq 'PROTECTED SSH KEY' "$test_root/err" ||
	fail 'verify did not name the missing protected ssh key'
ok 'verify reads the last protected row even with no trailing newline'

# A listing that fails after partial output is not evidence the address is
# still assigned.
reset_world
named reserved-ip 203.0.113.7 900000001
receipt "$test_root/receipt.tsv"
printf 'reserved-ip\t203.0.113.7\n' > "$test_root/protected.tsv"
run_verify "$test_root/receipt.tsv" "$test_root/protected.tsv"
[ "$verify_status" -eq 0 ] || fail 'verify failed with the protected reserved IP assigned'
AJO_FAKE_LIST_FAIL=reserved-ip
export AJO_FAKE_LIST_FAIL
run_verify "$test_root/receipt.tsv" "$test_root/protected.tsv"
[ "$verify_status" -ne 0 ] || fail 'verify passed while the reserved-IP listing failed'
if grep -Fq 'reserved ip 203.0.113.7 intact' "$test_root/out"; then
	fail 'VERIFY TRUSTED PARTIAL OUTPUT FROM A FAILED RESERVED-IP LISTING'
fi
grep -Fq 'cannot list reserved IPs to check 203.0.113.7' "$test_root/err" ||
	fail 'verify did not report the failed reserved-IP listing'
ok 'verify checks the reserved-IP listing status before parsing it'

reset_world
printf 'droplet\t111\n' > "$test_root/receipt.tsv"
run_verify "$test_root/receipt.tsv"
[ "$verify_status" -ne 0 ] || fail 'verify accepted a receipt without a session row'
[ ! -s "$calls" ] || fail 'verify reached the API without a session row'
ok 'verify refuses a receipt that does not start with a session row'

# --- the source itself ------------------------------------------------------

# Deleting by name or by tag is how a canary reaches a resource it never
# created. The eraser has exactly one input and it is a list of IDs.
# These are regexes to match against source text, not expansions.
# shellcheck disable=SC2016
for forbidden in '--tag-name' '--all' 'droplet delete .*\$name' 'rm -rf'; do
	if grep -Eq -- "$forbidden" "$canary_dir/cleanup.sh"; then
		fail "cleanup.sh contains a bulk or by-name deletion path: $forbidden"
	fi
done
ok 'cleanup.sh has no bulk or by-name deletion path'

# --- dns.sh: the zone guard ------------------------------------------------

# The token in use can see a second zone carrying live records. A scoped
# credential is the better control and this does not replace it -- but the tool
# must also be structurally unable to address another zone, so that a bug cannot
# do what the credential permits.
dns_subject=$canary_dir/dns.sh
[ -f "$dns_subject" ] && [ ! -L "$dns_subject" ] || fail 'canary/dns.sh is missing'

run_dns() {
	set +e
	CF_API_TOKEN=$token sh "$dns_subject" "$@" > "$test_root/out" 2> "$test_root/err"
	dns_status=$?
	set -e
}

reset_world
: > "$test_root/dns-state.tsv"
for outside in \
	'canary.example.com' \
	'ajo.dev.evil.com' \
	'www.example.org' \
	'ajo.dev'
do
	run_dns add "$outside" 1.2.3.4 "$test_root/dns-state.tsv"
	[ "$dns_status" -ne 0 ] ||
		fail "dns.sh accepted a name outside the zone: $outside"
	grep -Fq 'refusing a name outside' "$test_root/err" ||
		fail "dns.sh rejected $outside for the wrong reason"
done
ok 'dns.sh refuses every name that is not inside its one zone'

# The refusal has to happen before the network, not after: a name that reaches an
# API call has already left the guard behind. The call log says so directly now,
# instead of being inferred from an empty state file.
[ ! -s "$test_root/dns-state.tsv" ] ||
	fail 'dns.sh recorded something while refusing'
grep -q '^curl ' "$calls" &&
	fail 'dns.sh reached the API while refusing a name outside the zone'
ok 'dns.sh reaches no API and records nothing when it refuses'

for malformed in 'CANARY.ajo.dev' 'a b.ajo.dev' '-x.ajo.dev'; do
	run_dns add "$malformed" 1.2.3.4 "$test_root/dns-state.tsv"
	[ "$dns_status" -ne 0 ] ||
		fail "dns.sh accepted a malformed name: $malformed"
done
ok 'dns.sh refuses a malformed name'

run_dns add canary.ajo.dev 'not-an-address' "$test_root/dns-state.tsv"
[ "$dns_status" -ne 0 ] || fail 'dns.sh accepted a malformed address'
ok 'dns.sh refuses a malformed address'

# cleanup.sh refuses a receipt without its session row, so a record created
# into one would have no eraser.
for sessionless in '' 'droplet\t111\n' 'session\tfixture.canary\n'; do
	reset_world
	printf '%b' "$sessionless" > "$test_root/dns-state.tsv"
	run_dns add canary.ajo.dev 203.0.113.9 "$test_root/dns-state.tsv"
	[ "$dns_status" -ne 0 ] || fail 'dns.sh accepted a state file without a session row'
	grep -Fq 'does not start with a session row' "$test_root/err" ||
		fail 'dns.sh refused a sessionless state file for the wrong reason'
	if grep -q '^curl ' "$calls"; then fail 'dns.sh reached the API for a sessionless state file'; fi
done
ok 'dns.sh refuses a state file that does not start with a session row'

printf '%s\n' "$(cat "$canary_dir/cleanup.sh")" |
	awk '/^for kind in/ { print; exit }' | grep -Fq 'dns droplet' ||
	fail 'cleanup.sh does not delete the DNS record before the Droplet holding its address'
ok 'cleanup.sh owns DNS records and removes them before the address is recycled'

# The rest of the dependency order, by position rather than by presence. The
# Droplet holds the image and the tag is the handle that finds everything else,
# so an image deleted while its Droplet still runs is a delete that can be
# refused, and a tag deleted first is a teardown that dies halfway with nothing
# left to search by.
delete_order=$(awk '/^for kind in/ {
	sub(/^for kind in /, ""); sub(/; do$/, ""); print; exit }' \
	"$canary_dir/cleanup.sh")

order_position() {
	position=0
	for order_kind in $delete_order; do
		position=$((position + 1))
		if [ "$order_kind" = "$1" ]; then
			printf '%s\n' "$position"
			return 0
		fi
	done
	return 1
}

order_count=0
for order_kind in $delete_order; do
	order_count=$((order_count + 1))
done
at_droplet=$(order_position droplet) || fail 'cleanup.sh does not delete droplets'
at_image=$(order_position image) || fail 'cleanup.sh does not delete images'
at_tag=$(order_position tag) || fail 'cleanup.sh does not delete tags'
[ "$at_droplet" -lt "$at_image" ] ||
	fail 'cleanup.sh deletes the image before the Droplet that holds it'
[ "$at_tag" -eq "$order_count" ] ||
	fail 'cleanup.sh drops the recovery handle before the resources it finds'
ok 'cleanup.sh erases in dependency order: the holder before the held, tag last'

# --- dns.sh: recorded before it exists --------------------------------------

# The creating half of the floor row. cleanup.sh can only reach ids that are in
# the state file, so a create that lands before the state file can name it is a
# resource with no eraser -- and DNS is the worst kind, because the address it
# points at gets recycled to somebody else.
#
# 203.0.113.0/24 is TEST-NET-3. Nothing here may look like an address the project
# has ever used.
reset_world
dns_state=$test_root/dns-order.tsv
receipt "$dns_state"
rm -f -- "$dns_state.at-create"
AJO_FAKE_WATCH=$dns_state
export AJO_FAKE_WATCH
run_dns add canary.ajo.dev 203.0.113.9 "$dns_state"
[ "$dns_status" -eq 0 ] ||
	fail "dns.sh failed against the fake API: $(cat "$test_root/err")"
[ -f "$dns_state.at-create" ] ||
	fail 'no record was created, so nothing here exercised the ordering'
grep -Fqx "$(printf 'dns-pending\tcanary.ajo.dev\t203.0.113.9')" "$dns_state.at-create" ||
	fail 'DNS.SH CREATED A RECORD BEFORE THE STATE FILE COULD NAME IT'
if grep -Fq "$token" "$argv"; then fail 'DNS.SH PUT THE TOKEN IN CURL ARGUMENTS'; fi
awk -v state="$dns_state" '
	$0 == "sync -- " state { synced = 1 }
	/^curl POST / { posted = 1; if (!synced) bad = 1 }
	END { exit !posted || bad }
' "$calls" || fail 'DNS.SH POSTED BEFORE FLUSHING THE PENDING ROW'
ok 'dns.sh writes and flushes the pending row before the record exists'

# And the id it writes has to be the id the eraser consumes. A row the eraser
# cannot parse is indistinguishable from no row at all, and every other case here
# would still be green.
[ "$(grep -c '^dns	' "$dns_state")" = 1 ] ||
	fail 'dns.sh did not record exactly one dns row'
created_id=$(awk -F'\t' '$1 == "dns" { print $2 }' "$dns_state")
[ -f "$world/dnsrecord.$created_id" ] ||
	fail 'the id dns.sh recorded is not the record it created'
jq -e '.type == "A" and .name == "canary.ajo.dev" and
	.content == "203.0.113.9" and .ttl == 60 and .proxied == false' \
	"$world/dnsrecord.$created_id" >/dev/null ||
	fail 'created DNS payload has the wrong address, type, TTL or proxy mode'
run_cleanup "$dns_state"
[ "$cleanup_status" -eq 0 ] ||
	fail "cleanup failed on a state file dns.sh wrote: $(cat "$test_root/err")"
[ ! -e "$world/dnsrecord.$created_id" ] ||
	fail 'cleanup did not erase the record dns.sh created'
ok 'the id dns.sh records is exactly the id cleanup.sh erases'

# A name that already resolves belongs to someone else, or to a session whose
# receipt would then match two records. Either way nothing is created.
reset_world
record ee00dd11cc22bb33aa44ff5500000001 canary.ajo.dev 198.51.100.1
receipt "$test_root/dns-taken.tsv"
run_dns add canary.ajo.dev 203.0.113.9 "$test_root/dns-taken.tsv"
[ "$dns_status" -ne 0 ] || fail 'dns.sh created a record over an existing name'
if grep -q '^curl POST' "$calls"; then fail 'DNS.SH POSTED A RECORD WHOSE NAME ALREADY EXISTS'; fi
if grep -q '^dns' "$test_root/dns-taken.tsv"; then fail 'dns.sh recorded a name it refused'; fi
grep -Fq 'an A record with that name exists' "$test_root/err" ||
	fail 'dns.sh refused an existing name for the wrong reason'
ok 'dns.sh refuses to create a record whose name already exists'

# The window the ordering cannot close: Cloudflare mints the id, so between the
# record existing and the id being on disk there is nothing but this append. If
# it fails, the run has to die saying the id out loud -- it is the only copy.
reset_world
dns_lost=$test_root/dns-lost.tsv
receipt "$dns_lost"
AJO_FAKE_WATCH=$dns_lost
AJO_FAKE_LOSE_STATE=1
export AJO_FAKE_WATCH AJO_FAKE_LOSE_STATE
run_dns add canary.ajo.dev 203.0.113.9 "$dns_lost"
unset AJO_FAKE_LOSE_STATE
[ "$dns_status" -ne 0 ] ||
	fail 'dns.sh reported success after creating a record it could not record'
orphan=
for entry in "$world"/dnsrecord.*; do
	[ -e "$entry" ] || continue
	orphan=${entry##*/dnsrecord.}
done
[ -n "$orphan" ] || fail 'the fake never created the record'
grep -Fq "$orphan" "$test_root/err" ||
	fail 'dns.sh did not name the record it orphaned'
ok 'dns.sh fails closed, and names the record, when the id cannot be recorded'

# The window the ordering CAN close, and the reason the pending row comes first:
# a state file that will not accept a write has to stop the run before anything
# is created, not after. Proving the row was written is not the same as
# proving a row that fails stops anything.
reset_world
dns_early=$test_root/dns-early.tsv
receipt "$dns_early"
AJO_FAKE_WATCH=$dns_early
AJO_FAKE_LOSE_STATE_EARLY=1
export AJO_FAKE_WATCH AJO_FAKE_LOSE_STATE_EARLY
run_dns add canary.ajo.dev 203.0.113.9 "$dns_early"
unset AJO_FAKE_LOSE_STATE_EARLY
[ "$dns_status" -ne 0 ] ||
	fail 'dns.sh survived a state file that stopped accepting writes'
grep -q '^curl POST' "$calls" &&
	fail 'DNS.SH CREATED A RECORD THE STATE FILE HAD ALREADY REFUSED TO NAME'
ok 'dns.sh refuses to create anything once the state file stops accepting writes'

# Live account identifiers belong in the ignored snapshots, not in a tracked
# file. A hardcoded id here is both an inventory leak and a loaded gun, and
# dns.sh is where an address would land most naturally of the three. An account
# ID is a run of eight or more digits outside a hex record ID; this suite's
# fixture IDs are 9000000NN.
live_ids() {
	[ -f "$1" ] || fail "cannot scan $1"
	grep -Eo '(^|[^0-9a-f])[0-9]{8,}' "$1" | grep -Eo '[0-9]{8,}' |
		grep -Evqx '9000000[0-9]{2}'
}
printf 'droplet\t%s\n' "$((12345 * 10000 + 6789))" > "$test_root/leak.tsv"
live_ids "$test_root/leak.tsv" || fail 'the ID scan missed an account-sized ID'
for canary_script in cleanup.sh verify.sh dns.sh ../tests/canary.test.sh; do
	if live_ids "$canary_dir/$canary_script"; then
		fail "canary/$canary_script carries what looks like a live account id"
	fi
done
for canary_script in cleanup.sh verify.sh dns.sh; do
	if grep -Eq '([0-9]{1,3}\.){3}[0-9]{1,3}' "$canary_dir/$canary_script"; then
		fail "canary/$canary_script carries what looks like a live address"
	fi
done
ok 'the canary scripts and this suite carry no live account identifier'

printf '[ajo] canary tooling contract passed: %s cases\n' "$passed"
