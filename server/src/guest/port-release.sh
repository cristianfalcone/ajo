#!/bin/sh
# port-release <name>: removes a PREVIEW's claim from the registry. The
# separate, explicit decision port-claim's header promised: a name keeps its
# port for life -- except a preview, whose claim lives exactly as long as
# its name. Production and undotted names are refused; staging is refused;
# the registry republishes whole under the same lock port-claim takes.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/ports
state_path=$state_dir/ports.tsv
lock_path=$state_dir/.lock

app=${1:?usage: port-release <preview-name>}
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'port-release: invalid name\n' >&2
		exit 1
		;;
esac
case $app in
	*.*) ;;
	*)
		printf 'port-release: only a preview releases its claim\n' >&2
		exit 1
		;;
esac
case $app in
	staging.*)
		printf 'port-release: staging keeps its port for life\n' >&2
		exit 1
		;;
esac
[ -d "$state_dir" ] || exit 1
[ -f "$state_path" ] || exit 0

exec 9> "$lock_path"
flock 9

rows=$(awk -F '\t' -v app="$app" \
	'$1 == "port" && $2 != app' "$state_path")

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

registry_temp=$(mktemp "$state_dir/.ajo.ports.XXXXXX")
{
	printf 'schema\tajo.ports.state/v1\n'
	printf 'generated\t%s\n' "$generated"
	printf 'result\tready\n'
	printf 'reason\t\n'
	[ -z "$rows" ] || printf '%s\n' "$rows"
} > "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
chmod 0644 "$registry_temp" || {
	rm -f -- "$registry_temp"
	exit 1
}
mv -f -- "$registry_temp" "$state_path"
