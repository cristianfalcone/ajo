#!/bin/sh
# Deploy an OCI archive with HTTP readiness, named versions and rollback.
# Usage: deploy.sh <archive> <ssh-key> <user@host> <app> [--ops | --env <label>].
# SSH configuration owns ports/jump hosts; the host launcher owns containment.
set -u

# Reserved port for the host name. All App ports are assigned by port-claim.
APP_PORT=8080

# Retain the newest named versions after a successful deployment.
RETAIN=3

archive=${1:?usage: deploy.sh <oci-archive> <ssh-key> <user@host> <app-name>}
key=${2:?usage: deploy.sh <oci-archive> <ssh-key> <user@host> <app-name>}
target=${3:?usage: deploy.sh <oci-archive> <ssh-key> <user@host> <app-name>}
app=${4:?usage: deploy.sh <oci-archive> <ssh-key> <user@host> <app-name>}

log() { printf '[ajo] %s\n' "$*"; }
warn() { printf '[ajo] [warning] %s\n' "$*" >&2; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }

case $app in
	'' | *[!a-z0-9-]* | -* | *-)
		die "app name must be lowercase letters, digits and dashes: $app"
		;;
esac
# --ops grants the admin's FIFO capability. --env creates a composed App name.
# They cannot be combined.
ops=
environment=
shift 4
while [ "$#" -gt 0 ]; do
	case $1 in
		--ops)
			ops=yes
			shift
			;;
		--env)
			[ "$#" -ge 2 ] || die '--env takes a label: --env staging'
			environment=$2
			case $environment in
				'' | *[!a-z0-9-]* | -* | *-)
					die "environment label must be lowercase letters, digits and dashes: $environment"
					;;
			esac
			shift 2
			;;
		[0-9]*)
			# The retired fifth argument, still arriving from old habits: a
			# port here would be refusal wearing a quieter face.
			die "the App's port comes from the host registry, never from here"
			;;
		*)
			die "unknown argument: $1"
			;;
	esac
done
if [ -n "$ops" ] && [ -n "$environment" ]; then
	die 'an environment never carries --ops -- the typed channel is the admin capability'
fi
[ -z "$environment" ] || app=$environment.$app
[ -f "$archive" ] && [ ! -L "$archive" ] ||
	die "OCI archive is unavailable: $archive"
[ -f "$key" ] && [ ! -L "$key" ] ||
	die "SSH key is unavailable: $key"

remote() {
	ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=15 "$target" "$1"
}

# Use the host's launcher for both deployment and rollback so containment,
# mounts and environment policy are identical.
launch() {
	remote "/usr/local/libexec/ajo/app-launch '$app' '$1'${ops:+ --ops}" >/dev/null
}

answers() {
	answers_attempt=1
	while [ "$answers_attempt" -le "$1" ]; do
		if remote "wget -q -O /dev/null -T 5 'http://127.0.0.1:$port/'" 2>/dev/null; then
			return 0
		fi
		answers_attempt=$((answers_attempt + 1))
		sleep 2
	done
	return 1
}

log "target $target"

# Check connectivity and identity before mutating the host. SSH keeps its
# configured host-key policy; this tool never accepts a new key.
if ! ssh_error=$(ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=15 \
	"$target" true 2>&1)
then
	err "cannot reach $target"
	[ -z "$ssh_error" ] || printf '[ajo] [error] ssh: %s\n' "$ssh_error" >&2
	case $ssh_error in
		*'Host key verification failed'* | *'REMOTE HOST IDENTIFICATION'*)
			err 'the host key is not trusted here -- verify it and add it to'
			err 'known_hosts yourself; this script will not accept it for you'
			;;
		*'Permission denied'*)
			err "the key does not open $target"
			;;
	esac
	exit 1
fi

remote 'command -v podman >/dev/null 2>&1' ||
	die 'the host is reachable but has no podman'

