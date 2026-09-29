#!/bin/sh
# Deterministic renewal/retirement overlap against real guest programs.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest
teardown() {
	[ -z "${sweeper-}" ] || kill "$sweeper" 2>/dev/null || true
	[ -z "${renewer-}" ] || kill "$renewer" 2>/dev/null || true
}
export AJO_BARRIER_WORLD=$work
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_BARRIER_WORLD
cmd=${0##*/}
[ "$cmd" != busybox ] || { cmd=$1; shift; }
printf '%s %s\n' "${AJO_BARRIER_ROLE-setup}" "$cmd" >> "$world/calls"
case $cmd in
	id) printf '0\n' ;;
	chown) : ;;
	stat)
		if [ "$1" = -c ] && [ "$2" = %u:%g:%a ]; then printf '0:0:%s\n' "$(/bin/busybox stat -c %a "$3")"
		else exec /bin/busybox stat "$@"; fi ;;
	flock)
		if [ "${AJO_BARRIER_ROLE-}" = renew ] && [ "$1" = 8 ]; then : > "$world/renew-waiter"; fi
		exec /bin/busybox flock "$@" ;;
	su)
		[ "$1 $2 $3 $4" = '-s /bin/ash ajo-ops -c' ]
		exec /bin/ash -c "$5" ;;
	podman)
		case "$1 $2 $3" in
			'images --format {{.Tag}}')
				[ "${AJO_BARRIER_ROLE-}" != listing-fails ] || exit 125
				: > "$world/sweep-paused"
				IFS= read -r release < "$world/release-sweep"
				printf 'v1\n' ;;
			'images --format {{.Repository}}:{{.Tag}}') : ;;
			'rm -f preview.demo') : ;;
			*) exit 97 ;;
		esac ;;
	port) [ "$*" = 'release preview.demo' ] ;;
	acme-client)
		for name do :; done
		printf 'public challenge\n' > "$world/http-01-token"
		printf 'fixture cert\n' > "$world/etc/ssl/ajo/$name.pem"
		printf 'fixture key\n' > "$world/etc/ssl/ajo/$name.key" ;;
	nginx)
		[ ! -f "$world/nginx-fails-$1" ] || exit 1
		if [ "$*" = '-t' ]; then
			if [ "${AJO_BARRIER_ROLE-}" = renew ] && [ ! -f "$world/renew-released" ]; then
				: > "$world/renew-paused"
				IFS= read -r release < "$world/release-renew"
				: > "$world/renew-released"
			fi
			[ ! -f "$world/etc/nginx/http.d/20-tls.conf" ] || {
				for file in $(awk '$1 == "ssl_certificate" || $1 == "ssl_certificate_key" {sub(/;$/, "", $2); print $2}' "$world/etc/nginx/http.d/20-tls.conf"); do
					[ -s "$file" ] || { printf 'missing TLS material\n' >&2; exit 1; }
				done
			}
		elif [ "$*" != '-s reload' ]; then exit 97; fi ;;
	wget)
		# The self-probe: this host's nginx serves the challenge directory to
		# a name that reaches it.
		for url do :; done
		# app-vhost's check that nginx runs its new block: the block's marker.
		case $url in */acme-challenge/ajo-block)
			for arg do case $arg in --header=Host:\ *) name=${arg#--header=Host: } ;; esac; done
			cat "$world/etc/nginx/http.d"/*.conf | awk -v name="$name;" '
				$1 == "server_name" { serving = $2 == name }
				serving && $3 == "/.well-known/acme-challenge/ajo-block" { sub(/;$/, "", $7); printf "%s", $7 }'
			exit ;;
		esac
		name=${url#http://}; name=${name%%/*}
		[ ! -f "$world/unreachable-$name" ] || exit 4
		cat "$world/var/www/acme/${url##*/}" ;;
	*) exec /bin/busybox "$cmd" "$@" ;;
esac
MOCK
chmod 0755 "$work/mock"
mkdir -p "$work/bin" "$work/lib" "$work/run" "$work/var/lib/ajo-domains" \
	"$work/var/lib/ajo-ops/deploy/journals" "$work/var/lib/ajo-ops/results" \
	"$work/var/lib/ajo-state/domains" "$work/var/lib/ajo-state/ports" "$work/var/lib/ajo-state/certs" \
	"$work/var/lib/ajo-state/previews" "$work/etc/nginx/http.d" "$work/etc/nginx/ajo-guards" "$work/etc/nginx/ajo-https" \
	"$work/etc/ssl/ajo" "$work/var/www/acme"
