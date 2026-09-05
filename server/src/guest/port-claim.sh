#!/bin/sh
# port-claim <app>: prints the App's loopback port, claiming the lowest free
# one in the closed range on first ask. A name keeps its port for life —
# stability over density; releasing a port would be a separate, explicit
# decision. 8080 is the base: the first claim (the admin, in practice) lands
# on the port the host's own baked vhost proxies to.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/ports
state_path=$state_dir/ports.tsv
lock_path=$state_dir/.lock
port_base=8080
port_top=8099

app=${1:?usage: port-claim <app>}
# App names have one optional environment label; the port registry enforces the grammar.
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'port-claim: invalid app name\n' >&2
		exit 1
		;;
esac
case ${app#*.} in
	*.*)
		printf 'port-claim: at most one dot -- an environment of an environment is not a name\n' >&2
		exit 1
		;;
esac
[ -d "$state_dir" ] || exit 1

# One writer at a time; readers see only whole files (publish is a rename).
exec 9> "$lock_path"
flock 9

claimed=
[ ! -f "$state_path" ] ||
	claimed=$(awk -F '\t' -v app="$app" \
		'$1 == "port" && $2 == app { print $3 }' "$state_path")
if [ -n "$claimed" ]; then
	printf '%s\n' "$claimed"
	exit 0
fi

port=$port_base
while [ "$port" -le "$port_top" ]; do
	taken=
	[ ! -f "$state_path" ] ||
		taken=$(awk -F '\t' -v p="$port" \
			'$1 == "port" && $3 == p { print 1 }' "$state_path")
	[ -n "$taken" ] || break
	port=$((port + 1))
done
[ "$port" -le "$port_top" ] || {
	printf 'port-claim: the port range is exhausted\n' >&2
	exit 1
}

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

rows=
[ ! -f "$state_path" ] ||
	rows=$(awk -F '\t' '$1 == "port"' "$state_path")

registry_temp=$(mktemp "$state_dir/.ajo.ports.XXXXXX")
{
	printf 'schema\tajo.ports.state/v1\n'
	printf 'generated\t%s\n' "$generated"
	printf 'result\tready\n'
	printf 'reason\t\n'
	[ -z "$rows" ] || printf '%s\n' "$rows"
	printf 'port\t%s\t%s\n' "$app" "$port"
} > "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
chmod 0644 "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
mv -f -- "$registry_temp" "$state_path"

printf '%s\n' "$port"
