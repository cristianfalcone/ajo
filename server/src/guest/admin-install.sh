#!/bin/sh
# Deploys the admin the image ships when no admin container exists. local.d
# runs this last, once podman's runroot is cleared and the recorded Apps are
# resumed; an OpenRC service ordered after local starts before local.d has
# run. The archive takes the operator's SSH path with the operations
# capability. app-deploy recovers an install a lost boot interrupted, and the
# next boot installs again. local.d discards output unless rc_verbose is set,
# so it goes to the console, beside first boot's result line.
set -eu
cd /
exec > /dev/console 2>&1
exec su -s /bin/ash ajo-ops <<'INSTALL'
set -eu
umask 077
fail() { printf '[ajo] [error] admin-install: %s\n' "$1" >&2; exit 1; }
# First boot publishes the name it served and whether the host is ready.
host=$(awk -F '\t' '$1 == "result" { result = $2 } $1 == "hostname" { name = $2 }
	END { if (result == "ready") print name }' /var/lib/ajo-state/host.tsv) || host=
[ -n "$host" ] || fail 'the host is not ready'
exec 9> /var/lib/ajo-ops/deploy/lock
flock 9 || fail 'cannot lock deployment state'
exists=0
podman container exists admin 9>&- || exists=$?
case $exists in
	0) ;;
	1)
		id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
		[ "${#id}" -eq 32 ] || fail 'cannot generate a deployment identity'
		archive=/tmp/ajo-ssh-deploy-$id.oci
		# Created exclusively: a path that already exists belongs to someone else.
		(set -C; : > "$archive") || fail 'cannot stage the admin archive'
		if ! cat /usr/local/share/ajo/admin.oci > "$archive"; then
			rm -f -- "$archive"
			fail 'cannot stage the admin archive'
		fi
		deployed=0
		output=$(/usr/local/libexec/ajo/app-deploy ssh "$id" admin --ops 2>&1) || deployed=$?
		# app-deploy removes the archive, except when it refuses before starting.
		rm -f -- "$archive"
		# A failed candidate's log lines, shown to an operator's SSH session, can
		# carry the owner's claim link, which never reaches the console.
		if [ -n "$output" ]; then
			printf '%s\n' "$output" | awk '!/^app-deploy: (log|cause) /' ||
				fail 'cannot report the admin deployment'
		fi
		[ "$deployed" -eq 0 ] || fail 'the admin deployment failed'
		;;
	*) fail 'container state is unreadable' ;;
esac
printf '[ajo] admin=https://%s\n' "$host"
INSTALL
