#!/bin/sh
# Deploys the admin the image ships while the host has never had one. local.d
# runs this last, once podman's runroot is cleared and the recorded Apps are
# resumed; an OpenRC service ordered after local starts before local.d has
# run. The archive takes the operator's SSH path with the operations
# capability. Recovery runs first, so a rollback it completes restores the
# previous admin rather than making room for this one. An install a lost boot
# interrupted records nothing, and the next boot installs again; once an admin
# existed, a missing one is the operator's to redeploy, never the older one the
# image ships. The record names the image ID of the admin this install
# deployed, which kit host update takes as the image's release; an admin that
# already existed is recorded without one, as its release is unknown.
# local.d discards output unless rc_verbose is set, so it goes to the console,
# beside first boot's result line.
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
/usr/local/libexec/ajo/app-deploy recover > /dev/null || fail 'cannot recover interrupted deployments'
installed=/var/lib/ajo-ops/deploy/admin-installed
shipped=
exists=0
podman container exists admin 9>&- || exists=$?
case $exists in
	0) ;;
	1)
		if [ -e "$installed" ] || [ -L "$installed" ]; then
			fail 'no admin container; redeploy it over SSH'
		fi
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
		# Under the lock, the admin container runs the image just loaded.
		shipped=$(podman container inspect --format '{{.Image}}' admin 9>&-) ||
			fail 'cannot read the installed admin image'
		shipped=${shipped#sha256:}
		case $shipped in
			*[!0-9a-f]*) fail 'cannot read the installed admin image' ;;
		esac
		[ "${#shipped}" -eq 64 ] || fail 'cannot read the installed admin image'
		;;
	*) fail 'container state is unreadable' ;;
esac
if [ ! -e "$installed" ] && [ ! -L "$installed" ]; then
	{ [ -z "$shipped" ] || printf 'shipped_image\t%s\n' "$shipped"; } > "$installed" &&
		sync -f "$installed" && sync -f "${installed%/*}" ||
		fail 'cannot record the installed admin'
fi
printf '[ajo] admin=https://%s\n' "$host"
INSTALL
