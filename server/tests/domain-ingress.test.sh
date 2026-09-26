#!/bin/sh
# Deterministic renewal/retirement overlap against real guest programs.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
subject=$here/../src/guest
umask 077
world=$(mktemp -d /tmp/ajo-domain-barrier.XXXXXX)
identity=$(stat -c '%d:%i' "$world")
cleanup() {
	[ -z "${sweeper-}" ] || kill "$sweeper" 2>/dev/null || true
	[ -z "${renewer-}" ] || kill "$renewer" 2>/dev/null || true
	[ ! -L "$world" ] && [ "$(stat -c '%d:%i' "$world")" = "$identity" ] || return 1
	rm -rf "$world"
}
trap cleanup EXIT HUP INT TERM
fail() { printf '%s\n' "$*" >&2; exit 1; }
export AJO_BARRIER_WORLD=$world
cat > "$world/mock" <<'MOCK'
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
	port-release) [ "$*" = preview.demo ] ;;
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
	*) exec /bin/busybox "$cmd" "$@" ;;
esac
MOCK
chmod 0755 "$world/mock"
mkdir -p "$world/bin" "$world/lib" "$world/run" "$world/var/lib/ajo-domains" \
	"$world/var/lib/ajo-ops/deploy/journals" "$world/var/lib/ajo-ops/domains/results" \
	"$world/var/lib/ajo-state/domains" "$world/var/lib/ajo-state/ports" "$world/var/lib/ajo-state/certs" \
	"$world/var/lib/ajo-state/previews" "$world/etc/nginx/http.d" "$world/etc/nginx/ajo-guards" "$world/etc/ssl/ajo"
chmod 0755 "$world/var/lib/ajo-ops/domains/results" "$world/var/lib/ajo-state/domains"
for cmd in busybox podman nginx acme-client; do ln -s "$world/mock" "$world/bin/$cmd"; done
ln -s "$world/mock" "$world/lib/port-release"
PATH=$world/bin:$PATH; export PATH
for program in domain app-domain app-vhost renew-cert preview-sweep; do
	sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/|$world/etc/|g" \
		-e "s|/run/ajo-|$world/run/ajo-|g" -e "s|/usr/local/libexec/ajo|$world/lib|g" \
		-e "s|/bin/busybox|$world/bin/busybox|g" -e "s|/usr/sbin/nginx|$world/bin/nginx|g" \
		-e "s|/usr/bin/acme-client|$world/bin/acme-client|g" \
		"$subject/$program.sh" > "$world/lib/$program"
	chmod 0755 "$world/lib/$program"
done
printf 'panel.test\n' > "$world/etc/hostname"
printf 'authority letsencrypt {\n api url "https://acme.invalid/directory"\n account key "/fixture/account.key"\n}\n' > "$world/etc/acme-client.conf"
printf 'port\tpreview.demo\t8082\n' > "$world/var/lib/ajo-state/ports/ports.tsv"
"$world/lib/app-vhost" preview.demo 8082 > /dev/null
"$world/lib/renew-cert" > /dev/null
[ "$(stat -c %a "$world/http-01-token")" = 644 ] ||
	fail 'renewal leaves its HTTP-01 token unreadable by nginx'
# A rotation nginx does not run fails and leaves the previous guard and vhost.
guards=$world/etc/nginx/ajo-guards
guard=$guards/preview.demo.panel.test.conf
vhost=$world/etc/nginx/http.d/30-app-preview.demo.conf
cp "$guard" "$world/guard-before"
cp "$vhost" "$world/vhost-before"
for fault in -t -s; do
	: > "$world/nginx-fails-$fault"
	"$world/lib/app-vhost" preview.demo 8082 > "$world/rotate.out" 2>&1 &&
		fail "rotation reported success when nginx $fault failed"
	rm "$world/nginx-fails-$fault"
	if ! cmp -s "$guard" "$world/guard-before" || ! cmp -s "$vhost" "$world/vhost-before"; then
		fail "nginx $fault failure did not restore the previous guard and vhost"
	fi
	[ "$(stat -c %a "$guard")" = 600 ] && [ "$(stat -c %a "$vhost")" = 644 ] ||
		fail "nginx $fault failure changed the restored modes"
	[ "$(ls -A "$guards")" = preview.demo.panel.test.conf ] && [ ! -e "$vhost.ajo" ] && [ ! -e "$vhost.old" ] ||
		fail "nginx $fault failure left a staged file"
	! grep -q preview-link "$world/rotate.out" || fail 'a failed rotation printed a link'
