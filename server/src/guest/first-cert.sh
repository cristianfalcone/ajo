#!/bin/sh
# Root's crontab runs this every minute. Until the host holds its own
# certificate it runs the 15-minute renewal hook, which requests a name only
# once it reaches this host and outside the name's backoff. The first
# certificate then follows DNS within a minute, with no operator step. A run
# still in progress skips the next ones instead of queueing them behind the
# ingress lock.
set -u
first_name=$(/bin/busybox cat /etc/hostname) && [ -n "$first_name" ] || exit 1
if [ -s "/etc/ssl/ajo/$first_name.pem" ] && [ -s "/etc/ssl/ajo/$first_name.key" ]; then
	exit 0
fi
exec /bin/busybox flock -n /run/ajo-first-cert.lock /etc/periodic/15min/ajo-renew-cert
