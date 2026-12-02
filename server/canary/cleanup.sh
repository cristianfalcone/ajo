#!/bin/sh
# Delete only identities recorded in a canary receipt that carry its session's
# mark. DNS must be gone before its host is released. A failed lookup is unknown
# state, never proof of absence.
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
# Validate whole rows before splitting identifiers for the deletion loop. The
# first row names the session tag, `<mark>-<digits>`; every other row belongs
# to that session.
awk -F '\t' '
	/^#/ || /^$/ || $1 == "known-host" { next }
	!rows++ { if (NF != 2 || $1 != "session" || $2 !~ /^[A-Za-z0-9][A-Za-z0-9._-]*-[0-9]+$/) bad=1; next }
	$1 == "dns-pending" {
		if (NF != 3 || $2 !~ /^[a-z0-9][a-z0-9.-]*\.ajo\.dev$/ || $3 !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) bad=1
		next
	}
	NF != 2 { bad=1; next }
	$1 ~ /^(droplet|image|ssh-key)$/ { if ($2 !~ /^[1-9][0-9]*$/) bad=1; next }
	$1 == "dns" { if (length($2) != 32 || $2 !~ /^[0-9a-f]+$/) bad=1; next }
	$1 == "tag" { if ($2 !~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/) bad=1; next }
	{ bad=1 }
	END { exit bad ? 1 : 0 }
' "$state" || { err 'invalid cleanup receipt'; exit 1; }
session=$(awk -F '\t' '$1 == "session" { print $2; exit }' "$state") || {
	err "cannot read the state file: $state"
	exit 1
}
mark=${session%-*}

preserve_hosts() {
	err 'DNS cleanup failed; preserving hosts and their remaining resources'
	exit 1
}

if grep -q '^dns' "$state"; then
	zone=$(cloudflare_zone) || { err 'cannot query the ajo.dev zone'; preserve_hosts; }
fi

# 0 = absent, 1 = present and this session's, 2 = lookup failed,
# 3 = present without the session's mark, 4 = the session tag still tags
# $tag_count resources.
is_gone() {
	query_kind=$1
	query_id=$2
	if [ "$query_kind" = dns ]; then
		if query_reply=$(cloudflare GET "zones/$zone/dns_records/$query_id"); then
			query_name=$(printf '%s\n' "$query_reply" | jq -er --arg id "$query_id" '
				.result | select(.id == $id) | .name | strings') || return 2
			awk -F '\t' -v name="$query_name" '
				$1 == "dns-pending" && $2 == name { found = 1 }
				END { exit !found }
			' "$state" || return 3
			return 1
		else
			query_status=$?
			[ "$query_status" -eq 4 ] && return 0
			return 2
		fi
	fi
	case $query_kind in
		droplet) query_path=droplets/$query_id ;;
		image) query_path=images/$query_id ;;
		ssh-key) query_path=account/keys/$query_id ;;
		tag) query_path=tags/$query_id ;;
	esac
	if query_reply=$(doctl compute "$query_kind" get "$query_id" -o json 2>&1); then
		query_owner=$(printf '%s\n' "$query_reply" | jq -er \
			--arg kind "$query_kind" --arg tag "$session" --arg mark "$mark" '
			select(type == "array" and length == 1) | .[0] | select(type == "object") |
			if $kind == "image" and .status == "deleted" then "gone"
			elif (if $kind == "droplet" then (.tags | type) == "array" and any(.tags[]; . == $tag)
				elif $kind == "image" then (.name | type) == "string" and (.name | startswith($mark))
				else .name == $tag end)
			then
				# Deleting a tag untags every resource, and verify.sh finds a
				# Droplet whose ID never reached the receipt only by this tag.
				if $kind != "tag" then "owned"
				else .resources.count | select(type == "number" and . >= 0) |
					if . == 0 then "owned" else "busy \(.)" end end
			else "foreign" end') || return 2
		case $query_owner in
			gone) return 0 ;;
			owned) return 1 ;;
			"busy "*) tag_count=${query_owner#busy }; return 4 ;;
			*) return 3 ;;
		esac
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
	if [ "$1" = dns ]; then
		erase_reply=$(cloudflare DELETE "zones/$zone/dns_records/$2") || return 1
		erase_id=$(printf '%s\n' "$erase_reply" | cloudflare_id) || return 1
		[ "$erase_id" = "$2" ]
	else
		doctl compute "$1" delete -f "$2"
	fi
}