chmod 0755 "$work/var/lib/ajo-ops/results" "$work/var/lib/ajo-state/domains"
for cmd in busybox podman nginx acme-client wget; do ln -s "$work/mock" "$work/bin/$cmd"; done
ln -s "$work/mock" "$work/lib/port"
PATH=$work/bin:$PATH; export PATH
# Programs source lib.sh by that name; the others drop their extension.
for program in lib.sh domain app-domain app-vhost renew-cert preview-sweep; do
	sed -e "s|/var/lib/|$work/var/lib/|g" -e "s|/etc/|$work/etc/|g" \
		-e "s|/run/ajo-|$work/run/ajo-|g" -e "s|/usr/local/libexec/ajo|$work/lib|g" \
		-e "s|/bin/busybox|$work/bin/busybox|g" -e "s|/usr/sbin/nginx|$work/bin/nginx|g" \
		-e "s|/usr/bin/acme-client|$work/bin/acme-client|g" -e "s|/usr/bin/wget|$work/bin/wget|g" \
		-e "s|/var/www/|$work/var/www/|g" \
		"$subject/${program%.sh}.sh" > "$work/lib/$program"
	chmod 0755 "$work/lib/$program"
done
printf 'panel.test\n' > "$work/etc/hostname"
printf 'authority letsencrypt {\n api url "https://acme.invalid/directory"\n account key "/fixture/account.key"\n}\n' > "$work/etc/acme-client.conf"
printf 'port\tpreview.demo\t8082\n' > "$work/var/lib/ajo-state/ports/ports.tsv"
"$work/lib/app-vhost" preview.demo 8082 > /dev/null
# The ordinary App vhost overwrites X-Forwarded-For with its socket peer and
# never claims the default server.
# shellcheck disable=SC2016
grep -Fq 'proxy_set_header X-Forwarded-For $remote_addr;' "$work/etc/nginx/http.d/30-app-preview.demo.conf" ||
	fail 'the App vhost keeps a client X-Forwarded-For'
# shellcheck disable=SC2016
if grep -Fq -e '$proxy_add_x_forwarded_for' -e default_server -e /api/uploads \
	-e client_max_body_size -e proxy_request_buffering "$work/etc/nginx/http.d/30-app-preview.demo.conf"; then
	fail 'the App vhost trusts a client X-Forwarded-For, claims the default server or takes the admin upload policy'
fi
"$work/lib/renew-cert" > /dev/null
[ "$(stat -c %a "$work/http-01-token")" = 644 ] ||
	fail 'renewal leaves its HTTP-01 token unreadable by nginx'
# A rotation nginx does not run fails and leaves the previous guard and vhost.
guards=$work/etc/nginx/ajo-guards
guard=$guards/preview.demo.panel.test.conf
vhost=$work/etc/nginx/http.d/30-app-preview.demo.conf
cp "$guard" "$work/guard-before"
cp "$vhost" "$work/vhost-before"
for fault in -t -s; do
	: > "$work/nginx-fails-$fault"
	"$work/lib/app-vhost" preview.demo 8082 > "$work/rotate.out" 2>&1 &&
		fail "rotation reported success when nginx $fault failed"
	rm "$work/nginx-fails-$fault"
	if ! cmp -s "$guard" "$work/guard-before" || ! cmp -s "$vhost" "$work/vhost-before"; then
		fail "nginx $fault failure did not restore the previous guard and vhost"
	fi
	[ "$(stat -c %a "$guard")" = 600 ] && [ "$(stat -c %a "$vhost")" = 644 ] ||
		fail "nginx $fault failure changed the restored modes"
	[ "$(ls -A "$guards")" = preview.demo.panel.test.conf ] && [ ! -e "$vhost.ajo" ] && [ ! -e "$vhost.old" ] ||
		fail "nginx $fault failure left a staged file"
	! grep -q preview-link "$work/rotate.out" || fail 'a failed rotation printed a link'
done
"$work/lib/app-vhost" preview.demo 8082 > "$work/rotate.out"
if cmp -s "$guard" "$work/guard-before" || ! grep -q '^preview-link: ' "$work/rotate.out"; then
	fail 'a successful deploy did not rotate the preview link'
