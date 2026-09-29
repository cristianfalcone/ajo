#!/bin/sh
# Certificate issuance against real guest programs in a private filesystem:
# the self-probe before a first request, per-name requests, the periodic
# backoff and the port 80 redirects. acme-client, nginx, wget and the clock
# are narrow mocks; nothing reaches a network or a real nginx.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest
export AJO_RENEW_WORLD=$work
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_RENEW_WORLD
cmd=${0##*/}
[ "$cmd" != busybox ] || { cmd=$1; shift; }
# applied: nginx's workers now run the blocks on disk.
applied() {
	rm -rf "$world/applied"
	mkdir "$world/applied"
	cp -R "$world/etc/nginx/http.d" "$world/etc/nginx/ajo-guards" "$world/applied"
}
case $cmd in
	id) printf '0\n' ;;
	chown) : ;;
	stat)
		if [ "$1" = -c ] && [ "$2" = %u:%g:%a ]; then printf '0:0:%s\n' "$(/bin/busybox stat -c %a "$3")"
		else exec /bin/busybox stat "$@"; fi ;;
	date) if [ -f "$world/now" ]; then cat "$world/now"; else exec /bin/busybox date "$@"; fi ;;
	wget)
		for url do :; done
		name=${url#http://}; name=${name%%/*}
		address=$name
		for arg do case $arg in --header=Host:\ *) name=${arg#--header=Host: } ;; esac; done
		# nginx's workers run the blocks of the last reload they applied: a
		# slow reload lands after as many requests as it names, and until
		# then the old workers hand a name they have no block for to the
		# default server, which closes the connection.
		stale=
		if [ -s "$world/reloading" ]; then
			reloading=$(cat "$world/reloading")
			printf '%s\n' "$((reloading - 1))" > "$world/reloading"
			if [ "$reloading" -gt 0 ]; then stale=yes; else : > "$world/reloading"; applied; fi
		fi
		blocks=$(cat "$world/applied/http.d"/*.conf 2>/dev/null || :)
		marker=$(printf '%s\n' "$blocks" | awk -v name="$name;" '
			$1 == "server_name" { serving = $2 == name }
			serving && $3 == "/.well-known/acme-challenge/ajo-block" { sub(/;$/, "", $7); print $7 }')
		# app-vhost's check that nginx runs its new block: the marker of the
		# block the workers run for the name.
		case $url in */acme-challenge/ajo-block)
			[ -n "$marker" ] || exit 4
			printf '%s' "$marker"
			exit 0 ;;
		esac
		[ -z "$stale" ] || printf '%s\n' "$blocks" | grep -Fqx "	server_name $name;" || exit 4
		if [ "$address" = "$name" ]; then printf 'probe %s\n' "$name" >> "$world/calls"
		else printf 'probe %s at %s\n' "$name" "$address" >> "$world/calls"; fi
		[ ! -f "$world/unreachable-$name" ] || exit 4
		# A server that echoes the file name of the path, not this host.
		if [ -f "$world/echo-$name" ]; then printf '%s\n' "${url##*/ajo-probe-}"; exit 0; fi
		# A missing challenge file is a 404, an error status.
		cat "$world/var/www/acme/${url##*/}" 2>/dev/null || exit 8 ;;
	acme-client)
		for name do :; done
		printf 'acme %s\n' "$name" >> "$world/calls"
		printf 'trust %s %s\n' "${SSL_CERT_FILE-default}" "${SSL_CERT_DIR-default}" >> "$world/calls"
		[ ! -e /proc/self/fd/8 ] && [ ! -e /proc/self/fd/9 ] || printf 'lock held by acme-client\n' >> "$world/calls"
		[ ! -f "$world/acme-fail-$name" ] || { printf 'acme-client: %s: authorization failed\n' "$name" >&2; exit 1; }
		if [ -f "$world/acme-stall-$name" ]; then
			# A worker that outlives its main process and ignores TERM.
			(trap '' TERM; exec /bin/busybox sleep 60) &
			printf '%s\n' "$!" > "$world/acme-worker"
			wait
		fi
		[ ! -s "$world/etc/ssl/ajo/$name.pem" ] || exit 2
		printf 'fixture cert\n' > "$world/etc/ssl/ajo/$name.pem"
		printf 'fixture key\n' > "$world/etc/ssl/ajo/$name.key" ;;
	logger)
		[ "$*" = '-t renew-cert' ] || exit 97
		sed 's/^/syslog /' >> "$world/calls" ;;
	nginx)
		case "$*" in '-t' | '-s reload') ;; *) exit 97 ;; esac
		if [ "$*" = '-s reload' ]; then
			if [ -f "$world/slow-reload" ]; then cp "$world/slow-reload" "$world/reloading"; else applied; fi
		fi
		printf 'nginx %s\n' "$*" >> "$world/calls" ;;
	# app-vhost's pause between checks; the acme-client bound keeps real time.
	sleep) [ "$*" = 0.2 ] || exec /bin/busybox sleep "$@" ;;
	*) exec /bin/busybox "$cmd" "$@" ;;
