#!/bin/sh
# Delete only identities recorded in a canary receipt. DNS must be gone before
# its host is released. A failed lookup is unknown state, never proof of absence.
set -u
state=${1:?usage: cleanup.sh <state-file>}
failed=0
log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; failed=1; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
# shellcheck source=cloudflare.sh
. "$here/cloudflare.sh"

[ -f "$state" ] && [ ! -L "$state" ] ||
	{ err "state file is unavailable: $state"; exit 1; }
# Validate whole rows before splitting identifiers for the deletion loop.
awk -F '\t' '
	/^#/ || /^$/ || $1 == "known-host" { next }
	NF != 2 { bad=1; next }
	$1 ~ /^(droplet|image|ssh-key)$/ { if ($2 !~ /^[1-9][0-9]*$/) bad=1; next }
	$1 == "dns" { if (length($2) != 32 || $2 !~ /^[0-9a-f]+$/) bad=1; next }
	$1 == "tag" { if ($2 !~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/) bad=1; next }
	{ bad=1 }
	END { exit bad ? 1 : 0 }
' "$state" || { err 'invalid cleanup receipt'; exit 1; }

# 0 = absent, 1 = present, 2 = lookup failed.
is_gone() {
	query_kind=$1
	query_id=$2
	case $query_kind in
		dns)
			query_zone=$(cloudflare_zone) || return 2
			if query_reply=$(cloudflare GET "zones/$query_zone/dns_records/$query_id"); then
				query_found=$(printf '%s\n' "$query_reply" | cloudflare_id) || return 2
				[ "$query_found" = "$query_id" ] || return 2
				return 1
			else
				query_status=$?
				[ "$query_status" -eq 4 ] && return 0
				return 2
			fi
			;;
		droplet | image | ssh-key | tag)
			case $query_kind in
				droplet) query_path=droplets/$query_id ;;
				image) query_path=images/$query_id ;;
				ssh-key) query_path=account/keys/$query_id ;;
				tag) query_path=tags/$query_id ;;
			esac
			set -- doctl compute "$query_kind" get "$query_id" -o json ;;
		*) return 2 ;;
	esac
	if query_reply=$("$@" 2>&1); then
		if [ "$query_kind" = image ] &&
			printf '%s\n' "$query_reply" | grep -Eq '"status"[[:space:]]*:[[:space:]]*"deleted"'; then
			return 0
		fi
		return 1
	fi
	# Only this GET's status establishes absence. doctl wraps the same SDK
	# detail in JSON for -o json; older versions emitted plain text.
	query_prefix="GET https://api.digitalocean.com/v2/$query_path: 404"
	case $query_reply in
		"$query_prefix" | "$query_prefix "* | "Error: $query_prefix" | "Error: $query_prefix "*) return 0 ;;
	esac
	if printf '%s\n' "$query_reply" | jq -e -s --arg prefix "$query_prefix" '
		select(length == 1) | .[0] |
		select(type == "object") | .errors |
		select(type == "array" and length == 1) | .[0] |
		select(type == "object") | .detail |
		select(type == "string") |
		. == $prefix or startswith($prefix + " ")
	' >/dev/null 2>&1; then
		return 0
	fi
	return 2
}

erase() {
	case $1 in
		droplet | image | ssh-key | tag) doctl compute "$1" delete -f "$2" ;;
		dns)
			erase_zone=$(cloudflare_zone) || return 1
			erase_reply=$(cloudflare DELETE "zones/$erase_zone/dns_records/$2") || return 1
			erase_id=$(printf '%s\n' "$erase_reply" | cloudflare_id) || return 1
			[ "$erase_id" = "$2" ]
			;;
		*) return 1 ;;
	esac
}

remove() {
	probe=0
	is_gone "$1" "$2" || probe=$?
	case $probe in
		0) log "$1 $2 is already gone"; return 0 ;;
		1) ;;
		*) err "cannot query $1 $2; deletion is unverified"; return 1 ;;
	esac
	attempt=1
	while [ "$attempt" -le 5 ]; do
		if erase "$1" "$2" >/dev/null 2>&1; then break; fi
		# A failed response may follow a completed deletion. Confirm it
		# independently before issuing the same bounded retry.
		if is_gone "$1" "$2"; then
			log "$1 $2 deleted and confirmed gone"
			return 0
		fi
		log "$1 $2 delete attempt $attempt failed, retrying"
		attempt=$((attempt + 1))
		sleep 10
	done
	[ "$attempt" -le 5 ] || { err "could not delete $1 $2 in 5 attempts"; return 1; }
	poll=1
	while [ "$poll" -le 24 ]; do
		probe=0
		is_gone "$1" "$2" || probe=$?
		case $probe in
			0) log "$1 $2 deleted and confirmed gone"; return 0 ;;
			1) ;;
			*) err "cannot query $1 $2 after deletion"; return 1 ;;
		esac
		poll=$((poll + 1))
		sleep 5
	done
	err "$1 $2 still exists two minutes after deletion"
	return 1
}

for kind in dns droplet image ssh-key tag; do
	ids=$(awk -v kind="$kind" -F '\t' '$1 == kind { print $2 }' "$state") || {
		err "cannot read the state file: $state"
		exit 1
	}
	for id in $ids; do
		if ! remove "$kind" "$id"; then
			failed=1
			if [ "$kind" = dns ]; then
				err 'DNS cleanup failed; preserving hosts and their remaining resources'
				exit 1
			fi
		fi
	done
done
[ "$failed" -eq 0 ] || {
	err "cleanup did NOT complete; keep $state and retry after resolving the failure"
	exit 1
}
log 'every recorded resource is gone'
log 'run verify.sh for an independent account check'
