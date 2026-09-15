#!/bin/sh
# Copy immutable admin chunks, then normalize one OCI image in a bounded store.
# The parent supervisor owns serialization and drains this cgroup after we exit.
set -eu
LC_ALL=C
export LC_ALL
umask 077
[ "$#" -eq 6 ] || exit 2
mode=$1; shift
case $mode in normalize | load) ;; *) exit 2 ;; esac
id=$1; app=$2; size=$3; digest=$4; version=$5
case $id in '' | *[!0-9a-f]*) exit 2 ;; esac
[ "${#id}" -eq 32 ] || exit 2
case $digest in '' | *[!0-9a-f]*) exit 2 ;; esac
[ "${#digest}" -eq 64 ] || exit 2
case $size in '' | *[!0-9]* | 0*) exit 2 ;; esac
[ "${#size}" -le 9 ] && [ "$size" -le 134217728 ] || exit 2
case $app in '' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) exit 2 ;; esac
case ${app#*.} in *.*) exit 2 ;; esac
case $version in v[1-9]*) ;; *) exit 2 ;; esac
case ${version#v} in *[!0-9]*) exit 2 ;; esac
[ "${#version}" -le 13 ] || exit 2
[ "$(id -u)" = 1000 ] || exit 1
work=/var/lib/ajo-deploy/work
if [ "$mode" = normalize ]; then
	[ ! -e "$work" ] && [ ! -L "$work" ] || exit 1
else
	[ -d "$work" ] && [ ! -L "$work" ] || exit 1
fi
# No parser, image store, log or archive write exists before the hard boundary.
doas /usr/local/libexec/ajo/app-boundary import "$$" || exit 1
awk -F: '$1 == "0" && $2 == "" && $3 == "/ajo-import" { found++ }
	END { exit found == 1 ? 0 : 1 }' /proc/self/cgroup || exit 1
TMPDIR=$work/tmp
export TMPDIR
if [ "$mode" = load ]; then
	[ -f "$work/normalized.oci" ] && [ ! -L "$work/normalized.oci" ] || exit 1
	# Rootless shared-store metadata keeps its configured run paths. Layer
	# temporaries stay in the quota workspace; this parser remains cgroup-bound.
	podman load --input "$work/normalized.oci"
	exit
fi
mkdir -m 0700 "$work"
mkdir "$work/root" "$work/run" "$work/tmp" "$work/libpod-tmp"
store() {
	podman --storage-driver=vfs --root "$work/root" --runroot "$work/run" \
		--tmpdir "$work/libpod-tmp" --events-backend=none "$@"
}
# Container uid1000 is subordinate on the host. Read only generated chunk names
# through that same user namespace; the new destination belongs to the operator.
store unshare sh -s -- "$id" "$size" "$work/source.oci" <<'COPY'
set -eu
id=$1; size=$2; destination=$3
spool=/var/lib/ajo-data/admin/uploads
for directory in /var/lib/ajo-data/admin "$spool"; do
	[ -d "$directory" ] && [ ! -L "$directory" ] || exit 1
done
set -C
: > "$destination"
set +C
chmod 0600 "$destination"
index=0; remaining=$size
while [ "$remaining" -gt 0 ]; do
	chunk=$spool/$id-$index
	expected=524288
	[ "$remaining" -ge "$expected" ] || expected=$remaining
	[ -f "$chunk" ] && [ ! -L "$chunk" ] || exit 1
	[ "$(stat -c '%u:%a:%h:%s' "$chunk")" = "1000:600:1:$expected" ] || exit 1
	cat "$chunk" >> "$destination"
	remaining=$((remaining - expected)); index=$((index + 1))
done
[ "$(stat -c %s "$destination")" = "$size" ]
COPY
actual=$(sha256sum "$work/source.oci"); actual=${actual%% *}
[ "$actual" = "$digest" ] || exit 1
# -O writes only stdout. A duplicate index produces multiple JSON values and is
# rejected by the slurp cardinality check. Its entire output remains quota-bound.
tar -xOf "$work/source.oci" index.json > "$work/index.json"
[ "$(stat -c %s "$work/index.json")" -le 65536 ] || exit 1
jq -es 'length == 1 and (.[0] | .schemaVersion == 2
	and (.manifests | type == "array" and length == 1)
	and .manifests[0].mediaType == "application/vnd.oci.image.manifest.v1+json"
	and (.manifests[0].digest | test("^sha256:[0-9a-f]{64}$")))' "$work/index.json" >/dev/null
store load --input "$work/source.oci" > "$work/load.log" 2>&1
store images --no-trunc --format json > "$work/images.json"
image=$(jq -er 'if length == 1 then .[0].Id | ltrimstr("sha256:")
	else error("ambiguous image") end' "$work/images.json")
case $image in '' | *[!0-9a-f]*) exit 1 ;; esac
[ "${#image}" -eq 64 ] || exit 1
store image inspect "sha256:$image" > "$work/inspect.json"
jq -e --arg image "$image" 'length == 1 and (.[0] |
	(.Id | ltrimstr("sha256:")) == $image and .Os == "linux" and .Architecture == "amd64"
	and .Config.User == "1000:1000")' "$work/inspect.json" >/dev/null
store push --format oci "sha256:$image" "oci-archive:$work/normalized.oci:localhost/$app:$version" > "$work/push.log" 2>&1
# Verify the actual exported archive rather than assuming its annotation changed.
tar -xOf "$work/normalized.oci" index.json > "$work/normalized.json"
jq -es --arg target "localhost/$app:$version" 'length == 1 and (.[0] |
	.schemaVersion == 2 and (.manifests | length) == 1
	and .manifests[0].annotations["org.opencontainers.image.ref.name"] == $target
	and (.manifests[0].annotations["io.containerd.image.name"] // $target) == $target)' \
	"$work/normalized.json" >/dev/null
manifest=$(jq -er '.manifests[0].digest | ltrimstr("sha256:")' "$work/normalized.json")
case $manifest in '' | *[!0-9a-f]*) exit 1 ;; esac
[ "${#manifest}" -eq 64 ] || exit 1
tar -xOf "$work/normalized.oci" "blobs/sha256/$manifest" > "$work/manifest.json"
jq -e --arg config "sha256:$image" '.config.digest == $config' "$work/manifest.json" >/dev/null
printf '%s\n' "$image" > "$work/image"
sync -f "$work/normalized.oci"
sync -f "$work/image"
sync -f "$work"
