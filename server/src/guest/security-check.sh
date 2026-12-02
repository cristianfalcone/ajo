#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# Compare every installed package against the Alpine Security Database and
# publish what is known: one row per (origin, fixed version, advisory) whose
# fix this host does not carry yet. The verdict engine is apk's own version
# comparison -- reimplementing it in awk is how a checker quietly stops
# checking.
#
#   security-check
#
# Runs daily from /etc/periodic/daily as root. The secdb fetch rides GNU
# wget against the baked CA bundle: an unverified security feed would be
# an oxymoron.
set -u

state_path=/var/lib/ajo-state/security/security.tsv
installed_db=/lib/apk/db/installed

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

work=
# Invoked by the exit trap.
# shellcheck disable=SC2329
cleanup() {
	[ -z "$work" ] || /bin/busybox rm -rf -- "$work"
}
trap cleanup EXIT

project() {
	publish "$state_path" ajo.security.state/v1 "$@" && return 0
	printf '[ajo] [warning] security-check: cannot publish the projection\n' >&2
	return 1
}

fail_closed() {
	printf '[ajo] [error] security-check: %s\n' "$2" >&2
	project degraded "$1" || true
	exit 1
}

# An APK version: <base>-r<revision>, the base starting alphanumeric and made
# of alphanumerics, dots, underscores and hyphens. The secdb is unsigned input;
# a fixed version reaches the published projection, and from it one argv
# element of the update transaction, only in this shape.
valid_version() {
	case $1 in
		'' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) return 1 ;;
	esac
	version_base=${1%-r*}
	version_revision=${1##*-r}
	[ "$version_base" != "$1" ] || return 1
	case $version_base in
		'' | *[._-]) return 1 ;;
	esac
	case $version_revision in
		'' | *[!0-9]*) return 1 ;;
	esac
}

release=$(/bin/busybox cat /etc/alpine-release 2>/dev/null) || release=
case $release in
	[0-9]*.[0-9]*.[0-9]*) secdb_branch=v${release%.*} ;;
	*) fail_closed release_unknown "cannot derive a secdb branch from '$release'" ;;
esac

work=$(/bin/busybox mktemp -d /tmp/ajo-security.XXXXXX) ||
	fail_closed workspace_unavailable 'cannot create a workspace'

# Verified TLS, hard timeout, both feeds -- a missing half would silently
# blind the check to every package the other half covers.
for secdb_feed in main community; do
	/usr/bin/wget -q -T 30 -t 2 -O "$work/$secdb_feed.json" \
		"https://secdb.alpinelinux.org/$secdb_branch/$secdb_feed.json" ||
		fail_closed source_unreachable "cannot fetch $secdb_feed.json for $secdb_branch"
	[ -s "$work/$secdb_feed.json" ] ||
		fail_closed source_unreachable "$secdb_feed.json arrived empty"
done

# What this host runs, keyed by ORIGIN: secfixes are recorded against the
# source package, and a subpackage inherits its origin's fate.
installed_packages "$installed_db" > "$work/packages.tsv" ||
	fail_closed manifest_unreadable 'cannot read the installed database'
/bin/busybox awk -F '\t' '{ print $3 "\t" $2 }' "$work/packages.tsv" |
	LC_ALL=C /bin/busybox sort -u > "$work/installed.tsv" ||
	fail_closed manifest_unreadable 'cannot read the installed database'
[ -s "$work/installed.tsv" ] ||
	fail_closed manifest_unreadable 'the installed database yielded nothing'

# The secdb, reduced to rows of name, fixed version, advisory. The version
# key "0" is the database's word for "does not apply here" and is skipped.
# Zero rows out of a real secdb is a parse failure, never a clean bill.
/bin/busybox awk '
	BEGIN { RS = "\"pkg\":\\{\"name\":\"" }
	NR > 1 {
		name = $0
		sub(/".*/, "", name)
		if (name == "") next
		if (!match($0, /"secfixes":\{/)) next
		rest = substr($0, RSTART + RLENGTH)
		end = index(rest, "}")
		if (end) rest = substr(rest, 1, end - 1)
		n = split(rest, groups, /\]/)
		for (i = 1; i <= n; i++) {
			group = groups[i]
			if (!match(group, /"[^"]+":\[/)) continue
			ver = substr(group, RSTART + 1)
			sub(/":\[.*/, "", ver)
			if (ver == "0") continue
			cves = substr(group, RSTART + RLENGTH)
			m = split(cves, list, /,/)
			for (j = 1; j <= m; j++) {
				cve = list[j]
				gsub(/["[:space:]]/, "", cve)
				if (cve != "") print name "\t" ver "\t" cve
			}
		}
	}
' "$work/main.json" "$work/community.json" > "$work/fixes.tsv" ||
	fail_closed source_unparseable 'cannot reduce the security database'
[ -s "$work/fixes.tsv" ] ||
	fail_closed source_unparseable 'the security database yielded no fixes'

# Only the fixes for origins this host actually runs reach the verdict
# loop; the loop then asks apk itself how the versions compare.
/bin/busybox awk -F '\t' '
	NR == FNR { installed[$1] = $2; next }
	($1 in installed) { print $1 "\t" installed[$1] "\t" $2 "\t" $3 }
' "$work/installed.tsv" "$work/fixes.tsv" > "$work/relevant.tsv"

: > "$work/findings.tsv"
while IFS='	' read -r hit_name hit_installed hit_fixed hit_cve; do
	valid_version "$hit_fixed" ||
		fail_closed source_unparseable "invalid fixed version for $hit_name"
	relation=$(/sbin/apk version -t "$hit_installed" "$hit_fixed" 2>/dev/null) ||
		relation=
	[ "$relation" = '<' ] || continue
	/bin/busybox printf 'finding\t%s\t%s\t%s\t%s\n' \
		"$hit_name" "$hit_installed" "$hit_fixed" "$hit_cve" >> "$work/findings.tsv"
done < "$work/relevant.tsv"
LC_ALL=C /bin/busybox sort -u "$work/findings.tsv" > "$work/findings.sorted.tsv"

finding_count=$(/bin/busybox grep -c '' "$work/findings.sorted.tsv") || finding_count=0
if [ "$finding_count" -gt 0 ]; then
	printf '[ajo] security-check: %s known vulnerabilities with fixes available\n' \
		"$finding_count"
else
	printf '[ajo] security-check: no known vulnerabilities against %s\n' "$secdb_branch"
fi
findings=$(/bin/busybox cat "$work/findings.sorted.tsv") ||
	fail_closed source_unparseable 'cannot read the findings'
project ready '' "$findings" || exit 1
exit 0
