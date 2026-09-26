#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# preview-sweep: the previews' clock. A preview's age is its newest minted
# version tag (v<epoch> -- the moment its last deploy landed); seven days
# past it, the retirement is total. What survives is published as
# `ajo.previews.state/v1`, one row per living preview with its expiry, so
# the admin can mail "expires tomorrow" without this script knowing about
# mail at all. Runs as root from /etc/periodic/daily.
set -u
LC_ALL=C
export LC_ALL
# shellcheck source=domain.sh
. /usr/local/libexec/ajo/domain

# Deploy and retirement must never race over the same data leaf or port claim.
exec 9> /var/lib/ajo-ops/deploy/lock || exit 1
/bin/busybox flock 9 || exit 1
# Keep retirement and its full TLS rebuild together under the ingress lock.
domain_lock || exit 1
/usr/local/libexec/ajo/app-domain reconcile 9>&- || exit 1
for journal in /var/lib/ajo-ops/deploy/journals/*.json; do
	[ -e "$journal" ] || continue
	# A crashed replacement must be reconciled by the operator agent before
	# retirement can delete its rollback data. Parse errors also stop the sweep.
	jq -e '.state != "running"' "$journal" >/dev/null || exit 1
done

ports_path=/var/lib/ajo-state/ports/ports.tsv
state_dir=/var/lib/ajo-state/previews
ttl=604800

host_name=$(/bin/busybox cat /etc/hostname 2>/dev/null) || host_name=

now=$(/bin/busybox date -u +%s)
case $now in
	[1-9][0-9]*) ;;
	*)
		printf '[ajo] [error] preview-sweep: no clock\n' >&2
		exit 1
		;;
esac

operator() {
	/bin/busybox su -s /bin/ash ajo-ops -c "$1" 8>&- 9>&-
}

rows=
sweep_failed=
# A preview whose listing failed has no row to publish, so nothing is: the
# last projection keeps its expiry and goes stale where the admin alerts.
listing_failed=
[ -f "$ports_path" ] || exit 0
for preview_name in $(/bin/busybox awk -F '\t' \
	'$1 == "port" && $2 ~ /\./ && $2 !~ /^staging\./ { print $2 }' \
	"$ports_path"); do
	case $preview_name in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) continue ;;
	esac
	# Only a listing that succeeded can prove a preview expired: a failed one
	# must never retire, since retirement deletes the preview's data.
	tags=$(operator "podman images --format '{{.Tag}}' 'localhost/$preview_name'" 2>/dev/null) || {
		printf '[ajo] [error] preview-sweep: cannot list the images of %s\n' \
			"$preview_name" >&2
		sweep_failed=yes
		listing_failed=yes
		continue
	}
	last=$(printf '%s\n' "$tags" |
		/bin/busybox awk '/^v[1-9][0-9]*$/ { n = substr($0, 2) + 0; if (n > max) max = n } END { print max + 0 }')
	expires=$((last + ttl))
	if [ "$now" -lt "$expires" ] && [ "$last" -gt 0 ]; then
		rows="${rows}preview	$preview_name	$last	$expires
"
		continue
	fi
	# Expired, or nothing minted at all: retire everything the name held.
	printf '[ajo] preview-sweep: retiring %s\n' "$preview_name"
	operator "podman rm -f '$preview_name'" >/dev/null 2>&1 || true
	# Untag, NEVER force: -f cascades into removing every container that
	# shares the underlying image id -- measured in the drill, where one
	# rmi -f took staging and production down with the preview. Without -f
	# a shared id merely loses this preview's tags; a refusal leaves a
	# dangling image the images projection already reports.
	operator "podman images --format '{{.Repository}}:{{.Tag}}' 'localhost/$preview_name' | while IFS= read -r ref; do podman rmi \"\$ref\" >/dev/null 2>&1 || true; done" || true
	/bin/busybox rm -f "/etc/nginx/http.d/30-app-$preview_name.conf"
	[ -z "$host_name" ] || {
		/bin/busybox rm -f "/etc/nginx/ajo-guards/$preview_name.$host_name.conf"
		/bin/busybox rm -f "/etc/ssl/ajo/$preview_name.$host_name.pem" \
			"/etc/ssl/ajo/$preview_name.$host_name.key"
	}
	# renew-cert rebuilds the ACME config and the TLS site from the vhosts
	# that remain, and reloads nginx behind its own validation. Its exit is
	# tolerated: another name's failed renewal is that name's alert, not
	# this retirement's failure.
	/usr/local/libexec/ajo/renew-cert >/dev/null 2>&1 || true
	operator "/usr/local/libexec/ajo/port-release '$preview_name'" || {
		printf '[ajo] [error] preview-sweep: could not release the claim for %s\n' \
			"$preview_name" >&2
		sweep_failed=yes
	}
	/bin/busybox rm -rf "/var/lib/ajo-data/$preview_name" \
		"/var/lib/ajo-logs/$preview_name"
done

if [ -d "$state_dir" ] && [ -z "$listing_failed" ]; then
	sweep_temp=$(/bin/busybox mktemp "$state_dir/.previews.XXXXXX") || exit 1
	# Any failed publication step enters the cleanup arm.
	# shellcheck disable=SC2015
	{
		/bin/busybox printf 'schema\tajo.previews.state/v1\n'
		/bin/busybox printf 'generated\t%s\n' "$now"
		/bin/busybox printf 'result\tready\n'
		/bin/busybox printf 'reason\t\n'
		/bin/busybox printf '%s' "$rows"
	} > "$sweep_temp" &&
		/bin/busybox chmod 0644 "$sweep_temp" &&
		/bin/busybox mv -f "$sweep_temp" "$state_dir/previews.tsv" || {
		/bin/busybox rm -f -- "$sweep_temp"
		printf '[ajo] [warning] preview-sweep: could not publish the projection\n' >&2
	}
fi
[ -z "$sweep_failed" ] || exit 1
exit 0
