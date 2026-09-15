#!/bin/sh
# Contract suite for the canary tooling. Runs against a fake doctl and a fake
# curl, so it never touches an account, never touches a zone, and never costs
# anything.
#
# The property under test is the one the safety floor cares about: the eraser can
# only reach resources whose IDs were written to the state file. A live host is
# safe not because the script is careful with names, but because there is no path
# from a name to a delete at all.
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
mkdir -p "$fake_bin" "$world"

# A fake doctl backed by files. Existing resources are files under $world named
# <kind>.<id>; a delete removes one. Every invocation is appended to $calls, so a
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
for arg in "$@"; do
	case $arg in
		-*) ;;
		*) [ -n "$target" ] || target=$arg ;;
	esac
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
		if [ "${AJO_FAKE_QUERY_FAIL:-0}" = 1 ]; then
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
		case $kind in
			image) printf '{ "id": %s, "status": "available" }\n' "$target" ;;
			*) printf '%s\n' "$target" ;;
		esac
		;;
	delete)
		[ -f "$world/$kind.$target" ] || exit 1
		if [ "${AJO_FAKE_DELETE_LIES:-0}" = 1 ]; then
			exit 0
		fi
		rm -f -- "$world/$kind.$target"
		[ "${AJO_FAKE_DELETE_REPLY_LOST:-0}" != 1 ] || exit 1
		;;
	list | list-user)
		for entry in "$world/$kind".*; do
			[ -e "$entry" ] || continue
			id=${entry##*/}
			id=${id#"$kind".}
			name=$(cat -- "$entry")
			printf '%s    %s\n' "$id" "$name"
		done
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

# The Cloudflare half, same shape: the world is files, every invocation is
# logged, nothing leaves the machine. It also copies the state file at the moment
# a record is created, because that is the only place the ordering is observable
# -- after the call returns, "recorded then created" and "created then recorded"
# look identical.
cat > "$fake_bin/curl" <<'FAKE'
#!/bin/sh
method=GET
url=
body=
response_status=200
write_status=
trap '[ -z "$write_status" ] || printf "%s\n" "$response_status"' EXIT
while [ "$#" -gt 0 ]; do
	case $1 in
		-X) shift; method=${1:-GET} ;;
		-H) shift ;;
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
		# guard on the breadcrumb observable: dns.sh resolves the zone before it
		# writes the crumb, so this fires while the crumb is still ahead of it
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
		[ -f "$world/dnsrecord.$record" ] || {
			response_status=404
			printf '{"result":null,"success":false}\n'
			exit 0
		}
		printf '{"result":{"id":"%s"},"success":true}\n' "$record"
		;;
	*) exit 1 ;;
esac
FAKE
chmod 0755 "$fake_bin/curl"

PATH=$fake_bin:$PATH
export PATH AJO_FAKE_CALLS AJO_FAKE_WORLD
AJO_FAKE_CALLS=$calls
AJO_FAKE_WORLD=$world

reset_world() {
	rm -rf -- "$world" "$calls"
	mkdir -p "$world"
	: > "$calls"
	unset AJO_FAKE_DELETE_LIES AJO_FAKE_WATCH AJO_FAKE_LOSE_STATE
	unset AJO_FAKE_QUERY_FAIL AJO_FAKE_DNS_QUERY_FAIL AJO_FAKE_DNS_DELETE_FAIL
	unset AJO_FAKE_QUERY_ERROR_FILE AJO_FAKE_ABSENT_FORMAT AJO_FAKE_DELETE_REPLY_LOST
}

exists() { printf '%s' "$2" > "$world/$1.$2"; }
named() { printf '%s' "$3" > "$world/$1.$2"; }

passed=0
ok() {
	passed=$((passed + 1))
	printf 'ok %s - %s\n' "$passed" "$1"
}

run_cleanup() {
	set +e
	# The fake curl dials nothing, but the base URL is a closed loopback port
	# anyway: if the fake ever stopped shadowing the real one, this has to fail,
	# not reach an API with a token in its hand.
	CF_API_TOKEN=fake AJO_DNS_API=http://127.0.0.1:1 \
		sh "$canary_dir/cleanup.sh" "$@" > "$test_root/out" 2> "$test_root/err"
	cleanup_status=$?
	set -e
}

run_verify() {
	set +e
	sh "$canary_dir/verify.sh" "$@" > "$test_root/out" 2> "$test_root/err"
	verify_status=$?
	set -e
}

# --- cleanup.sh -------------------------------------------------------------

