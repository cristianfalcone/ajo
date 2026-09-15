#!/bin/sh
# Real domain admission, renderers and recovery against a private filesystem.
# Commands requiring a running host are narrowly mocked; no DNS or container runs.
# The relocated sourced programs consume these shell globals.
# shellcheck disable=SC2034
set -eu
export LC_ALL=C
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
subject=$here/../src/guest
work=$(mktemp -d /tmp/ajo-domains-test.XXXXXX)
identity=$(stat -c '%d:%i' "$work")
cleanup() {
	[ -z "${holder-}" ] || kill "$holder" 2>/dev/null || true
	[ -z "${contender-}" ] || kill "$contender" 2>/dev/null || true
	[ ! -L "$work" ] && [ "$(stat -c '%d:%i' "$work")" = "$identity" ] || return 1
	rm -rf -- "$work"
}
trap cleanup EXIT
fail() { printf '[ajo] [error] domain test: %s\n' "$*" >&2; exit 1; }
umask 077

cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_DOMAIN_WORLD
cmd=${0##*/}
if [ "$cmd" = busybox ]; then cmd=$1; shift; fi
printf '%s\n' "$cmd" >> "$world/calls"
closed() {
	for fd in 8 9; do
		case $(/bin/busybox readlink "/proc/self/fd/$fd" 2>/dev/null || true) in
			"$world/run/ajo-ingress.lock" | "$world/var/lib/ajo-ops/deploy/lock") exit 97 ;;
		esac
	done
}
case $cmd in
	id) [ "$*" = '-u' ]; printf '0\n' ;;
	chown) [ "$1" = 0:0 ] ;;
	sync)
		if [ "$*" = "-f $world/var/lib/ajo-domains/preparing/meta.json" ] && [ -f "$world/fault-sync" ]; then
			rm "$world/fault-sync"
			exit 1
		fi
		exec /bin/busybox sync "$@"
		;;
	mv)
		for destination do :; done
		if [ "$destination" = "$world/var/lib/ajo-domains/state.json" ] && [ -f "$world/fault-rename" ]; then
			rm "$world/fault-rename"
			exit 1
		fi
		fault=
		case $destination in
			"$world/var/lib/ajo-domains/transaction") fault=snapshot ;;
			"$world/var/lib/ajo-domains/state.json") fault=state ;;
			"$world/var/lib/ajo-domains/transaction/meta.json") fault=commit ;;
			"$world/var/lib/ajo-domains/finished") fault=finish ;;
		esac
		if [ -n "$fault" ] && [ -f "$world/kill-$fault" ]; then
			/bin/busybox mv "$@"
			rm "$world/kill-$fault"
			kill -KILL "$PPID"
			exit 99
		fi
		if [ "$destination" = "$world/var/lib/ajo-domains/renewal.tsv" ]; then
			[ ! -f "$world/drop-attempt" ] || exit 1
			if [ -f "$world/wrong-attempt-name" ]; then
				[ "$1" != -f ] || shift
				sed -i 's/product[.]test/another.test/g' "$1"
			fi
		fi
		exec /bin/busybox mv "$@"
		;;
	flock)
		[ ! -f "$world/ingress-held" ] || : > "$world/ingress-waiter"
		exec /bin/busybox flock "$@"
		;;
	stat)
		if [ "$1" = -c ] && [ "$2" = %u:%g:%a ]; then
			owner=0:0
			case $3 in "$world/var/lib/ajo-env/"* | "$world/var/lib/ajo-ops/deploy/lock") owner=1000:1000 ;; esac
			printf '%s:%s\n' "$owner" "$(/bin/busybox stat -c %a "$3")"
		else exec /bin/busybox stat "$@"; fi
		;;
	su)
		closed
		[ "$1 $2 $3 $4" = '-s /bin/ash ajo-ops -c' ]
		exec /bin/ash -c "$5"
		;;
	podman)
		closed
		case "$1 $2" in
			'container exists') [ -f "$world/apps/$3" ] ;;
			'inspect --format')
				[ -f "$world/apps/$4" ] || exit 1
				case $3 in
					*Mounts*) [ ! -f "$world/protected" ] || printf '%s/var/lib/ajo-ops/requests\n' "$world" ;;
					*'range .Config.Env'*) cat "$world/apps/$4" ;;
					*) exit 97 ;;
				esac
				;;
			*) exit 97 ;;
		esac
		;;
	app-deploy)
		closed
		[ "$*" = recover ]
		: >> "$world/var/lib/ajo-ops/deploy/lock"
		chmod 0600 "$world/var/lib/ajo-ops/deploy/lock"
		;;
	nginx)
		closed
		case "$*" in '-t' | '-s reload') ;; *) exit 97 ;; esac
		if [ -f "$world/nginx-fail-once" ]; then rm "$world/nginx-fail-once"; exit 1; fi
		[ ! -f "$world/nginx-fail" ] || exit 1
		printf '%s\n' "$*" >> "$world/nginx"
		;;
	acme-client)
		while [ "$#" -gt 1 ]; do shift; done
		[ ! -f "$world/no-material" ] || exit 2
		case $1 in
			product.test) [ ! -f "$world/acme-domain-fails" ] || exit 1 ;;
			failing.*) exit 1 ;;
		esac
		printf 'certificate %s\n' "$1" > "$world/etc/ssl/ajo/$1.pem"
		printf 'fixture-key\n' > "$world/etc/ssl/ajo/$1.key"
		exit 0
		;;
	nslookup)
		[ "$1" = '-type=TXT' ] && [ "$2" = '_ajo.product.test' ] || exit 97
		[ ! -f "$world/dns-fail" ] || exit 1
		proof=$(jq -r '.entries[] | select(.app == "demo") | .proof' "$world/var/lib/ajo-domains/state.json")
		[ ! -f "$world/txt-wrong" ] || proof=wrong
		owner=_ajo.product.test
		[ ! -f "$world/txt-owner-case" ] || owner=_AJO.Product.Test
		[ ! -f "$world/txt-foreign" ] || owner=_ajo.other.test
		prefix=ajo-domain
		[ ! -f "$world/txt-case" ] || prefix=AJO-DOMAIN
		[ ! -f "$world/txt-suffix" ] || proof=${proof}extra
		[ ! -f "$world/txt-split" ] || proof=$(printf '%s' "$proof" | cut -c 1-16)
		printf 'Server: resolver.test\nAddress: 192.0.2.1:53\n\nNon-authoritative answer:\n%s\ttext = "%s=%s"\n' "$owner" "$prefix" "$proof"
		[ ! -f "$world/txt-duplicate" ] || printf '%s\ttext = "%s=%s"\n' "$owner" "$prefix" "$proof"
		[ ! -f "$world/txt-injected" ] || printf '_ajo.other.test\ttext = ""\n_ajo.product.test\ttext = "ajo-domain=%s"\n' "$proof"
		;;
	*) exec /bin/busybox "$cmd" "$@" ;;
