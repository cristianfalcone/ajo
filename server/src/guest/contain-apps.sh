#!/bin/sh
# Verify running App limits, topology and membership without repairing drift.
# Publish every outcome so the watchdog can detect failures and stale sweeps.
set -u
LC_ALL=C
export LC_ALL
# Start in a directory the operator can enter before switching identities.
cd /

contain_state_dir=/var/lib/ajo-state/contain
boundary=/usr/local/libexec/ajo/app-boundary

# Rename-published like every projection; last-wins, readers never see a
# torn file. Root writes it, the admin reads it through /ajo/state.
publish() {
	/bin/busybox mkdir -p "$contain_state_dir" || return 1
	contain_temp=$contain_state_dir/.last.tsv.$$
	# A failed chmod or rename also enters the cleanup arm.
	# shellcheck disable=SC2015
	{
		printf 'schema\tajo.contain.state/v1\n'
		printf 'generated\t%s\n' "$(/bin/busybox date +%s)"
		printf 'result\t%s\n' "$1"
		printf 'reason\t%s\n' "$2"
		printf 'contained\t%s\n' "$3"
	} > "$contain_temp" &&
		/bin/busybox chmod 0644 "$contain_temp" &&
		/bin/busybox mv -f -- "$contain_temp" "$contain_state_dir/last.tsv" || {
		/bin/busybox rm -f -- "$contain_temp"
		return 1
	}
}

[ -x "$boundary" ] || { publish failed helper_unavailable 0; exit 1; }

# Rootless containers are the operator's; root asks podman itself, through
# the operator, and validates every answer before trusting it near a write.
# A failed listing is a failed SWEEP: nothing was contained and the
# projection says so -- never an empty list mistaken for an empty host.
containers=$(/bin/busybox su -s /bin/ash ajo-ops -c \
	"podman ps --no-trunc --format '{{.ID}} {{.Names}}'" 2>/dev/null) || {
	printf '[ajo] [error] contain-apps: cannot list containers through the operator\n' >&2
	publish failed operator_listing_failed 0
	exit 1
}

sweep_failed=
failure_reason=
contained=0
while read -r container_id app_name; do
	[ -n "$container_id" ] || continue
	# The backup connect ceremony runs outside the launcher under a name no
	# deploy, upload or FIFO path can create.
	[ "$app_name" != ajo_bkp_connect ] || continue
	case $app_name in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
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
			;;
	esac
	if ! "$boundary" verify "$app_name" </dev/null; then
		printf '[ajo] [error] contain-apps: the boundary drifted for %s\n' \
			"$app_name" >&2
		sweep_failed=yes
		failure_reason=boundary_did_not_land
		continue
	fi
	contained=$((contained + 1))
done <<EOF
$containers
EOF
if [ -n "$sweep_failed" ]; then
	publish failed "$failure_reason" "$contained"
	exit 1
fi
publish ok '' "$contained" || exit 1
exit 0
