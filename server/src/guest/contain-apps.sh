#!/bin/sh
# Verify running App limits, topology and membership without repairing drift,
# and restart an App that lost its network helper. Publish every outcome so
# the watchdog can detect failures and stale sweeps.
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

# record <line>: to stderr and to syslog, where the cause of a restart
# outlives this run's projection.
record() {
	printf '[ajo] %s\n' "$1" >&2
	/bin/busybox logger -t contain-apps "[ajo] $1"
}

# restart <app>: the operations agent's lifecycle restart, a stop and then a
# prepared resume, as the operator under the deployment lock. A held lock
# defers it (status 3) to the next sweep; an App that verifies again under the
# lock, such as one a deploy just replaced, is left alone (status 4).
restart() {
	/bin/busybox su -s /bin/ash ajo-ops -c "
		umask 077
		exec 9> /var/lib/ajo-ops/deploy/lock || exit 1
		flock -n 9 || exit 3
		/usr/local/libexec/ajo/app-deploy recover >/dev/null || exit 1
		helper_status=0
		doas $boundary verify '$1' 9>&- || helper_status=\$?
		case \$helper_status in 0) exit 4 ;; 2) ;; *) exit 1 ;; esac
		timeout 60 podman stop '$1' 9>&- >/dev/null || exit 1
		timeout 120 /usr/local/libexec/ajo/app-launch --resume '$1' 9>&- >/dev/null
	" </dev/null
}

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
	verify_status=0
	"$boundary" verify "$name" </dev/null || verify_status=$?
	case $verify_status in
		0)
			contained=$((contained + 1))
			continue
			;;
		2) ;;
		*)
			printf '[ajo] [error] contain-apps: the boundary drifted for %s\n' \
				"$name" >&2
			sweep_failed=yes
			failure_reason=boundary_did_not_land
			continue
			;;
	esac
	# Contained, but its pasta is gone: it runs without its loopback port.
	sweep_failed=yes
	failure_reason=network_helper_lost
	restart_status=0
	restart "$name" || restart_status=$?
	case $restart_status in
		0)
			record "contain-apps: restarted $name, which lost its network helper"
			contained=$((contained + 1))
			;;
		4) contained=$((contained + 1)) ;;
		3) record "[error] contain-apps: $name lost its network helper; the deployment lock is held, so the next sweep restarts it" ;;
		*) record "[error] contain-apps: $name lost its network helper and did not restart" ;;
	esac
done <<EOF
$containers
EOF
if [ -n "$sweep_failed" ]; then
	outcome failed "$failure_reason" "$contained"
	exit 1
fi
outcome ok '' "$contained"
