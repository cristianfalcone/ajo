#!/bin/sh
# backup-connect <image-ref>: the owner's one-shot ceremony that authorizes
# the off-host backup target. It runs the deployed coordinator image's sealed
# /connect entry with only the private backup root mounted: the engine walks
# the device flow, prints the verification URL and user code on this
# terminal, pins the Google account fingerprint, creates or validates the
# sealed root folder, proves the target with one uploaded-and-read-back
# probe, and seals /var/lib/ajo-bkp/drive.tsv. The OAuth client identity
# arrives from the operator-owned env file, never from arguments, so it
# stays out of process listings and shell history.
set -eu
LC_ALL=C
export LC_ALL
cd /

image=${1:?usage: backup-connect <image-ref>}
[ "$#" -eq 1 ] || {
	printf 'backup-connect: takes exactly one image reference\n' >&2
	exit 1
}
case $image in
	'' | *[!A-Za-z0-9:/._@-]*)
		printf 'backup-connect: refusing an invalid image reference\n' >&2
		exit 1
		;;
esac

env_file=/var/lib/ajo-env/bkp.env
if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
	printf 'backup-connect: %s must be a regular file carrying AJO_BKP_CLIENT_ID and AJO_BKP_CLIENT_SECRET\n' "$env_file" >&2
	exit 1
fi
case $(/bin/busybox stat -c %a "$env_file") in
	600) ;;
	*)
		printf 'backup-connect: %s must be mode 0600\n' "$env_file" >&2
		exit 1
		;;
esac
for required in AJO_BKP_CLIENT_ID AJO_BKP_CLIENT_SECRET; do
	if ! grep -q "^$required=." "$env_file"; then
		printf 'backup-connect: %s does not define %s\n' "$env_file" "$required" >&2
		exit 1
	fi
done

# One private mount and nothing else: the ceremony never sees tenant data or
# shared state. The rootfs stays read-only; the sealed record lands through
# the bind. Foreground and interactive-free: the owner only reads the URL
# and code from this terminal and consents elsewhere.
exec /usr/bin/podman run \
	--rm \
	--name bkp-connect \
	--env-file "$env_file" \
	--mount type=bind,src=/var/lib/ajo-bkp,dst=/ajo/bkp \
	--read-only \
	--cap-drop=ALL \
	--security-opt no-new-privileges \
	--entrypoint /bin/ajo-engine \
	"$image" /connect
