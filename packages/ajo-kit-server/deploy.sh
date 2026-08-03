#!/bin/sh
# Deploy v0. Put one App on one host, and prove it answers.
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

# Not a default and deliberately not an argument. The host's nginx proxies to
# this exact port from two vhosts baked into the image -- the plain-HTTP one
# rendered at first boot and the TLS one the renew-cert wrapper writes -- and
# nothing here can reach into either: a deploy on any other port leaves a
# container that answers and an ingress that 503s every request. The wait below
# cannot catch it either, because it probes the port it just published rather
# than the port nginx asks for. The image is the authority; test/deploy.test.sh
# fails if the two ever stop agreeing.
APP_PORT=8080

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
# A fifth argument used to choose the port. Refusing free arguments is still
# the point -- accepting and ignoring one leaves a caller believing it took
# effect -- so exactly one literal is admitted: --ops, which bind-mounts the
# host's typed operations FIFO into the App. The mount IS the capability: an
# App deployed without it has no path to the agent at all, and no flag here
# can ever widen what the agent accepts on the other side.
ops=
if [ "$#" -ge 5 ]; then
	[ "$5" = '--ops' ] ||
		die "the only fifth argument is --ops -- the App's port is fixed at $APP_PORT"
	[ "$#" -eq 5 ] ||
		die 'deploy.sh takes at most five arguments'
	ops=yes
fi
[ -f "$archive" ] && [ ! -L "$archive" ] ||
	die "OCI archive is unavailable: $archive"
[ -f "$key" ] && [ ! -L "$key" ] ||
	die "SSH key is unavailable: $key"

remote() {
	ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=15 "$target" "$1"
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

# Refuse to replace. Taking a running App down and putting another up is a
# different operation with a different blast radius, and v0 does not pretend to
# do it safely: it would need a health gate and a way back.
if remote "podman container exists '$app'" 2>/dev/null; then
	die "an App named $app is already on this host -- remove it deliberately first"
fi

log 'copying the archive'
scp -i "$key" -o BatchMode=yes -o ConnectTimeout=15 \
	"$archive" "$target:/tmp/$app.oci" >/dev/null ||
	die 'cannot copy the OCI archive'

deployed=
# Invoked by the traps below, not by name.
# shellcheck disable=SC2329
cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	remote "rm -f '/tmp/$app.oci'" >/dev/null 2>&1
	# A container that came up but never answered is worse than none: it holds
	# the name and the port while serving nothing.
	if [ "$cleanup_status" -ne 0 ] && [ -n "$deployed" ]; then
		err "deploy failed -- removing $app"
		remote "podman rm -f '$app'" >/dev/null 2>&1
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

ops_mount=
[ -z "$ops" ] ||
	ops_mount="--mount type=bind,src=/var/lib/ajo-ops/requests,dst=/ajo/ops/requests --mount type=bind,src=/var/lib/ajo-logs,dst=/ajo/logs,ro=true "

# k8s-file at a pinned path: the log outlives the container (a crashed App
# still has a post-mortem), `podman logs` keeps working, and the admin can
# follow the file through its read-only mount. max-size is the whole
# retention story -- podman truncates the ONE file in place when it fills;
# there is no rotation into numbered siblings to pretend otherwise.
log "running $image"
remote "podman run -d --name '$app' \
	$ops_mount--mount type=bind,src=/var/lib/ajo-state,dst=/ajo/state,ro=true \
	--mount type=bind,src=/var/lib/ajo-data/$app,dst=/ajo/data \
	--log-driver k8s-file \
	--log-opt path=/var/lib/ajo-logs/$app/ctr.log \
	--log-opt max-size=4mb \
	--cap-drop=ALL --security-opt=no-new-privileges \
	--read-only --tmpfs /tmp:size=8m \
	-p 127.0.0.1:$APP_PORT:$APP_PORT \
	'$image'" >/dev/null ||
	die 'cannot start the App'
deployed=yes

# The deploy is not done when the container is up. It is done when the App
# answers, and nothing else is evidence of that.
log 'waiting for it to answer'
attempt=1
while [ "$attempt" -le 30 ]; do
	if remote "wget -q -O /dev/null -T 5 'http://127.0.0.1:$APP_PORT/'" 2>/dev/null; then
		log "$app answers on 127.0.0.1:$APP_PORT"
		remote "podman ps --filter 'name=$app' --format '  {{.Names}}  {{.Status}}'"
		# A deploy is the one event that changes what runs here, so it also
		# refreshes the host apps projection: the admin screen reflects this
		# deploy now instead of at the next cron minute. Best-effort by
		# design -- the cron rewrite is the reliability net, so a failed
		# refresh warns and never fails a deploy that already answered.
		remote '/usr/local/libexec/ajo/apps-projection' 2>/dev/null ||
			warn 'could not refresh the apps projection; the next cron minute will'
		# The load changed what images exist, so the same courtesy: the Deploy
		# tab reflects this version now instead of at the next cron minute.
		remote '/usr/local/libexec/ajo/images-projection' 2>/dev/null ||
			warn 'could not refresh the images projection; the next cron minute will'
		exit 0
	fi
	attempt=$((attempt + 1))
	sleep 2
done

remote "podman logs '$app' 2>&1 | tail -10" || true
die "$app never answered on 127.0.0.1:$APP_PORT"
