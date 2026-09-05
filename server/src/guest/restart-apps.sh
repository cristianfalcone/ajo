#!/bin/sh
set -eu
cd /
restart_apps=$(su -s /bin/ash ajo-ops -c \
	"podman ps -a --filter restart-policy=always --format '{{.Names}}'")
for restart_app in $restart_apps; do
	case $restart_app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) exit 1 ;;
	esac
	if ! su -s /bin/ash ajo-ops -c \
		"exec /usr/local/libexec/ajo/app-resume '$restart_app'" >/dev/null
	then
		printf '[ajo] [error] restart-apps: cannot resume %s inside its boundary\n' \
			"$restart_app" >&2
		exit 1
	fi
done
