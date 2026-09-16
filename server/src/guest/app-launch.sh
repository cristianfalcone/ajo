#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# app-launch <app> <image-ref> [--ops | --bkp] [--unverified]
#
# Runs as the operator (rootless podman state is theirs). Every flag here is
# a decision with a test somewhere: loopback publish (a bare -p is the open
# internet), the read-only state mount, the App's own data leaf, the pinned
# k8s-file log with its size cap, the hardening set, and 8080 -- the exact
# port the baked vhost proxies to. --ops adds the typed-channel capability;
# --bkp replaces the tenant mounts with the backup coordinator's three
# windows. Both are caller assertions, never defaults.
set -eu
LC_ALL=C
export LC_ALL

hold_name() {
	case $1 in
		*.ajo-legacy-*) hold_suffix=${1##*.ajo-legacy-} ;;
		*) return 1 ;;
	esac
	[ "${#hold_suffix}" -eq 32 ] || return 1
	case $hold_suffix in *[!0-9a-f]*) return 1 ;; esac
}

app=${1:?usage: app-launch <app> <image-ref> [--ops | --bkp] [--unverified]}
image=${2:?usage: app-launch <app> <image-ref> [--ops | --bkp] [--unverified]}

hold_name "$app" && { printf 'app-launch: refusing an invalid app name\n' >&2; exit 1; }
case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'app-launch: refusing an invalid app name\n' >&2
		exit 1
		;;
esac
case $image in
	'' | *[!A-Za-z0-9:/._@-]*)
		printf 'app-launch: refusing an invalid image reference\n' >&2
		exit 1
		;;
esac

if [ "$#" -gt 4 ]; then
	printf 'app-launch: takes one optional capability and verification flag\n' >&2
	exit 1
fi

ops=false
bkp=false
verified=true
for launch_flag in "${3-}" "${4-}"; do
	case $launch_flag in
		'') ;;
		--unverified)
			[ "$verified" = true ] || { printf 'app-launch: duplicate verification flag\n' >&2; exit 1; }
			verified=false
			;;
		--ops)
			[ "$ops" = false ] || { printf 'app-launch: duplicate capability flag\n' >&2; exit 1; }
			ops=true
			;;
		--bkp)
			[ "$bkp" = false ] || { printf 'app-launch: duplicate capability flag\n' >&2; exit 1; }
			bkp=true
			;;
		*) printf 'app-launch: invalid optional flag\n' >&2; exit 1 ;;
	esac
done
if [ "$ops" = true ] && [ "$bkp" = true ]; then
	printf 'app-launch: capability flags are mutually exclusive\n' >&2
	exit 1
fi

ops_mount=
bkp_mount=
state_mount='--mount type=bind,src=/var/lib/ajo-state,dst=/ajo/state,ro=true '
data_mount="--mount type=bind,src=/var/lib/ajo-data/$app,dst=/ajo/data "
if [ "$ops" = true ]; then
	# Only this leaf is writable by the mapped App uid. Private host state
	# and rollback copies are never part of an operations mount.
	podman unshare chown 1000:1000 /var/lib/ajo-ops/config/requests
	podman unshare chmod 0700 /var/lib/ajo-ops/config/requests
	ops_mount="--mount type=bind,src=/var/lib/ajo-ops/requests,dst=/ajo/ops/requests --mount type=bind,src=/var/lib/ajo-ops/deploy/results,dst=/ajo/ops/deploy,ro=true --mount type=bind,src=/var/lib/ajo-ops/domains/results,dst=/ajo/ops/domains,ro=true --mount type=bind,src=/var/lib/ajo-ops/config/requests,dst=/ajo/ops/config/requests --mount type=bind,src=/var/lib/ajo-ops/config/views,dst=/ajo/ops/config/views,ro=true --mount type=bind,src=/var/lib/ajo-ops/config/results,dst=/ajo/ops/config/results,ro=true --mount type=bind,src=/var/lib/ajo-logs,dst=/ajo/logs,ro=true "
elif [ "$bkp" = true ]; then
	# The whole data tree, writable: a SQLite reader materializes the WAL
	# index sidecars, and a cleanly closed database has none to read.
	bkp_mount='--mount type=bind,src=/var/lib/ajo-data,dst=/ajo/data --mount type=bind,src=/var/lib/ajo-bkp,dst=/ajo/bkp --mount type=bind,src=/var/lib/ajo-state/bkp,dst=/ajo/state/bkp '
	state_mount=
	data_mount=
fi

