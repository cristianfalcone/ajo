#!/bin/sh
# Deploy v1. Put one App on one host, prove it answers -- and replace one
# that already runs, with a way back: every arriving version is retagged
# localhost/<app>:v<epoch> so versions accumulate WITH NAMES, the running
# version's image id is recorded before anything stops, and a new version
# that never answers is removed and the recorded one started again. Success
# prunes to the newest few tags; the disk is 10 GB and it is the budget.
#
#   sh deploy.sh <oci-archive> <ssh-key> <user@host> <app-name>
#
# <user@host> goes to ssh untouched, so anything ~/.ssh/config knows how to reach
# is a valid target -- a non-default port, a jump host, an alias. There is no
# --port flag on purpose: reimplementing ssh's own configuration inside a deploy
# script is how the two end up disagreeing.
#
# There is no control plane, no registry and no App registry. This is the whole
# deploy story, and it is deliberately a script the Owner runs by hand rather
# than a service: a reconciler that nobody has needed yet is a reconciler nobody
# has debugged.
#
# The image is sideloaded with `podman load`, so the host trusts no remote
# repository. It publishes on loopback only -- a bare `-p` binds every interface,
# which on a real Droplet is the open internet with no ingress in front of it.
# nginx reaches it over loopback; anyone else needs an SSH tunnel.
set -u

# The port of the HOST's own name: the two vhosts baked into the image -- the
# plain-HTTP one rendered at first boot and the TLS one the renew-cert wrapper
# writes -- proxy to exactly this port, so whichever App claims it (the admin,
# in practice, as the first deploy) is the one the host's name serves. Every
# App's actual port comes from the host's port registry (port-claim), one
# authority for deploy, the launcher and the agent alike. The image is the
# authority on this number; tests/deploy.test.sh fails if the two ever stop
# agreeing.
APP_PORT=8080

# How many named versions stay behind after a successful deploy. The disk is
# 10 GB and a version is ~170 MB: the number IS the budget, not a preference.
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
# After the four positionals, two flags. Refusing free arguments is still
# the point -- accepting and ignoring one leaves a caller believing it took
# effect -- so exactly two are admitted. `--ops` bind-mounts the host's
# typed operations FIFO into the App: the mount IS the capability, and no
# flag here can widen what the agent accepts. `--env <label>` deploys an
# ENVIRONMENT of the App: the unit becomes `<label>.<app>`, and every claim,
# hostname, leaf and tag derives from that one name -- the developer never
# computes a hostname, and this composition is where that promise is kept.
# The two never combine: the typed channel is the admin's
# capability, and the admin has no environments.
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

# One launcher for both directions of travel: the new version on the way up,
# the recorded one on the way back. Same flags to the letter -- a restore
# that ran with different hardening would not be a restore. Defined this
# early because the cleanup trap may need it while dying.
#
# The flags themselves live on the HOST, in the image's app-launch: the
# moment the ops agent's activate verb became a second launcher of App
# containers, the run line moved into the image next to the vhost that
# names the port -- two tools each holding half a copy of the hardening
# would drift into two security postures for the same App. What this
# script keeps is the health gate and the way back; what the App runs
# WITH is the image's word. tests/deploy.test.sh holds the two together.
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

# Reachability and capability are different failures and must read differently.
# Conflating them sends whoever is on the other end to debug podman on a host
# they never reached.
#
# Host key checking is deliberately left alone: a deploy tool that accepts
# whatever key answers is a MITM waiting for an opportunity. Trusting the host is
# the caller's job, once, before deploying to it.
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

# The App's port, claimed before anything else exists to clean up: the first
# ask claims the lowest free port in the closed range, every later ask
# returns the same number -- a name keeps its port for life. The launcher
# reads the same registry, so this value is for health checks and the vhost,
# never something to pass around.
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

# Replace is legal since v1, and it is not pretended safe -- it is made
# safe: v0's refusal ("remove it deliberately first") retired the day
# versions gained names to go back to. What the running App uses is
# recorded BEFORE anything stops, and the id as well as the name: a load
# can steal a moving tag out from under its image, so the way back is the
# id, which nothing can take.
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
loaded=$(remote "podman load --input '/tmp/$app.oci' 2>&1 | tail -1") ||
	die 'cannot load the OCI archive'
log "  $loaded"
image=${loaded##*: }
[ -n "$image" ] || die 'cannot determine the loaded image reference'

# The arriving version gets its own name, now and forever: v<epoch> under
# the App's repository. The build tag it arrived wearing is a moving name
# (the next load would steal it), so it is retired immediately -- with two
# names on the image, rmi only unties the moving one. Versions accumulating
# under real names is what makes the way back possible at all.
version=v$(date -u +%s)
case $version in
	v[1-9][0-9]*) ;;
	*) die 'cannot mint a version tag' ;;
esac
remote "podman tag '$image' 'localhost/$app:$version' && podman rmi '$image'" >/dev/null ||
	die 'cannot version the loaded image'
log "this deploy is localhost/$app:$version"

# The App's own directory, made to belong to the uid the App actually writes
# as. That uid is not 1000: rootless podman maps container uid 1000 into the
# operator's subuid range, so a chown to 1000 on the host produces a directory
# the App cannot open. `podman unshare` enters the same user namespace the
# containers use, where 1000 means the App -- so the number is never spelled
# here and stays correct if the range ever changes.
#
# Group stays the operator's, mode 0750: ajo-ops can walk in to carry a backup
# out without doas, and cannot write or delete the live database. What
# --userns=keep-id would do instead -- map the App onto uid 1000, which is
# ajo-ops, which holds passwordless doas to root -- is the opposite of the point.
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
	# A deploy is the one event that changes what runs here, so it also
	# refreshes the host projections: the admin screen reflects this deploy
	# now instead of at the next cron minute. Best-effort by design -- the
	# cron rewrite is the reliability net, so a failed refresh warns and
	# never fails a deploy that already answered.
	remote '/usr/local/libexec/ajo/apps-projection' 2>/dev/null ||
		warn 'could not refresh the apps projection; the next cron minute will'
	remote '/usr/local/libexec/ajo/images-projection' 2>/dev/null ||
		warn 'could not refresh the images projection; the next cron minute will'
	exit 0
fi

remote "podman logs '$app' 2>&1 | tail -10" || true

# The way back. The new version held the name and answered nothing; it is
# removed, and the image id recorded before anything stopped is started
# under the exact same flags. The deploy still FAILS -- a rollback that
# reported success would teach the caller their version shipped.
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
