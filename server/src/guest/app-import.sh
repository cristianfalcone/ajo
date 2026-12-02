#!/bin/sh
# app-import normalize <upload|ssh> <id> <app> <size> <digest> <version>
# app-import load
# Copy one deployment's source (the admin's immutable upload chunks or the SSH
# archive), then normalize its OCI image in a bounded store; load moves the
# normalized archive into the shared store. app-deploy, the only caller, has
# validated the tuple. Exit 3 means the source is not an acceptable image.
# The parent supervisor owns serialization and drains this cgroup after we exit.
set -eu
LC_ALL=C
export LC_ALL
umask 077
# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh
[ "$(id -u)" = 1000 ] || exit 1
mode=$1
work=/var/lib/ajo-deploy/work
if [ "$mode" = normalize ]; then
	[ ! -e "$work" ] && [ ! -L "$work" ] || exit 1
else
	[ -d "$work" ] && [ ! -L "$work" ] || exit 1
fi
# No parser, image store, log or archive write exists before the hard boundary.
enter_boundary /ajo-import import || exit 1
TMPDIR=$work/tmp
export TMPDIR
if [ "$mode" = load ]; then
	[ -f "$work/normalized.oci" ] && [ ! -L "$work/normalized.oci" ] || exit 1
	# Rootless shared-store metadata keeps its configured run paths. Layer
	# temporaries stay in the quota workspace; this parser remains cgroup-bound.
	podman load --input "$work/normalized.oci"
	exit
fi
from=$2; id=$3; app=$4; size=$5; digest=$6; version=$7
mkdir -m 0700 "$work"
mkdir "$work/root" "$work/run" "$work/tmp" "$work/libpod-tmp"
store() {
	podman --storage-driver=vfs --root "$work/root" --runroot "$work/run" \
		--tmpdir "$work/libpod-tmp" --events-backend=none "$@"
}
if [ "$from" = ssh ]; then
	# The operator's own transfer, which app-deploy measured and hashed.
	cat "/tmp/ajo-ssh-deploy-$id.oci" > "$work/source.oci"
else
	# Container uid1000 is subordinate on the host. Read only generated chunk
	# names through that same user namespace; the new destination belongs to
	# the operator.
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
COPY
fi
[ "$(stat -c %s "$work/source.oci")" = "$size" ] || exit 1
actual=$(sha256sum "$work/source.oci"); actual=${actual%% *}
[ "$actual" = "$digest" ] || exit 1
# -O writes only stdout. A duplicate index produces multiple JSON values and is
# rejected by the slurp cardinality check. Its entire output remains quota-bound.
tar -xOf "$work/source.oci" index.json > "$work/index.json" || exit 3
[ "$(stat -c %s "$work/index.json")" -le 65536 ] || exit 3
jq -es 'length == 1 and (.[0] | .schemaVersion == 2
	and (.manifests | type == "array" and length == 1)
	and .manifests[0].mediaType == "application/vnd.oci.image.manifest.v1+json"
	and (.manifests[0].digest | test("^sha256:[0-9a-f]{64}$")))' "$work/index.json" >/dev/null || exit 3
store load --input "$work/source.oci" > "$work/load.log" 2>&1
store images --no-trunc --format json > "$work/images.json"
image=$(jq -er 'if length == 1 then .[0].Id | ltrimstr("sha256:")
	else error("ambiguous image") end' "$work/images.json")
case $image in '' | *[!0-9a-f]*) exit 1 ;; esac
[ "${#image}" -eq 64 ] || exit 1
store image inspect "sha256:$image" > "$work/inspect.json"
jq -e --arg image "$image" 'length == 1 and (.[0] |
	(.Id | ltrimstr("sha256:")) == $image and .Os == "linux" and .Architecture == "amd64"
	and .Config.User == "1000:1000")' "$work/inspect.json" >/dev/null || exit 3
# The environment names the sealed descriptor, /app/manifest.json, requires,
# one per line, and in defaults those of them the image configuration sets to
# a non-empty value (a kit image sets NODE_ENV); app-deploy checks both before
# replacement. A rootless vfs image mounts only inside the store's user
# namespace, so the descriptor is copied out there. No link in the image is
# followed, and an image without a descriptor requires no names.
store unshare sh -s -- "$work/descriptor.json" "sha256:$image" --storage-driver=vfs --root "$work/root" \
	--runroot "$work/run" --tmpdir "$work/libpod-tmp" --events-backend=none <<'DESCRIPTOR'
set -eu
destination=$1; image=$2
shift 2
mounted=$(podman "$@" image mount "$image")
descriptor=$mounted/app/manifest.json
if [ -L "$mounted/app" ] || [ -L "$descriptor" ]; then exit 3; fi
[ -e "$descriptor" ] || exit 0
[ -f "$descriptor" ] || exit 3
head -c 1048577 "$descriptor" > "$destination"
DESCRIPTOR
: > "$work/required"
: > "$work/defaults"
if [ -e "$work/descriptor.json" ]; then
	[ "$(stat -c %s "$work/descriptor.json")" -le 1048576 ] || exit 3
	jq -r '.env.required | if type == "array" and all(.[]; type == "string" and test("^[A-Z_][A-Z0-9_]*$"))
		then .[] else error("names") end' "$work/descriptor.json" > "$work/required" 2>/dev/null || exit 3
	jq -r --rawfile required "$work/required" '($required | split("\n")) as $names |
		.[0].Config.Env // [] | .[] | strings | capture("^(?<name>[^=]+)=.").name |
		select(IN($names[]))' "$work/inspect.json" > "$work/defaults" 2>/dev/null || exit 3
fi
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