# Refuse before the port registry, upload or image store changes. The helper
# preserves the host floor plus this deploy's write headroom, then publishes
# the measured decision for the admin.
remote 'doas /usr/local/libexec/ajo/app-boundary floor deploy' >/dev/null ||
	die 'the host storage reserve is too low for a deploy'

# Claim the stable port before upload; it is used for readiness and routing.
port=$(remote "/usr/local/libexec/ajo/port-claim '$app'") ||
	die "cannot claim a port for $app"
# The host port belongs to the host's own name. An environment claiming it
# means this host has no production App yet -- refuse rather than let a
# staging quietly become what the host's name serves.
if [ -n "$environment" ] && [ "$port" = "$APP_PORT" ]; then
	die 'the host port belongs to the host name; deploy the App itself before its environments'
fi
case $port in
	80[8-9][0-9]) ;;
	*) die "the claimed port is not one this deploy trusts: $port" ;;
esac
log "claimed port: 127.0.0.1:$port"

# Record the immutable image id before stopping an existing App. Loading a
# new image may move a tag, so rollback must not rely on that tag.
previous_name=
previous_id=
if remote "podman container exists '$app'" 2>/dev/null; then
	previous=$(remote "podman inspect --format '{{.ImageName}} {{.Image}}' '$app'") ||
		die "an App named $app is here and what it runs cannot be read"
	previous_name=${previous% *}
	previous_id=${previous#* }
	case $previous_name in
		"localhost/$app:"*) ;;
		*) die "an App named $app is here but its image ($previous_name) is not this tool's naming -- not replacing what this tool did not deploy" ;;
	esac
	case $previous_id in
		'' | *[!A-Za-z0-9:]*) die "an App named $app is here but its image id is unreadable" ;;
	esac
	log "replacing $previous_name"
fi

log 'copying the archive'
scp -i "$key" -o BatchMode=yes -o ConnectTimeout=15 \
	"$archive" "$target:/tmp/$app.oci" >/dev/null ||
	die 'cannot copy the OCI archive'

deployed=
restored=
# Invoked by the traps below, not by name.
# shellcheck disable=SC2329
cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	remote "rm -f '/tmp/$app.oci'" >/dev/null 2>&1
	if [ "$cleanup_status" -ne 0 ]; then
		# A container that came up but never answered is worse than none: it
		# holds the name and the port while serving nothing.
		if [ -n "$deployed" ]; then
			err "deploy failed -- removing $app"
			remote "podman rm -f '$app'" >/dev/null 2>&1
		fi
		# A replace that died anywhere past the stop left nothing running.
		# The explicit failure path already restored and reported; this is
		# the net under everything else -- an interrupt, a die between the
		# stop and the wait -- and it is best-effort by nature.
		if [ -n "$previous_id" ] && [ -z "$restored" ]; then
			err 'starting the previous version back (best effort)'
			launch "$previous_id" 2>/dev/null ||
				err "could not start it -- $app may be down"
		fi
	fi
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

log 'loading, no registry involved'
loaded=$(remote "podman load --input '/tmp/$app.oci' 2>&1") ||
	die 'cannot load the OCI archive'
loaded=$(printf '%s\n' "$loaded" | tail -n 1) || die 'cannot read the load result'
log "  $loaded"
image=${loaded##*: }
case $image in
	'' | -* | *[!A-Za-z0-9._/:@-]*) die 'cannot determine the loaded image reference' ;;
esac

# Give the arrival a stable version tag, then remove its mutable build tag.
version=v$(date -u +%s)
case $version in
	v[1-9][0-9]*) ;;
	*) die 'cannot mint a version tag' ;;
esac
remote "podman tag '$image' 'localhost/$app:$version' && podman rmi '$image'" >/dev/null ||
	die 'cannot version the loaded image'
log "this deploy is localhost/$app:$version"

# Set ownership inside Podman's user namespace: container uid 1000 is a
# subordinate host uid. Keep the operator's group and mode 0750 for backup reads.
log 'preparing the data directory'
remote "mkdir -p -m 0750 '/var/lib/ajo-data/$app' && podman unshare chown 1000 '/var/lib/ajo-data/$app'" >/dev/null ||
	die 'cannot prepare the App data directory'

