#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# app-resume <app>: start an existing container from a root-seeded one-shot
# launcher. Creation-time cgroup settings stay in the stored OCI config; the
# fresh runtime init still needs its caller inside the delegated App subtree.
set -eu
LC_ALL=C
export LC_ALL
cd /

app=${1:?usage: app-resume <app>}
[ "$#" -eq 1 ] || {
	printf '[ajo] [error] app-resume: takes exactly one App name\n' >&2
	exit 1
}
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf '[ajo] [error] app-resume: refusing an invalid App name\n' >&2
		exit 1
		;;
esac

if ! doas /usr/local/libexec/ajo/app-boundary prepare "$app" "$$"; then
	printf '[ajo] [error] app-resume: cannot prepare %s\n' "$app" >&2
	exit 1
fi
if ! /bin/busybox awk -F: -v expected="/ajo/$app/.launcher" '
	$1 == "0" && $2 == "" && $3 == expected { found++ }
	END { exit found == 1 ? 0 : 1 }
' /proc/self/cgroup; then
	printf '[ajo] [error] app-resume: launcher membership did not land for %s\n' \
		"$app" >&2
	exit 1
fi
if ! podman start "$app" >/dev/null; then
	printf '[ajo] [error] app-resume: podman could not start %s\n' "$app" >&2
	exit 1
fi
if ! doas /usr/local/libexec/ajo/app-boundary verify "$app"; then
	printf '[ajo] [error] app-resume: launch boundary did not verify for %s\n' \
		"$app" >&2
	exit 1
fi