reset_world
exists droplet 111
exists image 222
printf 'droplet\t111\nimage\t222\n' > "$test_root/state.tsv"
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'cleanup rejected a state file it should have erased'
[ ! -e "$world/droplet.111" ] || fail 'cleanup left the droplet behind'
[ ! -e "$world/image.222" ] || fail 'cleanup left the image behind'
ok 'cleanup deletes every recorded resource'

# The floor property. A live host is in the world but not in the state file, and
# no invocation may so much as mention it.
reset_world
exists droplet 111
exists droplet 123456789
printf 'droplet\t111\n' > "$test_root/state.tsv"
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] || fail 'cleanup failed on a valid state file'
[ -e "$world/droplet.123456789" ] ||
	fail 'CLEANUP DELETED A RESOURCE THAT WAS NOT IN THE STATE FILE'
grep -Fq 123456789 "$calls" &&
	fail 'cleanup referred to a resource outside the state file'
ok 'cleanup cannot touch, or even name, a resource outside the state file'

reset_world
printf 'droplet\t111\n' > "$test_root/state.tsv"
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -eq 0 ] ||
	fail 'cleanup failed when the resource was already gone'
ok 'cleanup is idempotent: an absent resource is success, not an error'

reset_world
exists droplet 111
printf 'droplet\t111\n' > "$test_root/state.tsv"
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
printf 'droplet\t111\n' > "$test_root/state.tsv"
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
	printf 'droplet\t111\nimage\t222\nssh-key\t333\ntag\tfixture.canary-1\n' > "$test_root/state.tsv"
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
	printf 'droplet\t111\n' > "$test_root/state.tsv"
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
exists dnsrecord ff00ee11dd22cc33bb44aa5500000001
exists droplet 111
printf 'droplet\t111\ndns\tff00ee11dd22cc33bb44aa5500000001\n' > "$test_root/state.tsv"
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

# --- verify.sh --------------------------------------------------------------

reset_world
exists droplet 111
printf 'droplet\t111\n' > "$test_root/state.tsv"
export AJO_FAKE_QUERY_FAIL=1
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup treated an authentication failure as confirmed absence'
[ -e "$world/droplet.111" ] || fail 'cleanup mutated a resource after a failed query'
grep -Fq 'cannot query' "$test_root/err" || fail 'cleanup did not explain its query failure'
ok 'query errors are not absence and do not authorize deletion'

reset_world
exists droplet 111
exists dnsrecord ff00ee11dd22cc33bb44aa5500000001
printf 'dns\tff00ee11dd22cc33bb44aa5500000001\ndroplet\t111\n' > "$test_root/state.tsv"
export AJO_FAKE_DNS_QUERY_FAIL=1
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup treated failed DNS lookup as absence'
[ -e "$world/droplet.111" ] || fail 'cleanup released the host after an unverified DNS lookup'
ok 'failed DNS verification prevents host deletion'

reset_world
exists droplet 111
exists dnsrecord ff00ee11dd22cc33bb44aa5500000001
printf 'dns\tff00ee11dd22cc33bb44aa5500000001\ndroplet\t111\n' > "$test_root/state.tsv"
export AJO_FAKE_DNS_DELETE_FAIL=1
run_cleanup "$test_root/state.tsv"
[ "$cleanup_status" -ne 0 ] || fail 'cleanup ignored failed DNS deletion'
[ -e "$world/droplet.111" ] || fail 'cleanup released the host while its DNS survived'
ok 'failed DNS deletion preserves the referenced host'

reset_world
named droplet 123456789 ajo-server
run_verify ajo-canary
[ "$verify_status" -eq 0 ] || fail 'verify failed on a clean account'
ok 'verify passes when nothing matching the mark survives'

reset_world
named droplet 123456789 ajo-server
named image 999 ajo-canary-20260726
run_verify ajo-canary
[ "$verify_status" -ne 0 ] || fail 'verify passed with a surviving canary image'
grep -Fq 'SURVIVED' "$test_root/err" || fail 'verify did not name the survivor'
ok 'verify fails when a resource matching the mark survives'

reset_world
named droplet 123456789 ajo-server
printf 'droplet\t123456789\n' > "$test_root/protected.tsv"
run_verify ajo-canary "$test_root/protected.tsv"
[ "$verify_status" -eq 0 ] || fail 'verify failed with the protected droplet present'
ok 'verify accepts an account whose protected resources are intact'

