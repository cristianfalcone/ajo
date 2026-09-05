#!/sbin/openrc-run

description="Establish Ajo host identity and Owner access"
command="/usr/local/libexec/ajo/first-boot"

depend() {
	# net is a hard dependency: IMDS supplies the Owner key, so a boot without
	# a lease must wait rather than reach access-ready with no key installed.
	need root dev localmount net
	before sshd
}

start() {
	ebegin "$description"
	"$command"
	start_status=$?
	eend "$start_status"
	return "$start_status"
}
