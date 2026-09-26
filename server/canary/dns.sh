#!/bin/sh
# Create one unproxied A record inside the ajo.dev zone. Declare it in the
# receipt before it exists, so an interrupted session can still clean it up.
set -u
log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
# shellcheck source=cloudflare.sh
. "$here/cloudflare.sh"

action=${1:?usage: dns.sh add <name> <ipv4> <state-file>}
[ "$action" = add ] || die "unknown action: $action"
name=${2:?usage: dns.sh add <name> <ipv4> <state-file>}
address=${3:?usage: dns.sh add <name> <ipv4> <state-file>}
state=${4:?usage: dns.sh add <name> <ipv4> <state-file>}
case $name in *.ajo.dev) ;; *) die "refusing a name outside ajo.dev: $name" ;; esac
case $name in *[!a-z0-9.-]* | .* | *. | -* | *-) die "refusing a malformed name: $name" ;; esac
printf '%s\n' "$address" | awk -F. '
	NF != 4 { exit 1 }
	{ for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1 }
' || die "refusing a malformed IPv4 address: $address"
[ -f "$state" ] && [ ! -L "$state" ] || die "state file is unavailable: $state"
# cleanup.sh refuses a receipt without its session row, so a record created
# into one could never be erased.
awk -F '\t' '
	/^#/ || /^$/ || $1 == "known-host" { next }
	{ ok = NF == 2 && $1 == "session" && $2 ~ /^[A-Za-z0-9][A-Za-z0-9._-]*-[0-9]+$/; exit }
	END { exit !ok }
' "$state" || die "the state file does not start with a session row: $state"

zone_id=$(cloudflare_zone) || die 'cannot resolve the ajo.dev zone'
log 'zone ajo.dev resolved'
existing=$(cloudflare_records "$zone_id" "$name") || die "cannot query A records named $name"
[ -z "$existing" ] || die "refusing to create $name: an A record with that name exists"
# The pending row, flushed before the POST, lets cleanup find the record by
# exact name and address when the POST reply, or the row below, is lost.
printf 'dns-pending\t%s\t%s\n' "$name" "$address" >> "$state" ||
	die "cannot record to the state file: $state"
sync -- "$state" || die "cannot flush the state file: $state"
body=$(jq -cn --arg name "$name" --arg address "$address" \
	'{type:"A",name:$name,content:$address,ttl:60,proxied:false}') || die 'cannot encode DNS record'
created=$(cloudflare POST "zones/$zone_id/dns_records" --data "$body") ||
	die 'cannot create the record'
record_id=$(printf '%s\n' "$created" | cloudflare_id) || die 'record response has no valid id'
printf 'dns\t%s\n' "$record_id" >> "$state" || {
	err "created record $record_id and CANNOT record it in $state"
	err "cleanup.sh finds $name through its dns-pending row; if that row is lost too, delete the record by hand"
	exit 1
}
log "$name -> $address (record $record_id, ttl 60, not proxied)"
