#!/bin/sh
# port claim <app>: prints the App's loopback port, claiming the lowest free
# one in 8080..8099 on first ask. 8080 is the base: the first claim (the admin,
# in practice) lands on the port the host's own baked vhost proxies to.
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
	port=$(printf '%s\n' "$rows" | awk -F '\t' '
		{ taken[$3] = 1 }
		END { for (port = 8080; port <= 8099; port++) if (!(port in taken)) { print port; exit } }
	')
	[ -n "$port" ] || fail 'the port range is exhausted'
	publish "$state_path" ajo.ports.state/v1 ready '' "${rows:+$rows
}port	$app	$port"
fi
printf '%s\n' "$port"
