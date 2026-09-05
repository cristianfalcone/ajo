#!/bin/sh
# Create one unproxied A record inside the configured zone. Record its identity
# immediately so an interrupted session can still clean it up.
set -u
log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
# shellcheck source=cloudflare.sh
. "$here/cloudflare.sh"

[ -n "${CF_API_TOKEN:-}" ] || die 'CF_API_TOKEN is not set'
action=${1:?usage: dns.sh add <name> <ipv4> <state-file>}
[ "$action" = add ] || die "unknown action: $action"
name=${2:?usage: dns.sh add <name> <ipv4> <state-file>}
address=${3:?usage: dns.sh add <name> <ipv4> <state-file>}
state=${4:?usage: dns.sh add <name> <ipv4> <state-file>}
case $name in *".$AJO_DNS_ZONE") ;; *) die "refusing a name outside $AJO_DNS_ZONE: $name" ;; esac
case $name in *[!a-z0-9.-]* | .* | *. | -* | *-) die "refusing a malformed name: $name" ;; esac
printf '%s\n' "$address" | awk -F. '
	NF != 4 { exit 1 }
	{ for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1 }
' || die "refusing a malformed IPv4 address: $address"
[ -f "$state" ] && [ ! -L "$state" ] || die "state file is unavailable: $state"

zone_id=$(cloudflare_zone) || die "cannot resolve the $AJO_DNS_ZONE zone"
log "zone $AJO_DNS_ZONE resolved"
# Prove appendability before the POST; the comment is never a deletion target.
printf '# dns %s %s\n' "$name" "$address" >> "$state" ||
	die "cannot record to the state file: $state"
body=$(jq -cn --arg name "$name" --arg address "$address" \
	'{type:"A",name:$name,content:$address,ttl:60,proxied:false}') || die 'cannot encode DNS record'
created=$(cloudflare POST "zones/$zone_id/dns_records" --data "$body") ||
	die 'cannot create the record'
record_id=$(printf '%s\n' "$created" | cloudflare_id) || die 'record response has no valid id'
printf 'dns\t%s\n' "$record_id" >> "$state" || {
	err "created record $record_id and CANNOT record it in $state"
	err "delete it by hand now -- $name resolves and nothing owns it"
	exit 1
}
log "$name -> $address (record $record_id, ttl 60, not proxied)"
