#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# app-launch <app> <image-ref> [--ops]
# app-launch --resume <app>
#
# Runs as the operator (rootless podman state is theirs). Every flag here is
# a decision with a test somewhere: loopback publish (a bare -p is the open
# internet), the read-only state mount, the App's own data leaf, the pinned
# k8s-file log with its size cap, the hardening set, and 8080 -- the exact
# port the baked vhost proxies to. --ops adds the typed-channel capability,
# a caller assertion, never a default. --resume starts the existing container:
# creation-time settings stay in its stored OCI config, but its fresh runtime
# init still needs a caller inside the delegated App subtree.
set -eu
LC_ALL=C
export LC_ALL
cd /

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh

fail() { printf '[ajo] [error] app-launch: %s\n' "$*" >&2; exit 1; }
# Root places this one-shot launcher inside the bounded App parent before
# podman can execute tenant code. The explicit OCI parent independently makes
# a missing seed fail closed when crun tries to place the blocked init process.
enter() {
	enter_boundary "$(cgroup_of "$app")/.launcher" prepare "$app" ||
		fail "cannot enter the launch boundary for $app"
}

if [ "${1-}" = --resume ]; then
	app=${2:?usage: app-launch --resume <app>}
	app_name "$app" || fail 'refusing an invalid app name'
	enter
	podman start "$app" >/dev/null || fail "podman could not start $app"
	# A resumed container that does not verify is stopped by the boundary,
	# unless only its network helper is missing: contain-apps restarts that.
	doas /usr/local/libexec/ajo/app-boundary verify "$app" ||
		fail "launch boundary did not verify for $app"
	exit 0
fi

app=${1:?usage: app-launch <app> <image-ref> [--ops]}
image=${2:?usage: app-launch <app> <image-ref> [--ops]}
app_name "$app" || fail 'refusing an invalid app name'
case $image in
	'' | *[!A-Za-z0-9:/._@-]*) fail 'refusing an invalid image reference' ;;
esac

# shellcheck source=app-env.sh
. /usr/local/libexec/ajo/app-env

ops_mount=
state_mount='--mount type=bind,src=/var/lib/ajo-state,dst=/ajo/state,ro=true '
data_mount="--mount type=bind,src=/var/lib/ajo-data/$app,dst=/ajo/data "
if [ "${3-}" = --ops ]; then
	# Only the request spool is writable by the mapped App uid; receipts and
	# configuration views are read-only leaves. Private host state, journals
	# and rollback copies are never part of an operations mount.
	podman unshare chown 1000:1000 /var/lib/ajo-ops/config/requests
	podman unshare chmod 0700 /var/lib/ajo-ops/config/requests
	ops_mount="--mount type=bind,src=/var/lib/ajo-ops/requests,dst=/ajo/ops/requests --mount type=bind,src=/var/lib/ajo-ops/results,dst=/ajo/ops/results,ro=true --mount type=bind,src=/var/lib/ajo-ops/config/requests,dst=/ajo/ops/config/requests --mount type=bind,src=/var/lib/ajo-ops/config/views,dst=/ajo/ops/config/views,ro=true --mount type=bind,src=/var/lib/ajo-logs,dst=/ajo/logs,ro=true "
fi

# An App's secrets arrive as an env file the HOST owns: /var/lib/ajo-env/
# <app>.env, mode 0600, written through a private host transaction or SSH — never
# baked into an image, never crossing the typed channel or a projection.
# A deployment writes it with a generated APP_SECRET when it has none
# (app-env). Present but wrong-shaped is refusal, never a launch running
# without the secrets it was given.
env_file=/var/lib/ajo-env/$app.env
env_flag=
if [ -e "$env_file" ] || [ -L "$env_file" ]; then
	if [ -L "$env_file" ] || [ ! -f "$env_file" ]; then
		fail "the env file for $app is not a regular file"
	fi
	case $(/bin/busybox stat -c %u:%g:%a:%h "$env_file") in
		1000:1000:600:1) ;;
		*) fail "the env file for $app must be mode 0600" ;;
	esac
	env_flag="--env-file $env_file "
fi

# The label ties the container to the recorded environment revision it runs.
revision_flag=
if ! env_open || ! revision=$(env_revision "$app"); then
	fail "cannot read the private configuration revision for $app"
fi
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
case $app in
	admin) platform_env="${platform_env}--env TRUST_PROXY=true " ;;
esac

# The App's loopback port comes from the registry, and only from there: one
# authority, so no caller — deploy, the ops agent's activate — can hand a
# container someone else's port. Inside the container every App listens on
# 8080; the claimed port is the host-side face of it. No claim, no launch:
# deploy claims before it ever calls here.
port=$(port_of "$app" 2>/dev/null) || fail "no claimed port for $app"

enter
# shellcheck disable=SC2086
container_id=$(podman run -d --name "$app" \
	$env_flag$revision_flag$platform_env$origin_mount$ops_mount$state_mount$data_mount--log-driver k8s-file \
	--log-opt "path=/var/lib/ajo-logs/$app/ctr.log" \
	--log-opt max-size=4mb \
	--cap-drop=ALL --security-opt=no-new-privileges \
	--read-only --tmpfs /tmp:size=8m \
	--cgroups=no-conmon --cgroup-parent="$(cgroup_of "$app")" \
	--restart=always \
	-p "127.0.0.1:$port:8080" \
	"$image") || fail "podman could not create $app"
if ! doas /usr/local/libexec/ajo/app-boundary verify "$app"; then
	if podman container exists "$app" 2>/dev/null &&
		! podman rm -f "$app" >/dev/null 2>&1
	then
		fail "verification failed and $app could not be removed"
	fi
	if podman container exists "$app" 2>/dev/null; then
		fail "verification failed and $app still exists"
	fi
	fail "launch boundary did not verify for $app; removed"
fi
printf '%s\n' "$container_id"
