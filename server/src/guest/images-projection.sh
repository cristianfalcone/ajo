#!/bin/sh
# Publish named and dangling images from the operator's rootless storage.
# Dangling images have no reliable App identity and therefore carry no name.
set -eu
LC_ALL=C
export LC_ALL

state_dir=/var/lib/ajo-state/images
state_path=$state_dir/images.tsv
lock_path=$state_dir/.lock

[ -d "$state_dir" ] || exit 1

# One writer at a time; an overlapping run is skipped, never queued.
exec 9> "$lock_path"
flock -n 9 || exit 0

generated=$(date -u +%s)
case $generated in
	[1-9][0-9]*) ;;
	*) exit 1 ;;
esac

# shellcheck source=projection.sh
. /usr/local/libexec/ajo/projection.sh

degrade() {
	publish "$state_path" "schema	ajo.images.state/v1
generated	$generated
result	degraded
reason	$1"
	exit 0
}

images=$(timeout 45 podman images --all --no-trunc \
	--format '{{.Repository}}	{{.Tag}}	{{.ID}}	{{.CreatedAt}}	{{.Size}}' \
	2>/dev/null) || degrade podman_unavailable

rows=$(printf '%s\n' "$images" | awk -F '\t' '
	NF == 0 { next }
	{
		if (NF != 5 || $3 == "" || $4 == "" || $5 == "")
			exit 1
		if ($1 == "<none>") {
			print "dangling\t" $3 "\t" $4 "\t" $5
			next
		}
		if ($1 !~ /^[A-Za-z0-9][A-Za-z0-9\/_.-]*$/ || $2 == "")
			exit 1
		print "image\t" $0
	}
') || degrade images_format_invalid

header="schema	ajo.images.state/v1
generated	$generated
result	ready
reason	"
if [ -n "$rows" ]; then
	publish "$state_path" "$header
$rows"
else
	publish "$state_path" "$header"
fi