esac
MOCK
chmod 0755 "$work/mock"

world=$work/world
export AJO_DOMAIN_WORLD=$world
PATH=$world/bin:$PATH
export PATH
mkdir -p "$world/bin" "$world/lib" "$world/apps" "$world/run" "$world/var/lib/ajo-domains" \
	"$world/var/lib/ajo-ops/deploy/journals" "$world/var/lib/ajo-ops/domains/results" \
	"$world/var/lib/ajo-state/domains" "$world/var/lib/ajo-state/ports" "$world/var/lib/ajo-state/certs" \
	"$world/var/lib/ajo-env" "$world/etc/nginx/http.d" "$world/etc/nginx/ajo-guards" "$world/etc/ssl/ajo"
chmod 0755 "$world/var/lib/ajo-ops/domains/results" "$world/var/lib/ajo-state/domains"
for command in busybox podman nginx acme-client; do ln -s "$work/mock" "$world/bin/$command"; done
ln -s "$work/mock" "$world/lib/app-deploy"
for program in domain app-domain app-vhost renew-cert; do
	sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/|$world/etc/|g" \
		-e "s|/run/ajo-|$world/run/ajo-|g" -e "s|/usr/local/libexec/ajo|$world/lib|g" \
		-e "s|/bin/busybox|$world/bin/busybox|g" -e "s|/usr/sbin/nginx|$world/bin/nginx|g" \
		-e "s|/usr/bin/acme-client|$world/bin/acme-client|g" \
		"$subject/$program.sh" > "$world/lib/$program"
	chmod 0755 "$world/lib/$program"