esac
MOCK
chmod 0755 "$work/mock"
mkdir -p "$work/bin" "$work/lib" "$work/run" "$work/var/lib/ajo-domains" \
	"$work/var/lib/ajo-state/domains" "$work/var/lib/ajo-state/ports" "$work/var/lib/ajo-state/certs" \
	"$work/var/lib/ajo-origins" "$work/etc/nginx/http.d" "$work/etc/nginx/ajo-guards" \
	"$work/etc/nginx/ajo-https" "$work/etc/ssl/ajo" "$work/var/www/acme" "$work/etc/acme"
chmod 0755 "$work/var/lib/ajo-state/domains"
for cmd in busybox nginx acme-client wget; do ln -s "$work/mock" "$work/bin/$cmd"; done
PATH=$work/bin:$PATH; export PATH
# Programs source lib.sh by that name; the others drop their extension.
for program in lib.sh domain app-vhost renew-cert first-cert; do
	sed -e "s|/var/lib/|$work/var/lib/|g" -e "s|/etc/|$work/etc/|g" -e "s|/var/www/|$work/var/www/|g" \
		-e "s|/run/ajo-|$work/run/ajo-|g" -e "s|/usr/local/libexec/ajo|$work/lib|g" \
		-e "s|/bin/busybox|$work/bin/busybox|g" -e "s|/usr/sbin/nginx|$work/bin/nginx|g" \
		-e "s|/usr/bin/acme-client|$work/bin/acme-client|g" -e "s|/usr/bin/wget|$work/bin/wget|g" \
		-e 's|^acme_bound=90$|acme_bound=2|' \
		"$subject/${program%.sh}.sh" > "$work/lib/$program"
	chmod 0755 "$work/lib/$program"
done
# The 15-minute hook the image installs, which the minute job runs.
mkdir -p "$work/etc/periodic/15min"
awk '/^\tguest_file \/etc\/periodic\/15min\/ajo-renew-cert / { take = 1; next } take && /^EOF$/ { exit } take' \
	"$root/src/providers/digitalocean.sh" |
	sed -e "s|/usr/local/libexec/ajo|$work/lib|g" -e "s|/bin/busybox|$work/bin/busybox|g" \
	> "$work/etc/periodic/15min/ajo-renew-cert"
grep -q renew-cert "$work/etc/periodic/15min/ajo-renew-cert" || fail 'cannot extract the 15-minute hook'
chmod 0755 "$work/etc/periodic/15min/ajo-renew-cert"
printf 'panel.test\n' > "$work/etc/hostname"
printf 'authority letsencrypt {\n api url "https://acme.invalid/directory"\n account key "/fixture/account.key"\n}\n' > "$work/etc/acme-client.conf"
printf 'port\tdemo\t8081\n' > "$work/var/lib/ajo-state/ports/ports.tsv"
certs=$work/var/lib/ajo-state/certs/certs.tsv
retry=$work/var/lib/ajo-domains/retry.tsv
redirect=$work/etc/nginx/ajo-https/demo.panel.test.conf
renew() {
	: > "$work/calls"
	renew_status=0
	"$work/lib/renew-cert" "$@" > "$work/out" 2> "$work/err" || renew_status=$?
}
row() { grep -Fqx "cert	$1" "$certs" || { cat "$certs" >&2; fail "$2"; }; }
called() { grep -Fqx "$1" "$work/calls"; }

