#!/bin/sh
# Real domain admission, renderers and recovery against a private filesystem.
# Commands requiring a running host are narrowly mocked; no DNS or container runs.
# The relocated sourced programs consume these shell globals.
# shellcheck disable=SC2034
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest
teardown() {
	[ -z "${holder-}" ] || kill "$holder" 2>/dev/null || true
	[ -z "${contender-}" ] || kill "$contender" 2>/dev/null || true
}

cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_DOMAIN_WORLD
cmd=${0##*/}
if [ "$cmd" = busybox ]; then cmd=$1; shift; fi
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
			"$world/var/lib/ajo-origins/demo/origins.json") fault=origins ;;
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
		shift 4
		exec /bin/ash -c "$@"
		;;
	podman)
		closed
		case "$1 $2" in
			'container exists') [ -f "$world/apps/$3" ] ;;
			'inspect --format')
				[ -f "$world/apps/$4" ] || exit 1
				case $3 in
					*'.Destination "/ajo/origin"'*)
						[ ! -f "$world/wrong-origin-mount" ] || exit 0
						printf '%s/var/lib/ajo-origins/%s|false\n' "$world" "$4" ;;
					*AJO_ORIGINS_FILE*)
						[ ! -f "$world/legacy-origin" ] || exit 0
						printf 'AJO_ORIGINS_FILE=/ajo/origin/origins.json\n' ;;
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
		[ "$1" = '-type=TXT' ] || exit 97
		name=${2#_ajo.}
		[ ! -f "$world/dns-fail" ] || exit 1
		proof=$(jq -r --arg name "$name" '.entries[] | select(.app == "demo" and .name == $name) | .proof' "$world/var/lib/ajo-domains/state.json")
		[ ! -f "$world/txt-wrong" ] || proof=wrong
		owner=_ajo.$name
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

world=$work/world
export AJO_DOMAIN_WORLD=$world
PATH=$world/bin:$PATH
export PATH
mkdir -p "$world/bin" "$world/lib" "$world/apps" "$world/run" "$world/var/lib/ajo-domains" \
	"$world/var/lib/ajo-ops/deploy/journals" "$world/var/lib/ajo-ops/results" \
	"$world/var/lib/ajo-state/domains" "$world/var/lib/ajo-state/ports" "$world/var/lib/ajo-state/certs" \
	"$world/var/lib/ajo-origins" "$world/var/lib/ajo-env" "$world/etc/nginx/http.d" "$world/etc/nginx/ajo-guards" "$world/etc/nginx/ajo-https" \
	"$world/etc/ssl/ajo" "$world/var/www/acme"
chmod 0755 "$world/var/lib/ajo-ops/results" "$world/var/lib/ajo-state/domains" "$world/var/lib/ajo-origins"
for command in busybox podman nginx acme-client wget; do ln -s "$work/mock" "$world/bin/$command"; done
ln -s "$work/mock" "$world/lib/app-deploy"
# Programs source lib.sh by that name; the others drop their extension.
for program in lib.sh domain app-domain app-vhost renew-cert; do
	sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/|$world/etc/|g" \
		-e "s|/run/ajo-|$world/run/ajo-|g" -e "s|/usr/local/libexec/ajo|$world/lib|g" \
		-e "s|/bin/busybox|$world/bin/busybox|g" -e "s|/usr/sbin/nginx|$world/bin/nginx|g" \
		-e "s|/usr/bin/acme-client|$world/bin/acme-client|g" -e "s|/usr/bin/wget|$world/bin/wget|g" \
		-e "s|/var/www/|$world/var/www/|g" \
		"$subject/${program%.sh}.sh" > "$world/lib/$program"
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
result() { jq -er --arg state "$2" --arg detail "$3" '.state == $state and .detail == $detail' "$world/var/lib/ajo-ops/results/domain.$1.json" >/dev/null || { jq -r '[.state,.detail] | join("/")' "$world/var/lib/ajo-ops/results/domain.$1.json" >&2; cat "$world/stderr" >&2; fail "wrong receipt $1"; }; }
registry=$world/var/lib/ajo-domains/state.json
projection=$world/var/lib/ajo-state/domains/domains.tsv
product_hash=$(printf product.test | sha256sum); product_hash=${product_hash%% *}
alias_hash=$(printf alias.test | sha256sum); alias_hash=${alias_hash%% *}
product_file=40-domain-$product_hash.conf
alias_file=40-domain-$alias_hash.conf

# Domain mutation waits for settled, cleaned deployments in whole journals of
# the current format. Recovery has run before this barrier, but the root reader
# must still reject a pending, earlier, inconsistent or unreadable record.
deploy_journal=$world/var/lib/ajo-ops/deploy/journals/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json
jq -n '{schema:"ajo.deploy.journal/v6",id:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",mode:"config",target:"demo",size:0,
	sha256:"",deadline:1,version:"",previous:"",ops:"",previous_ops:"",environment:true,cleaned:true,
	phase:"terminal",state:"succeeded",detail:"ready",url:"https://demo.panel.test",https:"",generated:1,finished:1}' > "$deploy_journal"
