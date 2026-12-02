#!/bin/sh
# Run the real importer on both sources against a fixture image store: the
# boundary, the user namespace and Podman are stubbed; tar, jq and the digest
# checks are real. Exit 3 is an image the host refuses.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
IMAGE=4444444444444444444444444444444444444444444444444444444444444444
MANIFEST=5555555555555555555555555555555555555555555555555555555555555555
ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export IMAGE MANIFEST

cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_IMPORT_WORLD
command_name=${0##*/}
case $command_name in
	id) printf '1000\n' ;;
	doas) printf '%s\n' "$*" >> "$world/calls" ;;
	podman)
		# The private store's options come first; the shared store has none.
		[ "$1" != --storage-driver=vfs ] || shift 8
		printf 'podman %s\n' "$1" >> "$world/calls"
		case $1 in
			unshare) shift; exec "$@" ;;
			load) : ;;
			images) printf '[{"Id":"sha256:%s"}]\n' "$IMAGE" ;;
			image)
				case $2 in
					# The vfs store's mount is the image's root directory.
					mount) [ "$3" = "sha256:$IMAGE" ] && printf '%s\n' "$world/rootfs" ;;
					*)
						jq -n --arg id "sha256:$IMAGE" --slurpfile image "$world/image.json" \
							'[{Id: $id} + $image[0]]'
						;;
				esac
				;;
			push)
				# oci-archive:<path>:<reference>
				case $5 in oci-archive:"$world"/*) ;; *) exit 97 ;; esac
				target=${5#oci-archive:}
				archive=${target%%:*}
				reference=${target#*:}
				mkdir -p "$world/push/blobs/sha256"
				jq -n --arg ref "$reference" --arg digest "sha256:$MANIFEST" \
					'{schemaVersion: 2, manifests: [{digest: $digest,
					annotations: {"org.opencontainers.image.ref.name": $ref}}]}' > "$world/push/index.json"
				jq -n --arg config "sha256:$IMAGE" '{config: {digest: $config}}' \
					> "$world/push/blobs/sha256/$MANIFEST"
				tar -cf "$archive" -C "$world/push" index.json blobs
				;;
			*) exit 97 ;;
		esac
		;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"

# The source archive: an OCI layout whose index names one image manifest.
jq -n --arg digest "sha256:$MANIFEST" '{schemaVersion: 2, manifests: [{
	mediaType: "application/vnd.oci.image.manifest.v1+json", digest: $digest}]}' > "$work/index.json"
tar -cf "$work/source.oci" -C "$work" index.json
size=$(stat -c %s "$work/source.oci")
digest=$(sha256sum "$work/source.oci" | cut -d ' ' -f 1)

# world <name> <image config>: a host where the operator transferred the SSH
# archive and the admin stored the same archive as upload chunks, owned by the
# account running the test. The image's sealed descriptor requires two names.
world() {
	w=$work/$1
	mkdir -p "$w/bin" "$w/lib" "$w/tmp" "$w/deploy" "$w/data/admin/uploads" "$w/rootfs/app"
	printf '{"schema":4,"env":{"required":["NODE_ENV","APP_URL","MAIL_URL"]}}\n' > "$w/rootfs/app/manifest.json"
	for command_name in id doas podman; do ln -s "$work/mock" "$w/bin/$command_name"; done
	printf '0::/ajo-import\n' > "$w/cgroup"
	printf '%s\n' "$2" > "$w/image.json"
	: > "$w/calls"
	cp "$work/source.oci" "$w/tmp/ajo-ssh-deploy-$ID.oci"
	# One chunk: the fixture is smaller than the 512 KiB chunk size.
	cp "$work/source.oci" "$w/data/admin/uploads/$ID-0"
	chmod 0600 "$w/data/admin/uploads/$ID-0"
	for script in app-import lib; do
		sed -e "s|/usr/local/libexec/ajo/|$w/lib/|g" -e "s|/var/lib/ajo-deploy|$w/deploy|g" \
			-e "s|/var/lib/ajo-data|$w/data|g" -e "s|/tmp/ajo-ssh-deploy-|$w/tmp/ajo-ssh-deploy-|g" \
			-e "s|/proc/self/cgroup|$w/cgroup|g" -e "s|/bin/busybox awk|awk|g" \
			-e "s|\"1000:600:1:|\"$(id -u):600:1:|" \
			"$root/src/guest/$script.sh" > "$w/lib/$script"
	done
	mv "$w/lib/lib" "$w/lib/lib.sh"
	AJO_IMPORT_WORLD=$w
	export AJO_IMPORT_WORLD
}
# normalize <from> [<digest>]: the importer's status for one source.
normalize() {
	normalize_status=0
	PATH=$w/bin:$PATH sh "$w/lib/app-import" normalize "$1" "$ID" demo "$size" "${2:-$digest}" v1 \
		> "$w/out" 2>&1 || normalize_status=$?
}
valid='{"Os":"linux","Architecture":"amd64","Config":{"User":"1000:1000","Env":["NODE_ENV=production","APP_URL="]}}'

for from in ssh upload; do
	world "$from" "$valid"
	normalize "$from"
	[ "$normalize_status" -eq 0 ] || { cat "$w/out" >&2; fail "a valid $from image was refused"; }
	[ "$(cat "$w/deploy/work/image")" = "$IMAGE" ] || fail "the $from import did not record its image"
	grep -qx "$w/lib/app-boundary import [0-9]*" "$w/calls" || fail "the $from import skipped its boundary"
	grep -qx 'podman push' "$w/calls" || fail "the $from import did not normalize"
	# Every required name is recorded. NODE_ENV has a value in the image
	# configuration; an empty APP_URL does not supply it.
	[ "$(cat "$w/deploy/work/required")" = "$(printf 'NODE_ENV\nAPP_URL\nMAIL_URL')" ] ||
		fail "the $from import did not record the descriptor's required names"
	[ "$(cat "$w/deploy/work/defaults")" = NODE_ENV ] ||
		fail "the $from import did not record the required names the image sets"
done
PATH=$w/bin:$PATH sh "$w/lib/app-import" load > "$w/out" 2>&1 || fail 'the normalized archive did not load'
[ "$(tail -n 1 "$w/calls")" = 'podman load' ] || fail 'load did not use the normalized archive'
log 'SSH archives and uploads import through one path'

# Both sources refuse the same images before anything is pushed.
for from in ssh upload; do
	for case in root:'{"Os":"linux","Architecture":"amd64","Config":{"User":""}}' \
		arm64:'{"Os":"linux","Architecture":"arm64","Config":{"User":"1000:1000"}}'
	do
		world "$from-${case%%:*}" "${case#*:}"
		normalize "$from"
		[ "$normalize_status" -eq 3 ] || fail "a ${case%%:*} $from image was not refused as invalid"
		! grep -qx 'podman push' "$w/calls" || fail "a ${case%%:*} $from image was normalized"
	done
done
log 'root-user and arm64 images are refused on both sources'

# An image without a sealed descriptor requires no names. One whose descriptor
# is a link, is not a file, lists anything but names or exceeds 1 MiB is
# refused before anything is pushed; a link is never read.
world no-descriptor "$valid"
rm "$w/rootfs/app/manifest.json"
normalize ssh
[ "$normalize_status" -eq 0 ] && [ -f "$w/deploy/work/required" ] && [ ! -s "$w/deploy/work/required" ] &&
	[ -f "$w/deploy/work/defaults" ] && [ ! -s "$w/deploy/work/defaults" ] ||
	fail 'an image without a descriptor was refused or given required names'
printf '{"env":{"required":["HOST_SECRET"]}}\n' > "$work/outside.json"
for case in file-link directory-link directory names name-grammar oversize; do
	world "descriptor-$case" "$valid"
	descriptor=$w/rootfs/app/manifest.json
	case $case in
		file-link) rm "$descriptor"; ln -s "$work/outside.json" "$descriptor" ;;
		directory-link) rm -r "$w/rootfs/app"; mkdir "$w/elsewhere"; cp "$work/outside.json" "$w/elsewhere/manifest.json"
			ln -s "$w/elsewhere" "$w/rootfs/app" ;;
		directory) rm "$descriptor"; mkdir "$descriptor" ;;
		names) printf '{"env":{"required":"MAIL_URL"}}\n' > "$descriptor" ;;
		name-grammar) printf '{"env":{"required":["MAIL_URL","bad name"]}}\n' > "$descriptor" ;;
		oversize) { printf '{"env":{"required":["MAIL_URL"]},"pad":"'; head -c 1048576 /dev/zero | tr '\0' x; printf '"}\n'; } > "$descriptor" ;;
	esac
	normalize ssh
	[ "$normalize_status" -eq 3 ] || fail "a descriptor ($case) was not refused as invalid"
	! grep -qx 'podman push' "$w/calls" || fail "an image with a descriptor ($case) was normalized"
	! grep -rq HOST_SECRET "$w/deploy" || fail "a linked descriptor ($case) was read"
done
log 'required names come from the sealed descriptor, never through a link'

# A source that is not the journaled archive never reaches the image store.
world ssh-digest "$valid"
normalize ssh "$(printf '%064d' 0)"
[ "$normalize_status" -eq 1 ] || fail 'an SSH archive with another digest was accepted'
! grep -q '^podman' "$w/calls" || fail 'an SSH archive with another digest reached Podman'
printf '[ajo] app-import contracts passed\n'