# The App's port 80 block includes its redirect inside the proxied location;
# the ACME challenge location has none.
"$work/lib/app-vhost" demo 8081 > /dev/null
vhost=$work/etc/nginx/http.d/30-app-demo.conf
awk '
	$1 == "location" && $2 == "/" && $3 == "{" { root = 1 }
	$1 == "location" && $2 != "/" { root = 0 }
	$1 == "include" && $2 ~ /ajo-https/ {
		if (root && $2 ~ /\/etc\/nginx\/ajo-https\/demo[.]panel[.]test[.]con\[f\];$/) included++; else invalid = 1
	}
	END { exit included == 1 && !invalid ? 0 : 1 }
' "$vhost" || fail 'the App vhost does not include its redirect in the proxied location only'

# exact <site> <directory> <name>: every include of <directory> in <site>
# expands, as nginx expands it with glob(3), to the name's own file only and
# never to that of a name beginning with `<name>.conf`.
exact() {
	: > "$2/$3.conf"
	: > "$2/$3.conf.shop.test.conf"
	exact_includes=$(awk -v dir="$2/" '$1 == "include" && index($2, dir) == 1 { sub(/;$/, "", $2); print $2 }' "$1")
	[ -n "$exact_includes" ] || fail "$1 includes nothing from $2"
	for exact_include in $exact_includes; do
		# shellcheck disable=SC2086 # the include is a glob
		set -- "$@" $exact_include
		[ "$#" -eq 4 ] && [ "$4" = "$2/$3.conf" ] || fail "$1 includes another name's file from $2"
		set -- "$1" "$2" "$3"
	done
	rm "$2/$3.conf" "$2/$3.conf.shop.test.conf"
}
exact "$vhost" "$work/etc/nginx/ajo-https" demo.panel.test
exact "$vhost" "$work/etc/nginx/ajo-guards" demo.panel.test

# A server that answers the probe's path with its file name is not this
# host: the file's content never travels in the URL.
: > "$work/echo-demo.panel.test"
renew demo.panel.test
called 'probe demo.panel.test' || fail 'the echo server was not probed'
! grep -q '^acme ' "$work/calls" || fail 'a server echoing the probe path passed the probe'
row 'demo.panel.test	failed	name_unreachable' 'the echoing name has no row'
rm "$work/echo-demo.panel.test"

# A name that does not reach this host is never requested: no failed
# authorization, no error and no redirect, and port 80 keeps serving.
: > "$work/unreachable-panel.test"
: > "$work/unreachable-demo.panel.test"
renew
[ "$renew_status" -ne 0 ] || fail 'an unreachable name reported success'
called 'probe demo.panel.test' || fail 'the first request was not probed'
! grep -q '^acme ' "$work/calls" || fail 'a name was requested before it reached this host'
! grep -q '\[error\]' "$work/err" || fail 'waiting for DNS was reported as an error'
row 'demo.panel.test	failed	name_unreachable' 'the unreachable name has no row'
[ ! -s "$retry" ] || fail 'waiting for DNS counted as a failed authorization'
[ -z "$(ls "$work/var/www/acme")" ] || fail 'the probe left its file in the challenge directory'
[ -z "$(ls "$work/etc/nginx/ajo-https")" ] || fail 'a name without a certificate redirects'

# Until the host holds a certificate, the minute job runs the periodic
# renewal and sends its output to syslog, keeping its status.
: > "$work/calls"
"$work/lib/first-cert" && fail 'the minute job hid a pending certificate'
called 'probe panel.test' || fail 'the minute job did not run the renewal'
! grep -q '^syslog ' "$work/calls" || fail 'the minute job logged a name waiting for DNS'

# A minute job still in progress makes the next one exit at once rather than
# queue behind the ingress lock.
exec 7> "$work/run/ajo-first-cert.lock"
# BusyBox timeout's watcher of the last probe holds the previous run's lock
# briefly after it exits.
lock_wait=0
until flock -n 7; do
	[ "$lock_wait" -lt 30 ] || fail 'cannot hold the minute job lock'
	lock_wait=$((lock_wait + 1))
	sleep 0.1