# An App's secrets arrive as an env file the HOST owns: /var/lib/ajo-env/
# <app>.env, mode 0600, written through a private host transaction or SSH — never
# baked into an image, never crossing the typed channel or a projection.
# Absent is the normal case (most Apps need none); present but wrong-shaped
# is refusal, never a launch running without the secrets it was given.
env_file=/var/lib/ajo-env/$app.env
env_flag=
if [ -e "$env_file" ] || [ -L "$env_file" ]; then
	if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
		printf 'app-launch: the env file for %s is not a regular file\n' "$app" >&2
		exit 1
	fi
	case $(/bin/busybox stat -c %u:%g:%a:%h "$env_file") in
		1000:1000:600:1) ;;
		*)
			printf 'app-launch: the env file for %s must be mode 0600\n' "$app" >&2
			exit 1
			;;
	esac
	env_flag="--env-file $env_file "
fi

revision=
revision_flag=
if [ "$verified" = true ]; then revision=$(/usr/local/libexec/ajo/app-env revision "$app") || exit 1; fi
if [ -n "$revision" ]; then
	case $revision in *[!0-9a-f]*) exit 1 ;; esac
	[ "${#revision}" -eq 32 ] || exit 1
	revision_flag="--label io.ajo.config-revision=$revision "
fi

# TRUST_PROXY belongs to the sealed admin deployment, not to an editable App
# env file. Its published port is loopback-only and every nginx proxy block
# overwrites X-Forwarded-For with its socket peer, so no network client can
# supply the address ajo-kit trusts. A direct SSH tunnel is the trusted
# operator boundary.
origin_mount=
platform_env=
if [ "$bkp" = false ]; then
	origin_default=$(doas /usr/local/libexec/ajo/app-domain origins "$app") || exit 1
	origin_mount="--mount type=bind,src=/var/lib/ajo-origins/$app,dst=/ajo/origin,ro=true "
	platform_env='--env AJO_ORIGINS_FILE=/ajo/origin/origins.json '
	origin_configured=0
	if [ -n "$env_flag" ]; then
		origin_configured=$(/bin/busybox awk 'index($0, "APP_URL=") == 1 { count++ } END { if (count > 1) exit 1; print count + 0 }' "$env_file") || exit 1
	fi
	if [ "$origin_configured" = 0 ]; then
		platform_env="${platform_env}--env APP_URL=$origin_default "
	fi
fi
case $app in
	admin) platform_env="${platform_env}--env TRUST_PROXY=true " ;;
esac

# The App's loopback port comes from the registry, and only from there: one
# authority, so no caller — deploy, the ops agent's activate — can hand a
# container someone else's port. Inside the container every App listens on
# 8080; the claimed port is the host-side face of it. No claim, no launch:
# deploy claims before it ever calls here.
port=$(awk -F '\t' -v app="$app" \
	'$1 == "port" && $2 == app { print $3 }' \
	/var/lib/ajo-state/ports/ports.tsv 2>/dev/null) || port=
case $port in
	80[8-9][0-9]) ;;
	*)
		printf 'app-launch: no claimed port for %s\n' "$app" >&2
		exit 1
		;;
esac

# Root places this one-shot launcher inside the bounded App parent before
# podman can execute tenant code. The explicit OCI parent independently makes
# a missing seed fail closed when crun tries to place the blocked init process.
if ! doas /usr/local/libexec/ajo/app-boundary prepare "$app" "$$"; then
	printf 'app-launch: cannot prepare the launch boundary for %s\n' "$app" >&2
	exit 1
fi
if ! /bin/busybox awk -F: -v expected="/ajo/$app/.launcher" '
	$1 == "0" && $2 == "" && $3 == expected { found++ }
	END { exit found == 1 ? 0 : 1 }
' /proc/self/cgroup; then
	printf 'app-launch: launcher membership did not land for %s\n' "$app" >&2
	exit 1
fi

# shellcheck disable=SC2086
if container_id=$(podman run -d --name "$app" \
	$env_flag$revision_flag$platform_env$origin_mount$ops_mount$bkp_mount$state_mount$data_mount--log-driver k8s-file \
	--log-opt "path=/var/lib/ajo-logs/$app/ctr.log" \
	--log-opt max-size=4mb \
	--cap-drop=ALL --security-opt=no-new-privileges \
	--read-only --tmpfs /tmp:size=8m \
	--cgroups=no-conmon --cgroup-parent="/ajo/$app" \
	--restart=always \
	-p "127.0.0.1:$port:8080" \
	"$image")
then
	:
else
	printf 'app-launch: podman could not create %s\n' "$app" >&2
	exit 1
fi
if ! doas /usr/local/libexec/ajo/app-boundary verify "$app"; then
	if podman container exists "$app" 2>/dev/null &&
		! podman rm -f "$app" >/dev/null 2>&1
	then
		printf 'app-launch: verification failed and %s could not be removed\n' \
			"$app" >&2
		exit 1
	fi
	if podman container exists "$app" 2>/dev/null; then
		printf 'app-launch: verification failed and %s still exists\n' "$app" >&2
		exit 1
	fi
	printf 'app-launch: launch boundary did not verify for %s; removed\n' "$app" >&2
	exit 1
fi
printf '%s\n' "$container_id"
