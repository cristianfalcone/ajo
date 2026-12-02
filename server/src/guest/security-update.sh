#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# Apply the fixes named by a ready security projection to the installed
# subpackages of each affected origin. APK resolves one transaction; the
# installed database and a fresh security check must confirm its result.
set -u
LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

state_path=/var/lib/ajo-state/security/security.tsv
installed_db=/lib/apk/db/installed
tab=$(printf '\t')
# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh
work=
changed=false

log() { printf '[ajo] %s\n' "$*"; }
error() { printf '[ajo] [error] %s\n' "$*" >&2; }
fail() {
	error "security-update: $1"
	if [ "$changed" = true ] && [ "${reboot_recommended:-false}" = true ]; then
		printf '%s_reboot_recommended\n' "${2:-failed_validation}"
	else
		printf '%s\n' "${2:-failed_validation}"
	fi
	exit 1
}
# Invoked by the EXIT trap.
# shellcheck disable=SC2329
cleanup() {
	[ -z "$work" ] || /bin/busybox rm -rf -- "$work"
}
trap cleanup EXIT

compare() {
	comparison=$(apk version -t "$1" "$2") ||
		fail 'cannot compare package versions'
	case $comparison in '<' | '=' | '>') ;; *) fail 'invalid version comparison' ;; esac
}
read_installed() {
	installed_packages "$installed_db" > "$1" || fail 'cannot read the installed database'
	[ -s "$1" ] || fail 'the installed database yielded nothing'
}

[ -f "$state_path" ] || fail "security projection is missing: $state_path"
work=$(/bin/busybox mktemp -d /tmp/ajo-security-update.XXXXXX) ||
	fail 'cannot create a workspace'
# security-check validated each fixed version before it published this
# root-owned projection; only a ready record of this schema is acted on.
/bin/busybox awk -F '\t' '
	NR == 1 && $0 != "schema\tajo.security.state/v1" { exit 1 }
	NR == 3 && $0 != "result\tready" { exit 1 }
	$1 == "finding" { print $2 "\t" $4 }
	END { if (NR < 4) exit 1 }
' "$state_path" > "$work/findings" || fail 'security projection is not a ready record'
if [ ! -s "$work/findings" ]; then
	printf 'no_findings\n'
	exit 0
fi

read_installed "$work/before"
# Every source in the projection must still have an installed subpackage.
while IFS="$tab" read -r origin fixed; do
	/bin/busybox awk -F '\t' -v origin="$origin" '
		$3 == origin { found = 1 }
		END { exit found ? 0 : 1 }
	' "$work/before" || fail "no installed subpackage for $origin" failed_origin_missing
done < "$work/findings"

set --
: > "$work/targets"
applied_count=0
nginx_updated=false
reboot_recommended=false
while IFS="$tab" read -r package installed origin; do
	fixed=
	while IFS="$tab" read -r finding candidate; do
		[ "$finding" = "$origin" ] || continue
		if [ -z "$fixed" ]; then fixed=$candidate
		else
			compare "$candidate" "$fixed"
			[ "$comparison" != '>' ] || fixed=$candidate
		fi
	done < "$work/findings"
	[ -n "$fixed" ] || continue
	compare "$installed" "$fixed"
	if [ "$comparison" = '<' ]; then
		applied_count=$((applied_count + 1))
	else
		# Never downgrade a sibling that already carries a newer fix.
		fixed=$installed
	fi
	set -- "$@" "$package>=$fixed"
	/bin/busybox printf '%s\t%s\t%s\n' "$package" "$fixed" "$origin" >> "$work/targets" ||
		fail 'cannot stage the package set'
	case $origin in nginx) nginx_updated=true ;; esac
	case $origin in
		musl | busybox | openrc | linux-virt | apk-tools | openssl | openssh)
			reboot_recommended=true ;;
	esac
done < "$work/before"

if [ "$applied_count" -gt 0 ]; then
	# The sealed image intentionally has no mutable default repositories.
	# The update is confined to its Alpine branch and the baked signing keys.
	release=$(/bin/busybox cat /etc/alpine-release) || fail 'cannot read Alpine release'
	printf '%s\n' "$release" | /bin/busybox grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' ||
		fail 'invalid Alpine release'
	branch=v${release%.*}
	printf '%s\n' \
		"https://dl-cdn.alpinelinux.org/alpine/$branch/main" \
		"https://dl-cdn.alpinelinux.org/alpine/$branch/community" > "$work/repositories" ||
		fail 'cannot stage repositories'
	log "security-update: applying fixes to $applied_count installed packages"
	# Named constraints replace their old world pins in the same transaction.
	# Include all installed siblings together; never install an origin metapackage.
	if ! apk --repositories-file "$work/repositories" --no-cache --timeout 30 \
		add --no-progress "$@"; then
		fail 'apk could not apply the selected fixes; see /var/log/apk.log' failed_packages
	fi
	changed=true
fi

read_installed "$work/after"
while IFS="$tab" read -r package fixed origin; do
	actual=$(/bin/busybox awk -F '\t' -v package="$package" -v origin="$origin" '
		$1 == package && $3 == origin { print $2; found++ }
		END { exit found == 1 ? 0 : 1 }
	' "$work/after") || fail "installed package missing after update: $package" failed_readback
	compare "$actual" "$fixed"
	[ "$comparison" != '<' ] || fail "fix not installed for $package" failed_readback
done < "$work/targets"

if [ "$applied_count" -gt 0 ] && [ "$nginx_updated" = true ]; then
	rc-service nginx restart || fail 'nginx restart failed' failed_nginx_restart
fi
/usr/local/libexec/ajo/security-check ||
	fail 'security re-check failed; completion is unverified' failed_recheck
/bin/busybox awk -F '\t' '
	NR == 1 && $0 != "schema\tajo.security.state/v1" { bad = 1 }
	NR == 3 && $0 != "result\tready" { bad = 1 }
	$1 == "finding" { bad = 1 }
	END { exit !bad && NR >= 4 ? 0 : 1 }
' "$state_path" || fail 'security findings remain after update' failed_recheck

if [ "$applied_count" -eq 0 ]; then printf 'no_findings\n'
elif [ "$reboot_recommended" = true ]; then printf 'applied_%s_reboot_recommended\n' "$applied_count"
else printf 'applied_%s\n' "$applied_count"
fi
