#!/bin/sh
# Transfer an OCI archive to the host's deployment supervisor.
# Usage: deploy.sh <archive> <ssh-key> <user@host> <unit> [--ops], where the
# unit is <app> or <environment>.<app>; the host checks its grammar.
# SSH configuration owns ports, jump hosts and trusted host identities.
set -u
export LC_ALL=C

log() { printf '[ajo] %s\n' "$*"; }
err() { printf '[ajo] [error] %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }

[ "$#" -eq 4 ] || { [ "$#" -eq 5 ] && [ "$5" = --ops ]; } ||
	die 'usage: deploy.sh <oci-archive> <ssh-key> <user@host> <unit> [--ops]'
archive=$1
key=$2
target=$3
unit=$4
ops=${5-}
# The unit is quoted into the remote command.
case $unit in
	'' | -* | *[!a-z0-9.-]*) die "unit must be lowercase letters, digits, dots and dashes: $unit" ;;
esac
# A leading dash would reach ssh and scp as an option.
case $target in -*) die "SSH target must be user@host: $target" ;; esac
[ -f "$archive" ] && [ ! -L "$archive" ] || die "OCI archive is unavailable: $archive"
[ -f "$key" ] && [ ! -L "$key" ] || die "SSH key is unavailable: $key"
# Prefix relative paths so scp cannot treat a local name as an option or host.
case $archive in /*) ;; *) archive=./$archive ;; esac

# Never accept host keys here; ssh reports its own trust and key errors.
remote() {
	ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=15 "$target" "$1"
}

log "target $target"
remote 'doas /usr/local/libexec/ajo/app-boundary floor deploy' >/dev/null ||
	die "$target refused the deploy: SSH failed or the storage reserve is too low"

# The pipeline status is tr's, so the length check keeps a failed od from
# naming a predictable transfer path.
id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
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
log "deploying $unit"
remote "/usr/local/libexec/ajo/app-deploy ssh '$id' '$unit'${ops:+ --ops}"
exit $?
