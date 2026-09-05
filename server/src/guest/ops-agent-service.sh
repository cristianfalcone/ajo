#!/sbin/openrc-run
# OpenRC consumes these service declarations.
# shellcheck disable=SC2034

description="Typed operations agent for the admin channel"
supervisor=supervise-daemon
command="/usr/local/libexec/ajo/ops-agent"
command_user="ajo-ops:ajo-ops"

depend() {
	# Everything it touches lives under /var/lib; the network is not among
	# its needs. After first boot so cgroup controllers and the state tree are
	# proven before a typed start can reach the root helper.
	need localmount
	after ajo-first-boot
}