done
printf 'panel.test\n' > "$world/etc/hostname"
printf 'authority letsencrypt {\n api url "https://acme.invalid/directory"\n account key "/fixture/account.key"\n}\n' > "$world/etc/acme-client.conf"
chmod 0600 "$world/etc/acme-client.conf"
printf 'schema\tajo.ports.state/v1\ngenerated\t1\nresult\tready\nreason\t\nport\tdemo\t8081\nport\tother\t8082\nport\tadmin\t8080\n' > "$world/var/lib/ajo-state/ports/ports.tsv"
printf 'APP_URL=https://product.test\n' > "$world/apps/demo"
printf 'APP_URL=https://other.test\n' > "$world/apps/other"
printf 'APP_URL=https://product.test\nUNRELATED=private_fixture_value\n' > "$world/var/lib/ajo-env/demo.env"
chmod 0600 "$world/var/lib/ajo-env/demo.env"
request() { "$world/lib/app-domain" request "$@" > "$world/stdout" 2> "$world/stderr"; }
result() { jq -er --arg state "$2" --arg detail "$3" '.state == $state and .detail == $detail' "$world/var/lib/ajo-ops/domains/results/$1.json" >/dev/null || fail "wrong receipt $1"; }
registry=$world/var/lib/ajo-domains/state.json
projection=$world/var/lib/ajo-state/domains/domains.tsv

# Domain mutation recognizes only closed supervisor journal versions.
# Recovery has run before this barrier, but the root reader must still reject a
# pending/unknown record introduced during the operator-lock handoff.
deploy_journal=$world/var/lib/ajo-ops/deploy/journals/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json
jq -n '{schema:"ajo.deploy.journal/v2",id:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",mode:"config",target:"demo",size:0,
	sha256:"",deadline:1,version:"",previous:"",ops:"",environment:true,cleaned:true,phase:"terminal",state:"succeeded",detail:"ready",generated:1,finished:1}' > "$deploy_journal"
"$world/lib/app-domain" recover || fail 'closed terminal v2 journal blocked domain recovery'
jq '.schema = "ajo.deploy.journal/v3" | . + {legacy:false,held:""}' "$deploy_journal" > "$world/v3"
mv "$world/v3" "$deploy_journal"
"$world/lib/app-domain" recover || fail 'closed terminal v3 journal blocked domain recovery'
for mutation in '.schema = "ajo.deploy.journal/v4"' '.environment = "true"' '.cleaned = false' '.held = ("demo.ajo-legacy-" + .id) | .legacy = true | .cleaned = false' '.unexpected = true' '.phase = "replacing" | .state = "running"'; do
	cp "$deploy_journal" "$world/journal-before"
	jq "$mutation" "$world/journal-before" > "$deploy_journal"
	if "$world/lib/app-domain" recover; then fail 'unknown or pending journal passed domain barrier'; fi
	cp "$world/journal-before" "$deploy_journal"
done
jq 'del(.environment,.cleaned,.legacy,.held) | .schema = "ajo.deploy.journal/v1" | .mode = "ssh"' "$deploy_journal" > "$world/v1"
mv "$world/v1" "$deploy_journal"
"$world/lib/app-domain" recover || fail 'terminal v1 compatibility was lost'
rm "$deploy_journal"

for name in panel.test demo.panel.test; do
	request "reserved-${name%%.*}" add demo "$name" && fail 'reserved domain admitted'
	result "reserved-${name%%.*}" refused reserved_domain
done
for app in admin host ops backup bkp staging.demo preview.demo; do
	request "reserved-$app" add "$app" product.test && fail 'platform or environment admitted'
done
for name in '*.test' 'UPPER.test' '-bad.test' 'bad-.test' 'bad..test' 'bad.test;true' 'single'; do
	request malformed add demo "$name" && fail 'invalid domain admitted'
done
: > "$world/protected"
request protected add demo product.test && fail 'capability App admitted'
result protected refused target_unavailable
rm "$world/protected"
request add1 add demo product.test || fail 'valid production domain refused'
result add1 pending txt_required
[ "$(stat -c %a "$registry")" = 600 ] || fail 'registry is not private'
[ "$(stat -c %a "$world/var/lib/ajo-ops/domains/results/add1.json")" = 644 ] || fail 'receipt cannot cross the private mount'
proof=$(jq -r '.entries[0].proof' "$registry")
[ "${#proof}" -eq 64 ] || fail 'challenge size changed'
! grep -Fq "$proof" "$projection" || fail 'challenge entered public state'
[ ! -e "$world/etc/nginx/http.d/40-domain-demo.conf" ] || fail 'pending proof enabled ingress'
request add1 add demo product.test || fail 'same-ID retry refused'
request add1 add demo another.test && fail 'same-ID tuple changed'
request duplicate add other product.test && fail 'domain shared across Apps'
result duplicate refused domain_claimed
request second add demo another.test && fail 'App acquired two principals'
result second refused app_has_domain