done
: > "$work/calls"
"$work/lib/first-cert" 7>&- && fail 'a skipped minute job reported success'
[ ! -s "$work/calls" ] || fail 'the minute job ran beside one in progress'
exec 7>&-

rm "$work/unreachable-panel.test"
: > "$work/acme-fail-panel.test"
: > "$work/calls"
"$work/lib/first-cert" && fail 'the minute job hid a failed authorization'
grep -Fqx 'syslog [ajo] acme-client: panel.test: authorization failed' "$work/calls" ||
	fail 'the minute job did not send acme-client output to syslog'
rm "$work/acme-fail-panel.test"

# Once the host name reaches it, one name is requested alone; the other
# keeps its row. Its TLS block and redirect appear together, and the
# success clears the host name's backoff.
renew panel.test
[ "$renew_status" -eq 0 ] || { cat "$work/err" >&2; fail 'the host certificate request failed'; }
[ "$(grep '^acme ' "$work/calls")" = 'acme panel.test' ] || fail 'a named request touched another name'
row 'panel.test	ok	renewed' 'the host name has no success row'
row 'demo.panel.test	failed	name_unreachable' 'a named request dropped another row'
grep -Fqx '	server_name panel.test;' "$work/etc/nginx/http.d/20-tls.conf" || fail 'the host is not served over TLS'
# shellcheck disable=SC2016
[ "$(cat "$work/etc/nginx/ajo-https/panel.test.conf")" = 'return 308 https://$host$request_uri;' ] ||
	fail 'the host name does not redirect to HTTPS'
[ ! -e "$redirect" ] || fail 'a name without a certificate redirects'
if ! called 'nginx -t' || ! called 'nginx -s reload'; then fail 'the new redirect was not validated and loaded'; fi
called 'trust default default' || fail 'acme-client was given a trust root no metadata named'
# The host's own TLS block, and only it, serves the host key fingerprints.
[ "$(awk '$1 == "location" && $2 == "=" { print $3 }' "$work/etc/nginx/http.d/20-tls.conf")" = \
	/.well-known/ajo/host-keys ] || fail 'the host TLS block does not serve its host key fingerprints'
grep -Fqx "		alias $work/var/lib/ajo-state/host-keys;" "$work/etc/nginx/http.d/20-tls.conf" ||
	fail 'the host key fingerprints are served from another file'

# A failed authorization counts; the redirect stays absent and port 80 serves.
rm "$work/unreachable-demo.panel.test"
: > "$work/acme-fail-demo.panel.test"
printf '1800000000\n' > "$work/now"
renew
[ "$renew_status" -ne 0 ] || fail 'a failed authorization reported success'
grep -Fqx '[ajo] acme-client: demo.panel.test: authorization failed' "$work/err" ||
	fail 'acme-client output did not reach the caller with the prefix'
grep -Fq '[ajo] [error] renew-cert: acme-client failed (1) for demo.panel.test' "$work/err" ||
	fail 'the failure was not reported'
row 'demo.panel.test	failed	acme_status_1' 'the failure has no row'
row 'panel.test	ok	current' 'a current name was not checked'
[ "$(cat "$retry")" = "$(printf 'demo.panel.test\t1\t1800000000')" ] || fail 'the failure did not start a backoff'
[ "$(stat -c %a "$retry")" = 600 ] || fail 'the retry record is not private'
[ ! -e "$redirect" ] || fail 'a failed certificate redirects'
! called 'lock held by acme-client' || fail 'acme-client inherited a lock'

# With the host certificate in place, the minute job does nothing.
: > "$work/calls"
"$work/lib/first-cert" || fail 'the minute job failed with the host certificate present'
[ ! -s "$work/calls" ] || fail 'the minute job ran with the host certificate present'