# The log directory. conmon writes the App's k8s-file log 0640, owner-and-
# group only, and no option changes that -- measured on podman 5.8. So the
# directory is made setgid with the App gid FROM INSIDE the user namespace
# (outside it, chmod silently drops setgid for a group the caller is not
# in -- also measured), and every file conmon creates in it inherits a
# group whose read bit the admin's mapped uid actually holds. 2755, not
# 2775: nothing but conmon ever writes here.
log 'preparing the log directory'
remote "mkdir -p '/var/lib/ajo-logs/$app' && podman unshare sh -c \"chgrp 1000 '/var/lib/ajo-logs/$app' && chmod 2755 '/var/lib/ajo-logs/$app'\"" >/dev/null ||
	die 'cannot prepare the App log directory'

# The moment of no overlap: one name, one port, so the old version has to
# leave before the new one can listen. Everything after this line is why
# previous_id was recorded first.
if [ -n "$previous_id" ]; then
	log 'stopping the running version'
	remote "podman rm -f '$app'" >/dev/null ||
		die "cannot stop the running $app -- nothing was replaced"
fi

log "running localhost/$app:$version"
launch "localhost/$app:$version" || die 'cannot start the App'
deployed=yes

# The deploy is not done when the container is up. It is done when the App
# answers, and nothing else is evidence of that.
log 'waiting for it to answer'
if answers 30; then
	log "$app answers on 127.0.0.1:$port"
	remote "podman ps --filter 'name=$app' --format '  {{.Names}}  {{.Status}}'"
	# The App's name goes live the moment the App answers: the host renders
	# <app>.<hostname> from its fixed template onto the claimed port.
	# The App on the HOST's own port needs no block -- the baked vhosts own
	# that name. A failed render warns instead of failing a deploy that
	# already answered: the App is healthy on loopback, and app-vhost can be
	# rerun by hand or by the next deploy.
	if [ "$port" != "$APP_PORT" ]; then
		remote "doas /usr/local/libexec/ajo/app-vhost '$app' $port" ||
			warn "could not render the vhost for $app; rerun app-vhost by hand"
	fi
	# Success is when retention is settled: keep the newest tags, untag the
	# rest. Best-effort -- a failed untag is disk spent, not a failed
	# deploy, and the images projection keeps telling the truth either way.
	prunable=$(remote "podman images --format '{{.Tag}}' 'localhost/$app'" 2>/dev/null |
		grep -E '^v[1-9][0-9]*$' | sed 's/^v//' | sort -rn | sed 's/^/v/' |
		awk -v keep="$RETAIN" 'NR > keep') || prunable=
	for prune_tag in $prunable; do
		remote "podman rmi 'localhost/$app:$prune_tag'" >/dev/null 2>&1 ||
			warn "could not prune localhost/$app:$prune_tag"
	done
	# Refresh projections after readiness. Cron provides a later retry.
	remote '/usr/local/libexec/ajo/apps-projection' 2>/dev/null ||
		warn 'could not refresh the apps projection; the next cron minute will'
	remote '/usr/local/libexec/ajo/images-projection' 2>/dev/null ||
		warn 'could not refresh the images projection; the next cron minute will'
	exit 0
fi

remote "podman logs '$app' 2>&1 | tail -10" || true

# Restore the recorded image after failed readiness; deployment still fails.
if [ -n "$previous_id" ]; then
	err "the new version never answered -- starting the previous one back"
	remote "podman rm -f '$app'" >/dev/null 2>&1
	deployed=
	restored=yes
	if launch "$previous_id" && answers 15; then
		err "the previous version ($previous_name) is back and answering"
		err "the new version remains on the host as localhost/$app:$version, not running"
	else
		err "AND the previous version did not come back -- $app is down, intervene now"
	fi
fi
die "$app never answered on 127.0.0.1:$port"