"$world/lib/app-domain" recover || fail 'a settled journal blocked domain recovery'
cp "$deploy_journal" "$world/journal-before"
for mutation in '.phase = "replacing" | .state = "running" | .finished = 0 | .cleaned = false' \
	'.schema = "ajo.deploy.journal/v3" | . + {legacy:false,held:""}' '.schema = "ajo.deploy.journal/v7"' \
	'del(.state)' '.state = "running"' '.phase = "replacing"' '.cleaned = false' unreadable; do
	if [ "$mutation" = unreadable ]; then printf 'not a journal\n' > "$deploy_journal"
	else jq "$mutation" "$world/journal-before" > "$deploy_journal"; fi
	if "$world/lib/app-domain" recover 2>/dev/null; then fail "an unsettled or invalid journal passed the domain barrier: $mutation"; fi
done
rm "$deploy_journal"
# The registry is a private record checked whole, as a 0600 regular file of at
# most 128 KiB below a 0700 root. Any other one stops ingress.
jq -n --arg proof "$(printf '%064d' 0)" '{schema:"ajo.domains/v1",host:"panel.test",entries:[{app:"demo",
	name:"product.test",proof:$proof,expires:1,verified:false,active:false,detail:"txt_required"}]}' > "$work/registry.json"
cp "$work/registry.json" "$registry"
"$world/lib/app-domain" project || fail 'a valid domain registry was refused'
for mutation in unreadable symlink public root oversized '.entries += [.entries[0] | .app = "other"]' \
	'.entries[0].active = true' '.entries = [.entries[0] + (range(9) | {name:("n" + tostring + ".test")})]' \
	'.entries[0].name = "product"' '.entries[0].app = "admin"' '.entries[0].verified = "false"' \
	'.entries[0].proof = "short"' '. + {extra:true}'; do
	rm -f "$registry"
	case $mutation in
		unreadable) printf 'not a registry\n' > "$registry" ;;
		symlink) ln -s "$work/registry.json" "$registry" ;;
		public) cp "$work/registry.json" "$registry"; chmod 0644 "$registry" ;;
		root) cp "$work/registry.json" "$registry"; chmod 0755 "${registry%/*}" ;;
		oversized) { cat "$work/registry.json"; printf '%131072s\n' ''; } > "$registry" ;;
		*) jq "$mutation" "$work/registry.json" > "$registry" ;;
	esac
	if "$world/lib/app-domain" project 2>/dev/null; then fail "an invalid domain registry was projected: $mutation"; fi
	chmod 0700 "${registry%/*}"
