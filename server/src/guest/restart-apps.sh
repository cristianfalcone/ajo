#!/bin/sh
# The operator holds the same deployment lock from recovery through resume.
set -eu
cd /
exec su -s /bin/ash ajo-ops <<'RESUME'
set -eu
umask 077
. /usr/local/libexec/ajo/lib.sh
. /usr/local/libexec/ajo/app-env
if ! env_open; then
	printf '[ajo] [error] restart-apps: private configuration is unavailable\n' >&2
	exit 1
fi
exec 9> /var/lib/ajo-ops/deploy/lock
flock 9
/usr/local/libexec/ajo/app-deploy recover
restart_apps=$(podman ps -a --filter restart-policy=always --format '{{.Names}}' 9>&-)
for restart_app in $restart_apps; do
	app_name "$restart_app" || exit 1
	if ! /usr/local/libexec/ajo/app-launch --resume "$restart_app" 9>&- >/dev/null; then
		printf '[ajo] [error] restart-apps: cannot resume %s inside its boundary\n' "$restart_app" >&2
		exit 1
	fi
	case $restart_app in
		*.* | admin | host | ops | backup | bkp) ;;
		*)
			if ! env_project "$restart_app"; then
				printf '[ajo] [error] restart-apps: cannot project private configuration for %s\n' "$restart_app" >&2
				exit 1
			fi
			;;
	esac
done
RESUME
