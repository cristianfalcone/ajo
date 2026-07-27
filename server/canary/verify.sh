#!/bin/sh
# Read-only. Proves a canary left nothing behind, and that it took nothing away.
#
#   sh verify.sh <mark> [protected-file]
#
# This is a SEPARATE pass from cleanup.sh on purpose: a delete that silently did
# nothing is indistinguishable from a delete that worked, unless something looks
# afterwards.
#
# The assertion that matters is "zero rows matching the mark", not "my ID is
# gone". A panel upload has no idempotency key and DigitalOcean does not force
# unique image names, so a retry of an upload that looked stuck leaves two rows.
# Your ID disappearing while the other one keeps billing is what this catches.
#
# The protected file is the other half, and it is why this script takes the live
# account's identifiers as an argument instead of carrying them: a canary that
# deleted a production Droplet would also report a beautifully clean account.
# Its rows are `kind<TAB>id` and every one of them must still exist. Keep that
# file with the account snapshots, not here.
set -u

mark=${1:?usage: verify.sh <mark> [protected-file]}
protected=${2:-}
found=0

log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; found=1; }

case $mark in
	'' | *[!a-zA-Z0-9._-]*)
		err "refusing an unsafe mark: $mark"
		exit 1
		;;
esac

check() {
	label=$1
	shift
	if ! out=$("$@" 2>&1); then
		err "cannot list $label"
		return
	fi
	printf '[ajo] %s:\n%s\n' "$label" "${out:-  (empty)}"
	if printf '%s' "$out" | grep -q -- "$mark"; then
		err "SURVIVED in $label"
	fi
}

check droplets   doctl compute droplet list       --format ID,Name,Status --no-header
check images     doctl compute image list-user    --format ID,Name,Status --no-header
check snapshots  doctl compute snapshot list      --format ID,Name --no-header
check volumes    doctl compute volume list        --format ID,Name --no-header
check reserved   doctl compute reserved-ip list   --format IP,DropletID --no-header
check firewalls  doctl compute firewall list      --format ID,Name --no-header
check balancers  doctl compute load-balancer list --format ID,Name --no-header
check sshkeys    doctl compute ssh-key list       --format ID,Name --no-header
check tags       doctl compute tag list           --format Name,DropletCount --no-header

if [ -n "$protected" ]; then
	if [ ! -f "$protected" ] || [ -L "$protected" ]; then
		err "protected inventory is unavailable: $protected"
		exit 1
	fi
	printf '[ajo] everything below had to survive the canary:\n'
	# The `|| [ -n "$protected_kind" ]` is not decoration: without it a last row
	# written with no trailing newline is read into the variables and then
	# silently dropped. What gets dropped here is a production resource, and the
	# canary that destroyed it is reported as clean.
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
				# An unassigned reserved IP starts billing, so losing the
				# assignment costs money even though the address survives.
				if doctl compute reserved-ip list --format IP,DropletID --no-header 2>/dev/null |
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