done
rm "$registry"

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
[ "$(stat -c %a "$world/var/lib/ajo-ops/results/domain.add1.json")" = 644 ] || fail 'receipt cannot cross the private mount'
proof=$(jq -r '.entries[0].proof' "$registry")
[ "${#proof}" -eq 64 ] || fail 'challenge size changed'
# The receipt is bound to its request: kind, ID, operation, App and domain. Only
# a pending add carries the challenge out of the registry.
jq -e --arg proof "$proof" 'keys == ["challenge","detail","domain","expires","generated","id","kind",
	"operation","schema","state","target"] and .schema == "ajo.receipt/v1" and .kind == "domain" and
	.id == "add1" and .operation == "add" and .target == "demo" and .domain == "product.test" and
	.challenge == $proof and .expires > .generated' "$world/var/lib/ajo-ops/results/domain.add1.json" >/dev/null ||
	fail 'the pending receipt lost its binding or challenge'
jq -e 'has("challenge") or has("expires") | not' "$world/var/lib/ajo-ops/results/domain.protected.json" >/dev/null ||
	fail 'a refused receipt carried a challenge'
! grep -Fq "$proof" "$projection" || fail 'challenge entered public state'
[ ! -e "$world/etc/nginx/http.d/$product_file" ] || fail 'pending proof enabled ingress'
request add1 add demo product.test || fail 'same-ID retry refused'
request add1 add demo another.test && fail 'same-ID tuple changed'
# The receipt is operator-owned: root trusts only a regular file there, never a
# link to a receipt whose tuple matches.
jq '.id = "linked" | .domain = "alias.test"' "$world/var/lib/ajo-ops/results/domain.add1.json" > "$work/linked.json"
ln -s "$work/linked.json" "$world/var/lib/ajo-ops/results/domain.linked.json"
cp "$registry" "$work/registry-linked.json"
request linked add demo alias.test && fail 'a linked receipt answered the request'
cmp -s "$registry" "$work/registry-linked.json" || fail 'a request with a linked receipt changed the registry'
[ -L "$world/var/lib/ajo-ops/results/domain.linked.json" ] || fail 'a linked receipt was replaced'
rm "$world/var/lib/ajo-ops/results/domain.linked.json"
request duplicate add other product.test && fail 'domain shared across Apps'
result duplicate refused domain_claimed
request second add demo another.test || fail 'second App alias refused'
result second pending txt_required
[ "$(jq '.entries | length' "$registry")" -eq 2 ] || fail 'second alias replaced first'
request second-remove remove demo another.test || fail 'pending alias could not retire'
result second-remove succeeded remove
[ "$(jq '.entries | length' "$registry")" -eq 1 ] || fail 'pending removal changed sibling'
"$world/lib/app-domain" origins demo || fail 'could not prepare App origins'
origins=$world/var/lib/ajo-origins/demo/origins.json
jq -e '. == {schema:"ajo.origins/v1",origins:["https://demo.panel.test"]}' "$origins" >/dev/null || fail 'generated origin missing before alias activation'
cp "$origins" "$work/origins-before.json"
for mode in legacy-origin wrong-origin-mount; do
	: > "$world/$mode"
	request "$mode" check demo product.test && fail 'container without mounted origins admitted'
	result "$mode" refused origin_mismatch
	rm "$world/$mode"
done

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
for fault in sync rename snapshot state origins; do
	case $fault in sync | rename) marker=fault-$fault ;; *) marker=kill-$fault ;; esac
	: > "$world/$marker"
	request "fault-$fault" check demo product.test && fail 'injected fault reported success'
	"$world/lib/app-domain" recover || fail 'write fault could not recover'
	cmp "$registry" "$work/pending.json" || fail 'fault changed pending ownership'
	[ ! -e "$world/etc/nginx/http.d/$product_file" ] || fail 'fault left unauthorized ingress'
	[ ! -e "$world/var/lib/ajo-domains/transaction" ] || fail 'fault recovery retained transaction'
	cmp "$origins" "$work/origins-before.json" || fail 'fault changed mounted origins'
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
[ ! -e "$world/etc/nginx/http.d/$product_file" ] || fail 'failed activation left custom ingress'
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
# The check requests its own name only; the periodic run reports the neighbour.
"$world/lib/renew-cert" > /dev/null 2>&1 && fail 'a failing neighbour renewed'
grep -Fq 'cert	failing.panel.test	failed	acme_status_1' "$world/var/lib/ajo-state/certs/certs.tsv" || fail 'neighbour failure was hidden'
grep -Fq 'cert	product.test	ok	' "$world/var/lib/ajo-state/certs/certs.tsv" || fail 'the periodic run lost the active domain'
result activate succeeded check
jq -e '.entries[0].active and .entries[0].verified' "$registry" >/dev/null || fail 'activation not durable'
grep -Fq 'domain	demo	product.test	true	active' "$projection" || fail 'active projection absent'

