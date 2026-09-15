#!/bin/sh
# Transfer an OCI archive to the host's deployment supervisor.
# Usage: deploy.sh <archive> <ssh-key> <user@host> <app> [--ops | --env <label>].
# SSH configuration owns ports, jump hosts and trusted host identities.
set -u
export LC_ALL=C

log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }

[ "$#" -ge 4 ] || die 'usage: deploy.sh <oci-archive> <ssh-key> <user@host> <app-name> [--ops | --env <label>]'
archive=$1
key=$2
target=$3
app=$4
case $app in
	'' | *[!a-z0-9-]* | -* | *-) die "app name must be lowercase letters, digits and dashes: $app" ;;
esac
[ "${#app}" -le 32 ] || die 'app name must contain at most 32 characters'
case $target in
	'' | *[!A-Za-z0-9_.@-]* | *@*@* | -* | @* | *@ | *@-*) die 'SSH target must be user@host; configure ports and jump hosts in SSH' ;;
	*@*) ;;
	*) die 'SSH target must be user@host; configure ports and jump hosts in SSH' ;;
esac

ops=
environment=
shift 4
while [ "$#" -gt 0 ]; do
	case $1 in
		--ops)
			[ -z "$ops" ] || die '--ops may be passed only once'
			ops=yes
			shift
			;;
		--env)
			[ "$#" -ge 2 ] || die '--env takes a label: --env staging'
			[ -z "$environment" ] || die '--env may be passed only once'
			environment=$2
			case $environment in
				'' | *[!a-z0-9-]* | -* | *-) die "environment label must be lowercase letters, digits and dashes: $environment" ;;
			esac
			[ "${#environment}" -le 32 ] || die 'environment label must contain at most 32 characters'
			shift 2
			;;
		[0-9]*) die "the App's port comes from the host registry, never from here" ;;
		*) die "unknown argument: $1" ;;
	esac
done
if [ -n "$ops" ] && [ -n "$environment" ]; then
	die 'an environment never carries --ops -- the typed channel is the admin capability'
fi
[ -z "$environment" ] || app=$environment.$app
[ -f "$archive" ] && [ ! -L "$archive" ] || die "OCI archive is unavailable: $archive"
[ -f "$key" ] && [ ! -L "$key" ] || die "SSH key is unavailable: $key"
# Prefix relative paths so scp cannot treat a local name as an option or host.
case $archive in /*) ;; *) archive=./$archive ;; esac

remote() {
	ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=15 "$target" "$1"
}

log "target $target"
# Connectivity is distinct from a missing host dependency. Never accept keys here.
if ! ssh_error=$(ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=15 "$target" true 2>&1); then
	err "cannot reach $target"
	[ -z "$ssh_error" ] || printf '[ajo] [error] ssh: %s\n' "$ssh_error" >&2
	case $ssh_error in
		*'Host key verification failed'* | *'REMOTE HOST IDENTIFICATION'*)
			err 'the host key is not trusted here -- verify it and add it to'
			err 'known_hosts yourself; this script will not accept it for you'
			;;
		*'Permission denied'*) err "the key does not open $target" ;;
	esac
	exit 1
fi
# A transport failure is not evidence that a dependency or storage is missing.
check() {
	remote "$1" && return 0
	check_status=$?
	[ "$check_status" -ne 255 ] || die "SSH connection to $target failed during host checks"
	die "$2"
}
check 'command -v podman >/dev/null 2>&1' 'the host is reachable but has no podman'
check 'test -x /usr/local/libexec/ajo/app-deploy' 'the host deployment helper is unavailable'
check 'doas /usr/local/libexec/ajo/app-boundary floor deploy' 'the host storage reserve is too low for a deploy' >/dev/null

random=$(od -An -N16 -tx1 /dev/urandom) || die 'cannot generate a deployment identity'
id=$(printf '%s' "$random" | tr -d ' \n') || die 'cannot format a deployment identity'
case $id in '' | *[!a-f0-9]*) die 'cannot generate a deployment identity' ;; esac
[ "${#id}" -eq 32 ] || die 'cannot generate a deployment identity'
transfer=/tmp/ajo-ssh-deploy-$id.oci

# Install before scp: even a failed transfer can leave a partial archive.
# shellcheck disable=SC2329
cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	remote "rm -f -- '$transfer'" >/dev/null 2>&1 ||
		printf '[ajo] [warning] could not remove temporary archive %s on %s\n' "$transfer" "$target" >&2
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

log 'copying the archive'
scp -i "$key" -o BatchMode=yes -o ConnectTimeout=15 "$archive" "$target:$transfer" >/dev/null || die 'cannot copy the OCI archive'
log "deploying $app"
remote "/usr/local/libexec/ajo/app-deploy ssh '$id' '$app'${ops:+ --ops}"
exit $?
