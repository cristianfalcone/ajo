#!/bin/sh
# Delete every DigitalOcean resource the canary created, by ID, and confirm it.
#
# This is a STANDALONE script on purpose. A shell trap survives the session
# script failing; it does not survive closing the terminal, `wsl --shutdown`, a
# Windows reboot, or the laptop suspending. So the IDs live on disk and the
# eraser can be run tomorrow from a cold shell:
#
#   sh cleanup.sh /var/tmp/ajo-canary/state.tsv
#
# Idempotent. Safe to run twice.
#
# It deletes by ID, and only IDs that are in the state file. That is the whole
# safety property: a live host cannot be reached by this script because its ID is
# never written there, and there is no path that deletes by name, by tag, or by
# "everything matching". test/canary.test.sh holds it to that.
set -u

state=${1:?usage: cleanup.sh <state-file>}
failed=0

log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; failed=1; }

[ -f "$state" ] && [ ! -L "$state" ] ||
	{ err "state file is unavailable: $state"; exit 1; }

# A 204 is not absence. Droplet destroy is asynchronous, and a custom image
# passes through status "deleted" before it stops being returned at all.
is_gone() {
	case $1 in
		droplet)
			doctl compute droplet get "$2" -o json >/dev/null 2>&1 || return 0
			return 1
			;;
		image)
			gone_out=$(doctl compute image get "$2" -o json 2>/dev/null) || return 0
			printf '%s' "$gone_out" | grep -q '"status" *: *"deleted"'
			;;
		ssh-key)
			doctl compute ssh-key get "$2" -o json >/dev/null 2>&1 || return 0
			return 1
			;;
		tag)
			doctl compute tag get "$2" -o json >/dev/null 2>&1 || return 0
			return 1
			;;
		*) return 1 ;;
	esac
}

erase() {
	case $1 in
		droplet) doctl compute droplet delete -f "$2" ;;
		image)   doctl compute image delete -f "$2" ;;
		ssh-key) doctl compute ssh-key delete -f "$2" ;;
		tag)     doctl compute tag delete -f "$2" ;;
		*) return 1 ;;
	esac
}

remove() {
	if is_gone "$1" "$2"; then
		log "$1 $2 is already gone"
		return 0
	fi
	attempt=1
	while [ "$attempt" -le 5 ]; do
		if erase "$1" "$2" >/dev/null 2>&1; then
			break
		fi
		log "$1 $2 delete attempt $attempt failed, retrying"
		attempt=$((attempt + 1))
		sleep 10
	done
	if [ "$attempt" -gt 5 ]; then
		err "could not delete $1 $2 in 5 attempts"
		return 1
	fi
	poll=1
	while [ "$poll" -le 24 ]; do
		if is_gone "$1" "$2"; then
			log "$1 $2 deleted and confirmed gone"
			return 0
		fi
		poll=$((poll + 1))
		sleep 5
	done
	err "$1 $2 still exists two minutes after deletion"
	return 1
}

# Dependency order: the Droplet holds the image, the tag holds everything.
# One failure must not stop the rest -- a script that aborts on the first error
# leaves more behind than one that keeps going and reports.
for kind in droplet image ssh-key tag; do
	ids=$(awk -v k="$kind" -F'\t' '$1 == k { print $2 }' "$state") || {
		err "cannot read the state file: $state"
		continue
	}
	for id in $ids; do
		remove "$kind" "$id" || failed=1
	done
done

if [ "$failed" -ne 0 ]; then
	err "cleanup did NOT complete -- state file kept at $state"
	err "fix the cause and run: sh cleanup.sh $state"
	exit 1
fi

log 'every recorded resource is gone'
log "now run verify.sh -- deleting and proving deleted are different things"