printf 'APP_URL=https://old.test\n' > "$world/apps/demo"
request wrong-origin check demo product.test && fail 'stale actual origin admitted'
result wrong-origin refused origin_mismatch
printf 'APP_URL=https://product.test\n' > "$world/apps/demo"
printf 'APP_URL=https://old.test\n' > "$world/var/lib/ajo-env/demo.env"
request wrong-file check demo product.test && fail 'stale desired origin admitted'
result wrong-file refused origin_mismatch
printf 'APP_URL=https://product.test\nUNRELATED=private_fixture_value\n' > "$world/var/lib/ajo-env/demo.env"
for mode in dns-fail txt-wrong txt-duplicate txt-foreign txt-case txt-suffix txt-split txt-injected; do
	: > "$world/$mode"
	request "$mode" check demo product.test && fail 'invalid DNS proof admitted'
	case $mode in dns-fail) result "$mode" refused dns_unavailable ;; *) result "$mode" refused txt_missing ;; esac
	rm "$world/$mode"
done
cp "$registry" "$work/unexpired.json"
jq '.entries[0].expires = 1' "$registry" > "$work/expired.json"
cp "$work/expired.json" "$registry"
request expired check demo product.test && fail 'expired proof admitted'
result expired refused challenge_expired
request refresh add demo product.test || fail 'expired challenge could not refresh'
result refresh pending txt_required
[ "$(jq -r '.entries[0].proof' "$registry")" != "$proof" ] || fail 'refresh reused expired challenge'
printf 'APP_URL=https://product.test\nAPP_URL=https://product.test\n' > "$world/var/lib/ajo-env/demo.env"
request duplicate-origin check demo product.test && fail 'duplicate APP_URL admitted'
result duplicate-origin refused origin_mismatch
printf 'APP_URL=https://product.test\nUNRELATED=private_fixture_value\n' > "$world/var/lib/ajo-env/demo.env"
cp "$registry" "$work/pending.json"
# Inject actual write failures and process death at durable boundaries.
for fault in sync rename snapshot state; do
	case $fault in sync | rename) marker=fault-$fault ;; *) marker=kill-$fault ;; esac
	: > "$world/$marker"
	request "fault-$fault" check demo product.test && fail 'injected fault reported success'
	"$world/lib/app-domain" recover || fail 'write fault could not recover'
	cmp "$registry" "$work/pending.json" || fail 'fault changed pending ownership'
	[ ! -e "$world/etc/nginx/http.d/40-domain-demo.conf" ] || fail 'fault left unauthorized ingress'
	[ ! -e "$world/var/lib/ajo-domains/transaction" ] || fail 'fault recovery retained transaction'
	case $fault in
		sync) result "fault-$fault" failed snapshot_failed ;;
		rename) result "fault-$fault" failed registry_failed ;;
		*) result "fault-$fault" interrupted recovered ;;
	esac
done
: > "$world/no-material"
request no-material check demo product.test && fail 'missing TLS material reported active'
result no-material failed tls_failed
cmp "$registry" "$work/pending.json" || fail 'TLS failure changed ownership state'
[ ! -e "$world/etc/nginx/http.d/40-domain-demo.conf" ] || fail 'failed activation left custom ingress'
rm "$world/no-material"
: > "$world/nginx-fail-once"
request bad-http check demo product.test && fail 'failed HTTP activation succeeded'
result bad-http failed http_failed
cmp "$registry" "$work/pending.json" || fail 'HTTP failure changed ownership state'
# Old material is insufficient if this name failed renewal. A stale receipt
# or another name's success cannot satisfy the fresh invocation nonce.
printf 'old certificate\n' > "$world/etc/ssl/ajo/product.test.pem"
printf 'old fixture key\n' > "$world/etc/ssl/ajo/product.test.key"
for mode in acme-domain-fails drop-attempt wrong-attempt-name; do
	if [ "$mode" = drop-attempt ]; then
		printf 'attempt\t%s\ncert\tproduct.test\tok\tcurrent\n' "$proof" > "$world/var/lib/ajo-domains/renewal.tsv"
	fi
	: > "$world/$mode"
	request "$mode" check demo product.test && fail 'old material or unrelated result reported active'
	result "$mode" failed tls_failed
	cmp "$registry" "$work/pending.json" || fail 'unconfirmed issuance changed ownership state'
	rm "$world/$mode"