rm "$world/apps/demo"
request stopped-canonical remove demo product.test && fail 'stopped App retired its configured canonical alias'
result stopped-canonical refused origin_in_use
jq -e '.entries[] | select(.app == "demo" and .name == "product.test" and .active)' "$registry" >/dev/null || fail 'stopped canonical refusal changed registry'
printf 'APP_URL=https://product.test\n' > "$world/apps/demo"
jq -e '.origins == ["https://demo.panel.test","https://product.test"]' "$origins" >/dev/null || fail 'generated and custom origins were not retained'
[ "$(stat -c %a "$origins")" = 444 ] || fail 'App origins are writable'
"$world/lib/app-vhost" demo 8081 > /dev/null || fail 'generated App route could not refresh'
for site in "$world/etc/nginx/http.d/$product_file" "$world/etc/nginx/http.d/20-tls.conf"; do
	grep -Fq 'server_name product.test;' "$site" || fail 'exact domain not routed'
	grep -Fq 'proxy_pass http://127.0.0.1:8081;' "$site" || fail 'wrong App port'
	grep -Fq 'limit_conn ajo_per_ip 256;' "$site" || fail 'App connection policy changed'
	grep -Fq 'proxy_buffering off;' "$site" || fail 'SSE buffering changed'
	done
current=$world/etc/nginx/http.d/$product_file
# A verified name under the host's own would shadow a generated vhost:
# admission refuses one, and every renderer skips one.
cp "$registry" "$work/unshadowed.json"
render_tls() {
	rm "$world/etc/nginx/http.d/20-tls.conf"
	if ! "$world/lib/renew-cert" > "$work/renew.log" 2>&1; then
		# Only the failing neighbour from above, retried or in its backoff, may
		# fail the render.
		! grep '\[error\]' "$work/renew.log" | grep -Fvq 'for failing.panel.test' || fail "$1"
	fi
	grep -Fq 'server_name product.test;' "$world/etc/nginx/http.d/20-tls.conf" || fail "$1"
}
jq '.entries += [.entries[0] | .name = "ghost.panel.test"]' "$work/unshadowed.json" > "$registry"
render_tls 'a shadowing registry entry stopped certificate rendering'
! grep -Fq 'ghost.panel.test' "$world/etc/nginx/http.d/20-tls.conf" || fail 'a name under the host shadowed its vhosts'
"$world/lib/app-vhost" demo 8081 product.test > /dev/null 2>&1 || fail 'a shadowing registry entry entered the allowed origins'
"$world/lib/app-vhost" demo 8081 ghost.panel.test > /dev/null 2>&1 && fail 'a name under the host received an alias vhost'
cp "$work/unshadowed.json" "$registry"
render_tls 'certificate rendering did not recover'
# Several names share one App while each keeps its route, proof and certificate.
rm "$world/txt-owner-case"
request alias-add add demo alias.test || fail 'second custom name refused'
request alias-check check demo alias.test || fail 'second custom name could not activate'
result alias-check succeeded check
jq -e '[.entries[] | select(.app == "demo" and .active)] | length == 2' "$registry" >/dev/null || fail 'second activation changed its sibling'
jq -e '.origins == ["https://demo.panel.test","https://product.test","https://alias.test"]' "$origins" >/dev/null || fail 'allowed origins lost a sibling'
for route in 30-app-demo.conf "$product_file" "$alias_file"; do
	[ -s "$world/etc/nginx/http.d/$route" ] || fail 'an App address is missing'