done
"$world/lib/app-vhost" preview.demo 8082 > "$world/rotate.out"
if cmp -s "$guard" "$world/guard-before" || ! grep -q '^preview-link: ' "$world/rotate.out"; then
	fail 'a successful deploy did not rotate the preview link'
fi
[ "$(ls -A "$guards")" = preview.demo.panel.test.conf ] || fail 'a successful rotation left a staged file'
mkfifo "$world/release-sweep" "$world/release-renew"
wait_file() {
	for _attempt in $(seq 1 100); do [ ! -f "$1" ] || return 0; sleep 0.05; done
	fail "barrier not reached: ${1##*/}"
}
AJO_BARRIER_ROLE=sweep "$world/lib/preview-sweep" > "$world/sweep.out" 2> "$world/sweep.err" &
sweeper=$!
wait_file "$world/sweep-paused"
AJO_BARRIER_ROLE=renew "$world/lib/renew-cert" > "$world/renew.out" 2> "$world/renew.err" &
renewer=$!
wait_file "$world/renew-waiter"
[ ! -f "$world/renew-paused" ] || fail 'renewal entered ingress while retirement held it'
printf 'release\n' > "$world/release-sweep"
wait "$sweeper" || fail 'serialized retirement failed'
sweeper=
wait_file "$world/renew-paused"
! grep -Fq 'preview.demo.panel.test' "$world/etc/nginx/http.d/20-tls.conf" || fail 'retired preview entered later renewal'
printf 'release\n' > "$world/release-renew"
wait "$renewer" || fail 'serialized renewal failed'
renewer=
printf 'PASS: retirement and complete renewal serialize under ingress\n'
[ -z "$sweeper" ] || { wait "$sweeper" || fail 'retirement failed'; sweeper=; }
[ ! -f "$world/etc/nginx/http.d/30-app-preview.demo.conf" ] || fail 'retired route remains'

# A failed image listing proves nothing about age: the preview keeps its data,
# logs, route and port claim, and the sweep reports the failure.
"$world/lib/app-vhost" preview.demo 8082 > /dev/null
mkdir -p "$world/var/lib/ajo-data/preview.demo" "$world/var/lib/ajo-logs/preview.demo"
printf 'live\n' > "$world/var/lib/ajo-data/preview.demo/db"
previews=$world/var/lib/ajo-state/previews/previews.tsv
printf 'schema\tajo.previews.state/v1\ngenerated\t1\nresult\tready\nreason\t\npreview\tpreview.demo\t1\t604801\n' > "$previews"
cp "$previews" "$world/previews.before"
if AJO_BARRIER_ROLE=listing-fails "$world/lib/preview-sweep" > "$world/sweep.out" 2> "$world/sweep.err"; then
	fail 'a failed image listing ended the sweep successfully'
fi
[ "$(cat "$world/var/lib/ajo-data/preview.demo/db")" = live ] || fail 'a failed listing deleted preview data'
[ -d "$world/var/lib/ajo-logs/preview.demo" ] || fail 'a failed listing deleted preview logs'
[ -f "$world/etc/nginx/http.d/30-app-preview.demo.conf" ] || fail 'a failed listing removed the preview route'
grep -Fqx "port$(printf '\t')preview.demo$(printf '\t')8082" "$world/var/lib/ajo-state/ports/ports.tsv" ||
	fail 'a failed listing dropped the port claim'
! grep -Eq '^listing-fails (rm|port-release)$' "$world/calls" || fail 'a failed listing began retirement'
cmp -s "$previews" "$world/previews.before" ||
	fail 'a failed listing replaced the last previews projection'
printf 'PASS: a failed image listing retires nothing and keeps the last projection\n'