# The periodic run waits out the backoff: 15 minutes after one failure,
# 30 after two, less a minute of slack; the named request does not.
printf '1800000830\n' > "$work/now"
renew
! called 'acme demo.panel.test' || fail 'the periodic run ignored the backoff'
! grep -q '\[error\]' "$work/err" || fail 'a name in its backoff reported an error'
row 'demo.panel.test	failed	acme_status_1' 'a name in its backoff lost its row'
[ "$(cat "$retry")" = "$(printf 'demo.panel.test\t1\t1800000000')" ] || fail 'the backoff changed without an attempt'
printf '1800000840\n' > "$work/now"
renew
called 'acme demo.panel.test' || fail 'the periodic run did not retry after the backoff'
[ "$(cat "$retry")" = "$(printf 'demo.panel.test\t2\t1800000840')" ] || fail 'the second failure did not double the backoff'
printf '1800002579\n' > "$work/now"
renew
! called 'acme demo.panel.test' || fail 'the second backoff did not double'
renew demo.panel.test
called 'acme demo.panel.test' || fail 'a named request waited for the backoff'
[ "$(cut -f 2 "$retry")" = 3 ] || fail 'a named failure did not count'

# A stalled authority is bounded (two seconds here) and named, and no
# acme-client process outlives the run, even one that ignores TERM.
rm "$work/acme-fail-demo.panel.test"
: > "$work/acme-stall-demo.panel.test"
stall_start=$(date +%s)
renew demo.panel.test
[ "$(($(date +%s) - stall_start))" -lt 7 ] || fail 'a stalled acme-client outlived its bound'
row 'demo.panel.test	failed	acme_timeout' 'a stalled request was not reported as a timeout'
grep -Fq '[ajo] [error] renew-cert: acme-client timed out for demo.panel.test' "$work/err" ||
	fail 'the timeout was not reported'
stall_worker=$(cat "$work/acme-worker")
stall_wait=0
while [ -d "/proc/$stall_worker" ] && ! grep -q '^State:[[:space:]]*Z' "/proc/$stall_worker/status" 2>/dev/null; do
	[ "$stall_wait" -lt 20 ] || fail 'an acme-client worker survived its bound'
	stall_wait=$((stall_wait + 1))
	sleep 0.1
done
rm "$work/acme-stall-demo.panel.test"

# After four failures a named request waits out the backoff as well,
# reporting the kept reason, and tries again once it has passed.
[ "$(cut -f 2 "$retry")" = 4 ] || fail 'the timeout did not count'
renew demo.panel.test
[ "$renew_status" -ne 0 ] || fail 'a name in its backoff reported success'
! called 'acme demo.panel.test' || fail 'a named request spent a fifth failure inside the backoff'
row 'demo.panel.test	failed	acme_timeout' 'a named request in its backoff lost its row'
printf '1800009719\n' > "$work/now"

# Success clears the backoff and redirects the name.
renew demo.panel.test
[ "$renew_status" -eq 0 ] || { cat "$work/err" >&2; fail 'the App certificate request failed'; }
row 'demo.panel.test	ok	renewed' 'the App name has no success row'
[ ! -s "$retry" ] || fail 'a success kept its backoff'
[ -f "$redirect" ] || fail 'a served name does not redirect'
grep -Fqx '	server_name demo.panel.test;' "$work/etc/nginx/http.d/20-tls.conf" &&
	[ "$(grep -c '/.well-known/ajo/host-keys' "$work/etc/nginx/http.d/20-tls.conf")" = 1 ] ||
	fail 'an App TLS block serves the host key fingerprints'

# A name the TLS site no longer serves stops redirecting.
rm "$vhost" "$work/etc/ssl/ajo/demo.panel.test.pem" "$work/etc/ssl/ajo/demo.panel.test.key"
renew
[ ! -e "$redirect" ] || fail 'a name without a TLS block still redirects'
[ -f "$work/etc/nginx/ajo-https/panel.test.conf" ] || fail 'the host lost its redirect'
renew demo.panel.test
[ "$renew_status" -eq 2 ] || fail 'a name this host does not serve was accepted'

# With the root user-data gave, acme-client trusts that root alone.
printf 'root\n' > "$work/etc/acme/local-root.pem"
renew panel.test
called "trust $work/etc/acme/local-root.pem /var/empty" ||
	fail 'acme-client was not confined to the root user-data gave'