done
request alias-remove remove demo alias.test || fail 'additional domain could not retire'
result alias-remove succeeded remove
[ ! -e "$world/etc/nginx/http.d/$alias_file" ] && [ ! -e "$world/etc/ssl/ajo/alias.test.pem" ] || fail 'removed alias kept ingress'
[ -s "$world/etc/nginx/http.d/$product_file" ] && [ -s "$world/etc/nginx/http.d/30-app-demo.conf" ] || fail 'alias removal retired a sibling'
jq -e '.origins == ["https://demo.panel.test","https://product.test"]' "$origins" >/dev/null || fail 'alias removal changed sibling origins'
for count in 1 2 3 4 5 6 7; do request "limit-$count" add demo "alias$count.test" || fail 'valid bounded alias refused'; done
request limit-overflow add demo overflow.test && fail 'per-App domain bound was ignored'
result limit-overflow refused app_domains_full
for count in 1 2 3 4 5 6 7; do request "limit-remove-$count" remove demo "alias$count.test" || fail 'bounded alias could not retire'; done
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
	. "$world/lib/lib.sh"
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
cp "$world/etc/nginx/http.d/$product_file" "$work/http.conf"
cp "$world/etc/nginx/http.d/20-tls.conf" "$work/tls.conf"
cp "$origins" "$work/origins-active.json"
(
	# shellcheck source=/dev/null
	. "$world/lib/lib.sh"
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	request_id=interrupted request_op=remove request_app=demo request_name=product.test
	domain_load && domain_lock && domain_begin || exit 1
	printf '{}\n' > "$registry"
	printf 'bad candidate\n' > "$world/etc/nginx/http.d/20-tls.conf"
	printf '{}\n' > "$world/origins-candidate"
	mv -f "$world/origins-candidate" "$origins"
	rm "$world/etc/nginx/http.d/$product_file"
) || fail 'could not arrange interrupted transaction'
: > "$world/nginx-fail"
"$world/lib/app-domain" recover && fail 'unconfirmed undo reload succeeded'
[ -f "$world/var/lib/ajo-domains/transaction/meta.json" ] || fail 'unconfirmed undo lost durable record'
request blocked remove demo product.test && fail 'new mutation bypassed incomplete undo'
[ ! -e "$world/var/lib/ajo-ops/results/domain.blocked.json" ] || fail 'uncertain undo fabricated a new result'
rm "$world/nginx-fail"
undo=$world/var/lib/ajo-domains/transaction/meta.json
cp "$undo" "$work/undo.json"
# Only a whole undo or commit record of add, check or remove continues. Any
# other one stops recovery before it restores, publishes or retires anything.
for mutation in unreadable symlink public oversized '.phase = "garbage"' '.op = "migrate"' \
	'.files += ["legacy"]' '.files += [.files[0]]' '.id = "../escape"' '. + {extra:true}'; do
	rm -f "$undo"
	case $mutation in
		unreadable) printf 'not an undo record\n' > "$undo" ;;
		symlink) ln -s "$work/undo.json" "$undo" ;;
		public) cp "$work/undo.json" "$undo"; chmod 0644 "$undo" ;;
		oversized) { cat "$work/undo.json"; printf '%2048s\n' ''; } > "$undo" ;;
		*) jq -c "$mutation" "$work/undo.json" > "$undo" ;;
	esac
	"$world/lib/app-domain" recover 2>/dev/null && fail "an invalid undo record was recovered: $mutation"
	[ -d "$world/var/lib/ajo-domains/transaction" ] && [ ! -e "$world/var/lib/ajo-ops/results/domain.interrupted.json" ] ||
		fail "an invalid undo record finished its transaction: $mutation"
