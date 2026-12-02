#!/bin/sh
# sh verify.sh <receipt> [protected-file]
# Read-only, independent of cleanup.sh: nothing of the receipt's session survives,
# and every protected resource still exists.
# Survivors are found by session, not by recorded ID: Droplets by the session tag
# and mark, other resources by the mark, DNS by every name the receipt declared.
# Protected rows are `kind<TAB>id`; the file stays in private operator state.
set -u

receipt=${1:?usage: verify.sh <receipt> [protected-file]}
protected=${2:-}
found=0

log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; found=1; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
# shellcheck source=cloudflare.sh
. "$here/cloudflare.sh"

[ -f "$receipt" ] && [ ! -L "$receipt" ] || {
	err "receipt is unavailable: $receipt"
	exit 1
}
session=$(awk -F '\t' '
	/^#/ || /^$/ || $1 == "known-host" { next }
	{ if ($1 == "session" && NF == 2) print $2; exit }
' "$receipt") || { err "cannot read the receipt: $receipt"; exit 1; }
printf '%s\n' "$session" | grep -Eqx '[A-Za-z0-9][A-Za-z0-9._-]*-[0-9]+' || {
	err "the receipt does not start with a session row: $receipt"
	exit 1
}
mark=${session%-*}

# check <label> <needle> <command...>: any listed row containing the needle
# survived; an empty needle makes every row a survivor.
check() {
	label=$1
	needle=$2
	shift 2
	if ! out=$("$@" 2>&1); then
		err "cannot list $label"
		return
	fi
	printf '[ajo] %s:\n%s\n' "$label" "${out:-  (empty)}"
	if printf '%s' "$out" | grep -Fq -- "$needle"; then
		err "SURVIVED in $label"
	fi
}

check droplets  '' doctl compute droplet list --tag-name "$session" --format ID,Name,Status --no-header
check 'named droplets' "$mark" doctl compute droplet list --format ID,Name,Status --no-header
check images    "$mark" doctl compute image list-user    --format ID,Name,Status --no-header
check snapshots "$mark" doctl compute snapshot list      --format ID,Name --no-header
check volumes   "$mark" doctl compute volume list        --format ID,Name --no-header
check reserved  "$mark" doctl compute reserved-ip list   --format IP,DropletID --no-header
check firewalls "$mark" doctl compute firewall list      --format ID,Name --no-header
check balancers "$mark" doctl compute load-balancer list --format ID,Name --no-header
check sshkeys   "$mark" doctl compute ssh-key list       --format ID,Name --no-header
check tags      "$mark" doctl compute tag list           --format Name,DropletCount --no-header

names=$(awk -F '\t' '$1 == "dns-pending" { print $2 }' "$receipt") || {
	err "cannot read the receipt: $receipt"
	exit 1
}
if [ -n "$names" ]; then
	if zone=$(cloudflare_zone); then
		for name in $names; do
			case $name in
				*[!a-z0-9.-]*) err "refusing a malformed DNS name: $name"; continue ;;
			esac
			if ! records=$(cloudflare_records "$zone" "$name"); then
				err "cannot list DNS records named $name"
			elif [ -n "$records" ]; then
				printf '[ajo] dns %s:\n%s\n' "$name" "$records"
				err "SURVIVED in dns: $name"
			fi
		done
	else
		err 'cannot query the ajo.dev zone'
	fi
fi

if [ -n "$protected" ]; then
	if [ ! -f "$protected" ] || [ -L "$protected" ]; then
		err "protected inventory is unavailable: $protected"
		exit 1
	fi
	printf '[ajo] everything below had to survive the canary:\n'
	# A last row without a trailing newline is still checked.
	while IFS='	' read -r protected_kind protected_id ||
		[ -n "$protected_kind" ]
	do
		[ -n "$protected_kind" ] || continue
		case $protected_kind in
			'#'*) continue ;;
		esac
		case $protected_kind in
			droplet)
				if doctl compute droplet get "$protected_id" \
					--format ID,Name,Status --no-header >/dev/null 2>&1
				then
					log "droplet $protected_id intact"
				else
					err "PROTECTED DROPLET $protected_id IS GONE"
				fi
				;;
			reserved-ip)
				# An unassigned reserved IP bills, so its assignment must survive too.
				if ! reserved=$(doctl compute reserved-ip list --format IP,DropletID --no-header 2>/dev/null); then
					err "cannot list reserved IPs to check $protected_id"
				elif printf '%s\n' "$reserved" |
					awk -v ip="$protected_id" '$1 == ip && $2 != "" { found = 1 }
						END { exit found ? 0 : 1 }'
				then
					log "reserved ip $protected_id intact and still assigned"
				else
					err "PROTECTED RESERVED IP $protected_id IS GONE OR UNASSIGNED"
				fi
				;;
			ssh-key)
				if doctl compute ssh-key get "$protected_id" >/dev/null 2>&1; then
					log "ssh key $protected_id intact"
				else
					err "PROTECTED SSH KEY $protected_id IS GONE"
				fi
				;;
			*)
				err "unknown protected kind: $protected_kind"
				;;
		esac
	done < "$protected"
fi

[ "$found" -eq 0 ] || {
	err 'the account is NOT clean'
	exit 1
}
log 'account verified clean, and everything protected is intact'