# The other half of clean. A canary that destroyed the live host would otherwise
# report a beautifully empty account.
reset_world
printf 'droplet\t123456789\n' > "$test_root/protected.tsv"
run_verify ajo-canary "$test_root/protected.tsv"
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
exists droplet 123456789
printf 'droplet\t123456789\nssh-key\t222' > "$test_root/protected.tsv"
run_verify ajo-canary "$test_root/protected.tsv"
[ "$verify_status" -ne 0 ] ||
	fail 'VERIFY SKIPPED THE LAST PROTECTED ROW BECAUSE IT HAD NO TRAILING NEWLINE'
grep -Fq 'PROTECTED SSH KEY' "$test_root/err" ||
	fail 'verify did not name the missing protected ssh key'
ok 'verify reads the last protected row even with no trailing newline'

reset_world
run_verify 'ajo canary; rm -rf /'
[ "$verify_status" -ne 0 ] || fail 'verify accepted an unsafe mark'
ok 'verify refuses a mark that is not a plain token'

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
	CF_API_TOKEN=fake AJO_DNS_API=http://127.0.0.1:1 \
		sh "$dns_subject" "$@" > "$test_root/out" 2> "$test_root/err"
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

# The zone is not a parameter, and must not become one: a record id plus a
# caller-chosen zone is a delete in somebody else's domain.
grep -Eq '^\s*(zone|AJO_DNS_ZONE)=\$[1-9]' "$dns_subject" &&
	fail 'dns.sh takes the zone from an argument'
ok 'dns.sh keeps zone selection out of positional arguments'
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
: > "$dns_state"
rm -f -- "$dns_state.at-create"
AJO_FAKE_WATCH=$dns_state
export AJO_FAKE_WATCH
run_dns add canary.ajo.dev 203.0.113.9 "$dns_state"
[ "$dns_status" -eq 0 ] ||
	fail "dns.sh failed against the fake API: $(cat "$test_root/err")"
[ -f "$dns_state.at-create" ] ||
	fail 'no record was created, so nothing here exercised the ordering'
grep -Fq 'canary.ajo.dev' "$dns_state.at-create" ||
	fail 'DNS.SH CREATED A RECORD BEFORE THE STATE FILE COULD NAME IT'
ok 'dns.sh writes to the state file before the record exists, not after'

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

# The breadcrumb is a comment on purpose, and this is the writer and the eraser
# held together: hand cleanup.sh exactly what dns.sh left behind, minus the id
# row, and it must find nothing to do. A crumb that parsed as a kind row would be
# handing the eraser a NAME, which is the one input the floor row says it must
# never have.
# The filter is allowed to come back empty, and then this case has to say so
# rather than end the suite: under `set -e` a grep that matches nothing exits
# non-zero, and the operator would get a bare exit with no [ajo] [error] line.
if ! grep -v '^dns	' "$dns_state" > "$test_root/crumbs.tsv"; then
	: > "$test_root/crumbs.tsv"
fi
[ -s "$test_root/crumbs.tsv" ] ||
	fail 'dns.sh left no breadcrumb, or left one the eraser reads as a row'
reset_world
run_cleanup "$test_root/crumbs.tsv"
[ "$cleanup_status" -eq 0 ] ||
	fail 'cleanup failed on a state file holding only a breadcrumb'
[ ! -s "$calls" ] ||
	fail 'A BREADCRUMB IN THE STATE FILE REACHED AN API CALL'
ok 'the breadcrumb dns.sh leaves behind is never a delete target'

# The window the ordering cannot close: Cloudflare mints the id, so between the
# record existing and the id being on disk there is nothing but this append. If
# it fails, the run has to die saying the id out loud -- it is the only copy.
reset_world
dns_lost=$test_root/dns-lost.tsv
: > "$dns_lost"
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

# The window the ordering CAN close, and the reason the breadcrumb exists at all:
# a state file that will not accept a write has to stop the run before anything
# is created, not after. Proving the crumb was written is not the same as
# proving a crumb that fails stops anything.
reset_world
dns_early=$test_root/dns-early.tsv
: > "$dns_early"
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
# dns.sh is where an address would land most naturally of the three.
for canary_script in cleanup.sh verify.sh dns.sh; do
	if grep -Eq '[0-9]{8,}' "$canary_dir/$canary_script"; then
		fail "canary/$canary_script carries what looks like a live account id"
	fi
	if grep -Eq '([0-9]{1,3}\.){3}[0-9]{1,3}' "$canary_dir/$canary_script"; then
		fail "canary/$canary_script carries what looks like a live address"
	fi
done
ok 'the tracked canary scripts carry no live account identifier'

printf '[ajo] canary tooling contract passed: %s cases\n' "$passed"