fi
[ "$(ls -A "$guards")" = preview.demo.panel.test.conf ] || fail 'a successful rotation left a staged file'
mkfifo "$work/release-sweep" "$work/release-renew"
wait_file() {
	for _attempt in $(seq 1 100); do [ ! -f "$1" ] || return 0; sleep 0.05; done
	fail "barrier not reached: ${1##*/}"
}
AJO_BARRIER_ROLE=sweep "$work/lib/preview-sweep" > "$work/sweep.out" 2> "$work/sweep.err" &
sweeper=$!
wait_file "$work/sweep-paused"
AJO_BARRIER_ROLE=renew "$work/lib/renew-cert" > "$work/renew.out" 2> "$work/renew.err" &
renewer=$!
wait_file "$work/renew-waiter"
[ ! -f "$work/renew-paused" ] || fail 'renewal entered ingress while retirement held it'
printf 'release\n' > "$work/release-sweep"
wait "$sweeper" || fail 'serialized retirement failed'
sweeper=
wait_file "$work/renew-paused"
! grep -Fq 'preview.demo.panel.test' "$work/etc/nginx/http.d/20-tls.conf" || fail 'retired preview entered later renewal'
printf 'release\n' > "$work/release-renew"
wait "$renewer" || fail 'serialized renewal failed'
renewer=
printf 'PASS: retirement and complete renewal serialize under ingress\n'
[ -z "$sweeper" ] || { wait "$sweeper" || fail 'retirement failed'; sweeper=; }
[ ! -f "$work/etc/nginx/http.d/30-app-preview.demo.conf" ] || fail 'retired route remains'

# A failed image listing proves nothing about age: the preview keeps its data,
# logs, route and port claim, and the sweep reports the failure.
"$work/lib/app-vhost" preview.demo 8082 > /dev/null
mkdir -p "$work/var/lib/ajo-data/preview.demo" "$work/var/lib/ajo-logs/preview.demo"
printf 'live\n' > "$work/var/lib/ajo-data/preview.demo/db"
previews=$work/var/lib/ajo-state/previews/previews.tsv
printf 'schema\tajo.previews.state/v1\ngenerated\t1\nresult\tready\nreason\t\npreview\tpreview.demo\t1\t604801\n' > "$previews"
cp "$previews" "$work/previews.before"
if AJO_BARRIER_ROLE=listing-fails "$work/lib/preview-sweep" > "$work/sweep.out" 2> "$work/sweep.err"; then
	fail 'a failed image listing ended the sweep successfully'
fi
[ "$(cat "$work/var/lib/ajo-data/preview.demo/db")" = live ] || fail 'a failed listing deleted preview data'
[ -d "$work/var/lib/ajo-logs/preview.demo" ] || fail 'a failed listing deleted preview logs'
[ -f "$work/etc/nginx/http.d/30-app-preview.demo.conf" ] || fail 'a failed listing removed the preview route'
grep -Fqx "port$(printf '\t')preview.demo$(printf '\t')8082" "$work/var/lib/ajo-state/ports/ports.tsv" ||
	fail 'a failed listing dropped the port claim'
! grep -Eq '^listing-fails (rm|port)$' "$work/calls" || fail 'a failed listing began retirement'
cmp -s "$previews" "$work/previews.before" ||
	fail 'a failed listing replaced the last previews projection'
printf 'PASS: a failed image listing retires nothing and keeps the last projection\n'

# Retirement reads deployment journals whole: a settled journal lets it list
# images, while an earlier or inconsistent one stops it before any listing.
journal=$work/var/lib/ajo-ops/deploy/journals/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json
jq -n '{schema:"ajo.deploy.journal/v6",id:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",mode:"config",target:"demo",size:0,
	sha256:"",deadline:1,version:"",previous:"",ops:"",previous_ops:"",environment:true,cleaned:true,
	phase:"terminal",state:"succeeded",detail:"ready",url:"https://demo.panel.test",https:"",generated:1,finished:1}' > "$work/journal.json"
for mutation in . '.schema = "ajo.deploy.journal/v3" | . + {legacy:true,held:("demo.ajo-legacy-" + .id)}' \
	'.phase = "replacing"' 'del(.state)' '.target = ".."' '.target = "-demo"' '.target = "a.b.demo"'; do
	jq "$mutation" "$work/journal.json" > "$journal"
	: > "$work/calls"
	if AJO_BARRIER_ROLE=listing-fails "$work/lib/preview-sweep" > "$work/sweep.out" 2> "$work/sweep.err"; then
		fail 'a failed image listing ended the sweep successfully'
	fi
	listed=no
	! grep -q '^listing-fails podman' "$work/calls" || listed=yes
	case $mutation:$listed in
		.:yes) ;;
		.:no) fail 'a settled journal stopped retirement' ;;
		*:yes) fail "an earlier or inconsistent journal let retirement proceed: $mutation" ;;
	esac
done
rm "$journal"
printf 'PASS: retirement stops on a journal it cannot read whole\n'