# Memory, not the port range, bounds the Apps: a name on the last port is
# served, and a site proxying past it stops the run.
printf 'port\tdemo\t8081\nport\tshop\t9079\n' > "$work/var/lib/ajo-state/ports/ports.tsv"
"$work/lib/app-vhost" shop 9079 > /dev/null
renew shop.panel.test
[ "$renew_status" -eq 0 ] || { cat "$work/err" >&2; fail 'a name on the last port was refused'; }
grep -Fqx '		proxy_pass http://127.0.0.1:9079;' "$work/etc/nginx/http.d/20-tls.conf" ||
	fail 'the name on the last port is not served over TLS'
sed -i 's/127[.]0[.]0[.]1:9079;/127.0.0.1:9080;/' "$work/etc/nginx/http.d/30-app-shop.conf"
renew
[ "$renew_status" -ne 0 ] || fail 'a site proxying past the range was renewed'
grep -Fq 'proxies a port outside the claimed range' "$work/err" || fail 'the site past the range was not named'

# A name under localhost resolves nowhere on the host: the probe asks its
# nginx on loopback by the name, and a name that answers there is requested.
rm "$work/etc/nginx/http.d/30-app-"*.conf
: > "$work/var/lib/ajo-state/ports/ports.tsv"
printf 'notes.localhost\n' > "$work/etc/hostname"
renew notes.localhost
called 'probe notes.localhost at 127.0.0.1' || fail 'a localhost name was not probed on loopback'
called 'acme notes.localhost' || fail 'a localhost name answering on loopback was not requested'

# nginx applies a reload after the signal returns: until its new workers run,
# a new name reaches the default server, which closes the connection. The
# route is live when app-vhost returns, so the certificate request right
# after a deployment finds the name.
printf 'port\tnotes\t8081\n' > "$work/var/lib/ajo-state/ports/ports.tsv"
printf '3\n' > "$work/slow-reload"
"$work/lib/app-vhost" notes 8081 > /dev/null || fail 'a slow reload failed the route'
renew notes.notes.localhost
[ "$renew_status" -eq 0 ] || { cat "$certs" >&2; fail 'the name was unreachable right after its route was reloaded'; }
called 'acme notes.notes.localhost' || fail 'the name was not requested right after its route was reloaded'
# nginx never running the block fails the route and restores the previous ingress.
printf '1000\n' > "$work/slow-reload"
"$work/lib/app-vhost" shop 8082 > "$work/out" 2>&1 && fail 'a block nginx never ran reported success'
grep -Fq 'app-vhost: nginx does not serve the block, the previous ingress is restored' "$work/out" ||
	fail 'the unserved block was not reported'
[ ! -e "$work/etc/nginx/http.d/30-app-shop.conf" ] || fail 'the unserved block was left in place'
rm "$work/slow-reload" "$work/reloading"
# A redeployed preview: until the reload lands, the old workers answer the name
# from its previous block, whose guard still honors the previous link. The
# route returns only once nginx runs the new block, and a reload nginx never
# applies restores the previous guard instead of printing a new link.
preview_guard=$work/etc/nginx/ajo-guards/feature.notes.notes.localhost.conf
"$work/lib/app-vhost" feature.notes 8083 > /dev/null || fail 'the preview route failed'
printf '3\n' > "$work/slow-reload"
"$work/lib/app-vhost" feature.notes 8083 > /dev/null || fail 'a slow reload failed a redeployed preview'
cmp -s "$work/applied/ajo-guards/feature.notes.notes.localhost.conf" "$preview_guard" ||
	fail 'a redeployed preview returned while nginx still ran its previous guard'
cp "$preview_guard" "$work/guard-before"
printf '1000\n' > "$work/slow-reload"
"$work/lib/app-vhost" feature.notes 8083 > "$work/out" 2>&1 &&
	fail 'a redeployed preview whose block nginx never ran reported success'
grep -Fq 'app-vhost: nginx does not serve the block, the previous ingress is restored' "$work/out" ||
	fail 'the unserved preview block was not reported'
! grep -q preview-link "$work/out" || fail 'an unserved preview block printed a new link'
cmp -s "$preview_guard" "$work/guard-before" || fail 'the unserved preview block did not restore the previous guard'
rm "$work/slow-reload" "$work/reloading" "$work/guard-before"

log 'certificate probe, backoff, redirects, trust root, port range, localhost probe and reload wait passed'
