#!/bin/sh
# Provision rootless tools from Alpine v3.24 into ${AJO_STATE:-~/.local/state/ajo}/tools:
# QEMU and OpenSSH for local VMs, PHP for server smoke metadata, ShellCheck and jq for server/check.sh.
# apk checks index and package signatures against the host's /etc/apk/keys.
# Safe to run again: packages are unpacked fresh and copied over root/.
set -eu
LC_ALL=C

state=${AJO_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/ajo}
tools=$state/tools
mirror=https://dl-cdn.alpinelinux.org/alpine/v3.24
mkdir -p "$tools/root" "$tools/bin"
work=$(mktemp -d "$tools/fetch.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/apks" "$work/root"

apk fetch --quiet --recursive --repositories-file /dev/null \
	-X "$mirror/main" -X "$mirror/community" \
	--cache=no --output "$work/apks" \
	qemu-system-x86_64 qemu-img openssh-client-default php84 shellcheck jq
for package in "$work"/apks/*.apk; do
	apk extract --quiet --no-chown --destination "$work/root" "$package" >/dev/null
done
cp -a "$work/root/." "$tools/root/"

# Each wrapper in bin/ runs a binary from root/ through the extracted musl loader.
for tool in qemu-system-x86_64 qemu-img ssh ssh-keygen ssh-keyscan scp php:php84 shellcheck jq; do
	name=${tool%%:*}
	extra=
	# shellcheck disable=SC2016
	[ "$name" != qemu-system-x86_64 ] || extra='-L "$r/usr/share/qemu"'
	# shellcheck disable=SC2016
	printf '#!/bin/sh\nr=%s\nexec "$r/lib/ld-musl-x86_64.so.1" --library-path "$r/lib:$r/usr/lib" "$r/usr/bin/%s" %s "$@"\n' \
		"$tools/root" "${tool#*:}" "$extra" > "$tools/bin/$name"
	chmod 755 "$tools/bin/$name"
done

echo "[ajo] tools ready: export PATH=$tools/bin:\$PATH"