done
"$world/lib/app-vhost" failing 8082 > "$world/neighbour.log" 2>&1 || fail 'could not arrange neighbour fixture'
: > "$world/txt-owner-case"
request activate check demo product.test || fail 'valid domain failed with an unrelated failing certificate'
grep -Fq 'cert	failing.panel.test	failed	acme_status_1' "$world/var/lib/ajo-state/certs/certs.tsv" || fail 'neighbour failure was hidden'
result activate succeeded check
jq -e '.entries[0].active and .entries[0].verified' "$registry" >/dev/null || fail 'activation not durable'
grep -Fq 'domain	demo	product.test	true	active' "$projection" || fail 'active projection absent'
for site in "$world/etc/nginx/http.d/40-domain-demo.conf" "$world/etc/nginx/http.d/20-tls.conf"; do
	grep -Fq 'server_name product.test;' "$site" || fail 'exact domain not routed'
	grep -Fq 'proxy_pass http://127.0.0.1:8081;' "$site" || fail 'wrong App port'
	grep -Fq 'limit_conn ajo_per_ip 256;' "$site" || fail 'App connection policy changed'
	grep -Fq 'proxy_buffering off;' "$site" || fail 'SSE buffering changed'
	done
# A published commit must survive death before receipt or cleanup completion.
cp "$registry" "$work/committed.json"
for fault in commit finish; do
	: > "$world/kill-$fault"
	request "killed-$fault" check demo product.test && fail 'killed operation returned success'
	"$world/lib/app-domain" recover || fail 'committed recovery failed'
	result "killed-$fault" succeeded check
	cmp "$registry" "$work/committed.json" || fail 'committed state rolled back'
	[ ! -e "$world/var/lib/ajo-domains/transaction" ] && [ ! -e "$world/var/lib/ajo-domains/finished" ] || fail 'committed cleanup did not finish'
done
# A second renderer reaches the real flock while the first owner is held.
# It cannot validate/reload nginx until the owner releases the descriptor.
mkfifo "$world/ingress-release"
(
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	domain_lock || exit 1
	: > "$world/ingress-held"
	IFS= read -r release < "$world/ingress-release"
	rm "$world/ingress-held"
) &
holder=$!
for attempt in $(seq 1 100); do
	[ ! -f "$world/ingress-held" ] || break
	sleep 0.05
done
[ -f "$world/ingress-held" ] || fail 'holder did not acquire ingress'
("$world/lib/app-vhost" demo 8081 product.test > "$world/contender.log" 2>&1 && : > "$world/ingress-done") &
contender=$!
for attempt in $(seq 1 100); do
	[ ! -f "$world/ingress-waiter" ] || break
	sleep 0.05
done
[ -f "$world/ingress-waiter" ] && [ ! -f "$world/ingress-done" ] || fail 'renderer bypassed ingress lock'
printf 'release\n' > "$world/ingress-release"
wait "$holder" || fail 'ingress holder failed'
holder=
wait "$contender" || fail 'blocked renderer did not resume'
contender=
[ -f "$world/ingress-done" ] || fail 'renderer never completed after unlock'
request in-use remove demo product.test && fail 'live origin retired'
result in-use refused origin_in_use
printf 'APP_URL=https://next.test\n' > "$world/var/lib/ajo-env/demo.env"
request still-in-use remove demo product.test && fail 'desired env change retired actual origin'
result still-in-use refused origin_in_use
"$world/lib/app-domain" project || fail 'projection failed after env change'
grep -Fq 'domain	demo	product.test	false	origin_mismatch' "$projection" || fail 'stale origin still advertised active'
printf 'APP_URL=https://next.test\n' > "$world/apps/demo"

