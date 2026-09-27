#!/bin/sh
# Verify running App limits, topology and membership without repairing drift.
# Publish every outcome so the watchdog can detect failures and stale sweeps.
set -u
LC_ALL=C
export LC_ALL
# Start in a directory the operator can enter before switching identities.
cd /

contain_state=/var/lib/ajo-state/contain/last.tsv
boundary=/usr/local/libexec/ajo/app-boundary
# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

# Every run publishes its outcome; root writes it, the admin reads it through /ajo/state.
outcome() { publish "$contain_state" ajo.contain.state/v1 "$1" "$2" "contained	$3"; }

# Every answer is validated before it reaches a root helper. A failed listing is
# a failed SWEEP: nothing was contained and the projection says so, never an
# empty list mistaken for an empty host.
containers=$(operator_containers 2>/dev/null) || {
	printf '[ajo] [error] contain-apps: cannot list containers through the operator\n' >&2
	outcome failed operator_listing_failed 0
	exit 1
}

sweep_failed=
failure_reason=
contained=0
while read -r container_id name; do
	[ -n "$container_id" ] || continue
	# The backup connect ceremony runs outside the launcher under a name no
	# deploy, upload or FIFO path can create.
	[ "$name" != ajo_bkp_connect ] || continue
	if ! app_name "$name"; then
		# Nothing Ajo launches carries this name: stop it by its exact ID.
		case $container_id in
			*[!0-9a-f]*) ;;
			????????????????????????????????????????????????????????????????)
				/bin/busybox su -s /bin/ash ajo-ops -c \
					"podman stop --time 5 $container_id" </dev/null >/dev/null 2>&1 ||
					printf '[ajo] [error] contain-apps: cannot stop container %s\n' \
						"$container_id" >&2
				;;
		esac
		sweep_failed=yes
		failure_reason=container_name_invalid
		continue
	fi
	if ! "$boundary" verify "$name" </dev/null; then
		printf '[ajo] [error] contain-apps: the boundary drifted for %s\n' \
			"$name" >&2
		sweep_failed=yes
		failure_reason=boundary_did_not_land
		continue
	fi
	contained=$((contained + 1))
done <<EOF
$containers
EOF
if [ -n "$sweep_failed" ]; then
	outcome failed "$failure_reason" "$contained"
	exit 1
fi
outcome ok '' "$contained"
