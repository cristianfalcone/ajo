#!/bin/sh
# port claim <app>: prints the App's loopback port, claiming the lowest free
# valid one (lib.sh port_valid) on first ask. 8080 belongs to the admin alone:
# the host's own baked vhost proxies the host name to it, so any other App
# claims from 8081 and gets its own vhost at deploy.
# port release <preview>: removes a preview's claim. Every other name keeps its
# port for life (stability over density); a preview's claim lives exactly as
# long as its name. Both republish the registry whole under one lock.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/ports
state_path=$state_dir/ports.tsv

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

fail() {
	printf '[ajo] [error] port: %s\n' "$1" >&2
	exit 1
}

[ "$#" -eq 2 ] || fail 'usage: port claim <app> | port release <preview>'
verb=$1
app=$2
# The only callers pass admitted names: app-deploy claims, preview-sweep
# releases retired previews.
case $verb in
	claim | release) ;;
	*) fail "unknown verb: $verb" ;;
esac
[ -d "$state_dir" ] || exit 1

exec 9> "$state_dir/.lock"
flock 9

rows=
[ ! -f "$state_path" ] || rows=$(awk -F '\t' '$1 == "port"' "$state_path")

if [ "$verb" = release ]; then
	[ -f "$state_path" ] || exit 0
	publish "$state_path" ajo.ports.state/v1 ready '' \
		"$(printf '%s\n' "$rows" | awk -F '\t' -v app="$app" 'NF && $2 != app')"
	exit
fi

port=$(printf '%s\n' "$rows" | awk -F '\t' -v app="$app" '$2 == app { print $3 }')
if [ -z "$port" ]; then
	port=$(printf '%s\n' "$rows" | awk -F '\t' -v app="$app" '
		{ taken[$3] = 1 }
		END {
			if (app == "admin") { if (!(8080 in taken)) print 8080; exit }
			for (port = 8081; (port in taken); port++) ;
			print port
		}
	')
	port_valid "$port" || fail "no port is free for $app"
	publish "$state_path" ajo.ports.state/v1 ready '' "${rows:+$rows
}port	$app	$port"
fi
case $app:$port in
	admin:8080) ;;
	admin:* | *:8080) fail "$app cannot hold port $port" ;;
esac
printf '%s\n' "$port"