done
rm "$undo"
cp "$work/undo.json" "$undo"
"$world/lib/app-domain" recover || fail 'interrupted transaction was not recovered'
result interrupted interrupted recovered
if ! cmp "$registry" "$work/active.json" || ! cmp "$world/etc/nginx/http.d/$product_file" "$work/http.conf" ||
	! cmp "$world/etc/nginx/http.d/20-tls.conf" "$work/tls.conf" || ! cmp "$origins" "$work/origins-active.json"; then fail 'undo did not restore exact files'; fi
[ ! -e "$world/var/lib/ajo-domains/transaction" ] || fail 'confirmed undo retained transaction'
# The boot path preserves exact verified domains and rejects a cloned registry.
awk '/^discard_foreign_tls\(\) \{/ { copy = 1 } copy { print } copy && /^\}/ { exit }' \
	"$subject/first-boot.sh" > "$work/discard.source"
sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/etc/|$world/etc/|g" \
	-e "s|/bin/busybox|$world/bin/busybox|g" "$work/discard.source" > "$work/discard.sh"
printf 'foreign material\n' > "$world/etc/ssl/ajo/foreign.test.key"
(
	# shellcheck source=/dev/null
	. "$world/lib/lib.sh"
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	# shellcheck source=/dev/null
	. "$work/discard.sh"
	applied_hostname=panel.test
	domain_lock && domain_recover boot && domain_load && discard_foreign_tls
) || fail 'boot cleanup failed'
[ -f "$current" ] && [ -f "$world/etc/ssl/ajo/product.test.key" ] || fail 'boot did not preserve a registered alias'
[ ! -e "$world/etc/ssl/ajo/foreign.test.key" ] || fail 'boot preserved a foreign key'
printf 'clone.test\n' > "$world/etc/hostname"
(
	# shellcheck source=/dev/null
	. "$world/lib/lib.sh"
	# shellcheck source=/dev/null
	. "$world/lib/domain"
	# shellcheck source=/dev/null
	. "$work/discard.sh"
	applied_hostname=clone.test
	domain_lock && domain_load && discard_foreign_tls
) || fail 'clone cleanup failed'
[ ! -e "$world/etc/nginx/http.d/$product_file" ] && [ ! -e "$world/etc/ssl/ajo/product.test.key" ] || fail 'cloned registry authorized a foreign alias'
printf 'panel.test\n' > "$world/etc/hostname"
printf 'APP_URL=https://product.test\n' > "$world/apps/demo"
printf 'APP_URL=https://product.test\n' > "$world/var/lib/ajo-env/demo.env"
request restore check demo product.test || fail 'verified alias could not be restored'
printf 'APP_URL=https://demo.panel.test\n' > "$world/apps/demo"
printf 'APP_URL=https://demo.panel.test\n' > "$world/var/lib/ajo-env/demo.env"
request retire remove demo product.test || fail 'unused principal could not retire'
result retire succeeded remove
jq -e '.entries | length == 0' "$registry" >/dev/null || fail 'retired name remains claimed'
[ ! -e "$world/etc/nginx/http.d/$product_file" ] && [ ! -e "$world/etc/ssl/ajo/product.test.key" ] || fail 'retired ingress/material remains'
! grep -Fq 'server_name product.test;' "$world/etc/nginx/http.d/20-tls.conf" || fail 'retired TLS still serves'
! grep -Fq private_fixture_value "$projection" "$world/stdout" "$world/stderr" "$world/var/lib/ajo-ops/results/"*.json || fail 'unrelated environment value escaped'
jq -e '.origins == ["https://demo.panel.test"]' "$origins" >/dev/null || fail 'custom retirement removed the generated origin'
[ -s "$world/etc/nginx/http.d/30-app-demo.conf" ] || fail 'custom retirement removed the generated route'
printf '[ajo] domain admission, routing, origin, rollback and retirement passed\n'
