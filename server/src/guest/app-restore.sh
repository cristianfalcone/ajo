#!/bin/sh
# app-restore <app> <archive.tar.gz>: put a verified backup back under the
# App's name. The archive must match its .sha256 sidecar -- an unverified
# restore is a guess, not a recovery -- and may only contain the App's own
# leaf. The current leaf is set aside, never deleted: this tool restores
# data; only the operator deletes data.
set -u
LC_ALL=C
export LC_ALL
cd /

data_root=/var/lib/ajo-data

app=${1:?usage: app-restore <app> <archive.tar.gz>}
archive=${2:?usage: app-restore <app> <archive.tar.gz>}
[ "$#" -eq 2 ] || {
	printf 'app-restore: takes exactly two arguments\n' >&2
	exit 1
}

case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'app-restore: refusing an invalid app name\n' >&2
		exit 1
		;;
esac
# The path crosses into a quoted user-namespace shell below: hold it to
# characters that cannot escape the quoting.
case $archive in
	'' | *[!A-Za-z0-9/._-]* | *..*)
		printf 'app-restore: refusing an unsafe archive path\n' >&2
		exit 1
		;;
esac
[ -f "$archive" ] && [ ! -L "$archive" ] || {
	printf 'app-restore: the archive is not a regular file\n' >&2
	exit 1
}
[ -f "$archive.sha256" ] && [ ! -L "$archive.sha256" ] || {
	printf 'app-restore: no checksum sidecar beside the archive\n' >&2
	exit 1
}
expected=$(awk '{ print $1; exit }' "$archive.sha256")
case $expected in
	'' | *[!0-9a-f]*)
		printf 'app-restore: the checksum sidecar is not a checksum\n' >&2
		exit 1
		;;
esac
actual=$(sha256sum "$archive") || {
	printf 'app-restore: cannot hash the archive\n' >&2
	exit 1
}
actual=${actual%% *}
[ "$expected" = "$actual" ] || {
	printf 'app-restore: the archive does not match its checksum\n' >&2
	exit 1
}
# Only this App's leaf may come out of the archive: a member outside it
# would restore one App by overwriting another.
foreign=$(tar -tzf "$archive" | awk -v app="$app" '
	$0 != app && $0 != app "/" && index($0, app "/") != 1 { print; exit }
') || {
	printf 'app-restore: cannot read the archive\n' >&2
	exit 1
}
[ -z "$foreign" ] || {
	printf 'app-restore: the archive carries a member outside the App leaf\n' >&2
	exit 1
}

was_running=
if podman ps --format '{{.Names}}' 2>/dev/null | grep -Fqx "$app"; then
	was_running=yes
	podman stop "$app" >/dev/null || {
		printf 'app-restore: cannot stop %s\n' "$app" >&2
		exit 1
	}
fi

stamp=$(date +%s)
if [ -e "$data_root/$app" ] || [ -L "$data_root/$app" ]; then
	if ! podman unshare mv -- "$data_root/$app" \
		"$data_root/.$app.pre-restore.$stamp"
	then
		printf 'app-restore: cannot set the current leaf aside\n' >&2
		exit 1
	fi
fi
if ! podman unshare tar -xzf "$archive" -C "$data_root"; then
	printf 'app-restore: the restore failed; the previous leaf is %s\n' \
		"$data_root/.$app.pre-restore.$stamp" >&2
	exit 1
fi
if [ -n "$was_running" ]; then
	if ! /usr/local/libexec/ajo/app-resume "$app" >/dev/null; then
		printf 'app-restore: restored, but %s did not start\n' "$app" >&2
		exit 1
	fi
fi
printf 'app-restore: %s restored from %s\n' "$app" "$archive"
printf 'app-restore: the previous leaf was set aside at %s\n' \
	"$data_root/.$app.pre-restore.$stamp"
exit 0
