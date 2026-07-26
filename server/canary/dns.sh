#!/bin/sh
# Point one name at one address, in one zone, and record the id so the eraser
# owns it.
#
#   sh dns.sh add <name> <ipv4> <state-file>
#
# The zone is not a parameter. This script resolves ajo.dev once and uses only
# that id, and it refuses any name that is not inside it. That is the whole
# safety property, and it is here because the token in use can see a second zone
# that carries live records -- a scoped credential would be the better control,
# and this does not replace it. Both, or neither is enough.
#
# A dangling record pointing at an address the provider recycles is not
# untidiness, it is a subdomain takeover, so the id goes to disk before anything
# is verified.
set -u

AJO_DNS_ZONE=${AJO_DNS_ZONE:-ajo.dev}
AJO_DNS_API=${AJO_DNS_API:-https://api.cloudflare.com/client/v4}

log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }

api() {
	api_method=$1
	api_path=$2
	shift 2
	curl -s -X "$api_method" \
		-H "Authorization: Bearer $CF_API_TOKEN" \
		-H 'Content-Type: application/json' \
		"$@" "$AJO_DNS_API/$api_path"
}

# Deliberately crude: the fields wanted are flat strings and pulling in a JSON
# parser to read two of them is a dependency this does not need. But crude has to
# mean careful -- `.*"id":"..."` is greedy and picks the LAST id in the document,
# and a Cloudflare zone listing carries the owner's, the account's and the
# tenant's as well. That sends a write to something that is not a zone and comes
# back as an authentication error, which is a confusing way to learn you have a
# parsing bug. Anchor on the result object and take the first.
result_id() {
	sed -n 's/^{"result":\[\{0,1\}{"id":"\([a-zA-Z0-9]\{1,\}\)".*/\1/p' |
		head -1
}

[ -n "${CF_API_TOKEN:-}" ] ||
	die 'CF_API_TOKEN is not set'

action=${1:?usage: dns.sh add <name> <ipv4> <state-file>}
[ "$action" = add ] || die "unknown action: $action"
name=${2:?usage: dns.sh add <name> <ipv4> <state-file>}
address=${3:?usage: dns.sh add <name> <ipv4> <state-file>}
state=${4:?usage: dns.sh add <name> <ipv4> <state-file>}

# The guard. A name outside the zone never reaches an API call.
case $name in
	*".$AJO_DNS_ZONE") ;;
	*) die "refusing a name outside $AJO_DNS_ZONE: $name" ;;
esac
case $name in
	*[!a-z0-9.-]* | .* | *. | -* | *-)
		die "refusing a malformed name: $name"
		;;
esac
case $address in
	'' | *[!0-9.]*) die "refusing a malformed IPv4 address: $address" ;;
esac
[ -f "$state" ] && [ ! -L "$state" ] ||
	die "state file is unavailable: $state"

zone_id=$(api GET "zones?name=$AJO_DNS_ZONE" | result_id)
case $zone_id in
	[a-f0-9]*) ;;
	*) die "cannot resolve the $AJO_DNS_ZONE zone" ;;
esac
log "zone $AJO_DNS_ZONE resolved"

# proxied:false is not a preference. With Cloudflare in front, TLS terminates at
# their edge and an ACME http-01 challenge is answered by them, so the
# certificate this project is trying to prove it can obtain would never be
# exercised. Grey cloud means the request reaches our nginx.
created=$(api POST "zones/$zone_id/dns_records" --data "$(
	printf '{"type":"A","name":"%s","content":"%s","ttl":60,"proxied":false}' \
		"$name" "$address"
)")
record_id=$(printf '%s' "$created" | result_id)
case $record_id in
	[a-f0-9]*) ;;
	*)
		err 'cannot create the record'
		printf '%s\n' "$created" | head -c 300 >&2
		printf '\n' >&2
		exit 1
		;;
esac
printf 'dns\t%s\n' "$record_id" >> "$state"
log "$name -> $address (record $record_id, ttl 60, not proxied)"