# refuse <kind> <id> <probe>: report why a probe that is neither 0 nor 1 stops
# this row.
refuse() {
	case $3 in
		3) err "refusing $1 $2: it does not carry the mark of session $session" ;;
		4) err "refusing $1 $2: it still tags $tag_count resources; verify.sh finds them by it" ;;
		*) err "cannot query $1 $2; deletion is unverified" ;;
	esac
}

remove() {
	probe=0
	is_gone "$1" "$2" || probe=$?
	case $probe in
		0) log "$1 $2 is already gone"; return 0 ;;
		1) ;;
		*) refuse "$1" "$2" "$probe"; return 1 ;;
	esac
	attempt=1
	until erase "$1" "$2" >/dev/null 2>&1; do
		# A failed response may follow a completed deletion. Confirm it, and
		# that the resource is still this session's, before the same bounded
		# retry.
		probe=0
		is_gone "$1" "$2" || probe=$?
		case $probe in
			0) log "$1 $2 deleted and confirmed gone"; return 0 ;;
			1) ;;
			*) refuse "$1" "$2" "$probe"; return 1 ;;
		esac
		[ "$attempt" -lt 5 ] || { err "could not delete $1 $2 in 5 attempts"; return 1; }
		log "$1 $2 delete attempt $attempt failed, retrying"
		attempt=$((attempt + 1))
		sleep 10
	done
	poll=1
	while [ "$poll" -le 24 ]; do
		probe=0
		is_gone "$1" "$2" || probe=$?
		case $probe in
			0) log "$1 $2 deleted and confirmed gone"; return 0 ;;
			1) ;;
			*) refuse "$1" "$2" "$probe"; return 1 ;;
		esac
		poll=$((poll + 1))
		sleep 5
	done
	err "$1 $2 still exists two minutes after deletion"
	return 1
}

# A pending row whose record ID never reached the receipt: find the record by
# exact name and address. Exactly one match is deleted; more stop the cleanup.
recover_pending() {
	pending=$(awk -F '\t' '$1 == "dns-pending" { print $2 "/" $3 }' "$state") || {
		err "cannot read the state file: $state"
		exit 1
	}
	for row in $pending; do
		pending_name=${row%/*}
		pending_address=${row#*/}
		pending_ids=$(cloudflare_records "$zone" "$pending_name" "$pending_address") || {
			err "cannot query dns $pending_name -> $pending_address"
			preserve_hosts
		}
		case $pending_ids in
			'') log "dns $pending_name -> $pending_address is already gone" ;;
			*[!0-9a-f]*)
				err "dns $pending_name -> $pending_address matches more than one record"
				preserve_hosts
				;;
			*) remove dns "$pending_ids" || preserve_hosts ;;
		esac
	done
}

for kind in dns droplet image ssh-key tag; do
	ids=$(awk -v kind="$kind" -F '\t' '$1 == kind { print $2 }' "$state") || {
		err "cannot read the state file: $state"
		exit 1
	}
	for id in $ids; do
		if ! remove "$kind" "$id"; then
			failed=1
			[ "$kind" != dns ] || preserve_hosts
		fi
	done
	[ "$kind" != dns ] || recover_pending
done
[ "$failed" -eq 0 ] || {
	err "cleanup did NOT complete; keep $state and retry after resolving the failure"
	exit 1
}
log 'every recorded resource is gone'
log 'run verify.sh for an independent account check'