# Simulate process death after durable snapshot and partial files. The next
# operation restores exact previous bytes before accepting another request.
cp "$registry" "$work/active.json"
cp "$world/etc/nginx/http.d/40-domain-demo.conf" "$work/http.conf"
cp "$world/etc/nginx/http.d/20-tls.conf" "$work/tls.conf"
(
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	request_id=interrupted request_op=remove request_app=demo request_name=product.test
	domain_load && domain_lock && domain_begin || exit 1
	printf '{}\n' > "$registry"
	printf 'bad candidate\n' > "$world/etc/nginx/http.d/20-tls.conf"
	rm "$world/etc/nginx/http.d/40-domain-demo.conf"
) || fail 'could not arrange interrupted transaction'
: > "$world/nginx-fail"
"$world/lib/app-domain" recover && fail 'unconfirmed undo reload succeeded'
[ -f "$world/var/lib/ajo-domains/transaction/meta.json" ] || fail 'unconfirmed undo lost durable record'
request blocked remove demo product.test && fail 'new mutation bypassed incomplete undo'
[ ! -e "$world/var/lib/ajo-ops/domains/results/blocked.json" ] || fail 'uncertain undo fabricated a new result'
rm "$world/nginx-fail"
"$world/lib/app-domain" recover || fail 'interrupted transaction was not recovered'
result interrupted interrupted recovered
if ! cmp "$registry" "$work/active.json" || ! cmp "$world/etc/nginx/http.d/40-domain-demo.conf" "$work/http.conf" ||
	! cmp "$world/etc/nginx/http.d/20-tls.conf" "$work/tls.conf"; then fail 'undo did not restore exact files'; fi
[ ! -e "$world/var/lib/ajo-domains/transaction" ] || fail 'confirmed undo retained transaction'
# The boot path preserves exact verified domains and rejects a cloned registry.
awk '/^discard_foreign_tls\(\) \{/ { copy = 1 } copy { print } copy && /^\}/ { exit }' \
	"$subject/first-boot.sh" > "$work/discard.source"
sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/|$world/etc/|g" \
	-e "s|/bin/busybox|$world/bin/busybox|g" "$work/discard.source" > "$work/discard.sh"
printf 'foreign material\n' > "$world/etc/ssl/ajo/foreign.test.key"
(
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	# shellcheck source=/dev/null
	. "$work/discard.sh"
	applied_hostname=panel.test
	domain_lock && domain_recover boot && domain_load && discard_foreign_tls
) || fail 'boot cleanup failed'
[ -f "$world/etc/nginx/http.d/40-domain-demo.conf" ] && [ -f "$world/etc/ssl/ajo/product.test.key" ] || fail 'boot discarded a registered alias'
[ ! -e "$world/etc/ssl/ajo/foreign.test.key" ] || fail 'boot preserved a foreign key'
printf 'clone.test\n' > "$world/etc/hostname"
(
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	# shellcheck source=/dev/null
	. "$work/discard.sh"
	applied_hostname=clone.test
	domain_lock && domain_load && discard_foreign_tls
) || fail 'clone cleanup failed'
[ ! -e "$world/etc/nginx/http.d/40-domain-demo.conf" ] && [ ! -e "$world/etc/ssl/ajo/product.test.key" ] || fail 'cloned registry authorized a foreign alias'
printf 'panel.test\n' > "$world/etc/hostname"
printf 'APP_URL=https://product.test\n' > "$world/apps/demo"
printf 'APP_URL=https://product.test\n' > "$world/var/lib/ajo-env/demo.env"
request restore check demo product.test || fail 'verified alias could not be restored'
printf 'APP_URL=https://next.test\n' > "$world/apps/demo"
printf 'APP_URL=https://next.test\n' > "$world/var/lib/ajo-env/demo.env"
request retire remove demo product.test || fail 'unused principal could not retire'
result retire succeeded remove
jq -e '.entries | length == 0' "$registry" >/dev/null || fail 'retired name remains claimed'
[ ! -e "$world/etc/nginx/http.d/40-domain-demo.conf" ] && [ ! -e "$world/etc/ssl/ajo/product.test.key" ] || fail 'retired ingress/material remains'
! grep -Fq 'server_name product.test;' "$world/etc/nginx/http.d/20-tls.conf" || fail 'retired TLS still serves'
! grep -Fq private_fixture_value "$projection" "$world/stdout" "$world/stderr" "$world/var/lib/ajo-ops/domains/results/"*.json || fail 'unrelated environment value escaped'
printf '[ajo] domain admission, routing, origin, rollback and retirement passed\n'
