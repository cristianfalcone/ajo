#!/bin/sh
# Run only inside the private user/pid/mount/network namespace made by harness.sh.
set -eu
[ "$#" -eq 4 ] || exit 2
world=$1
fake_root=$2
port=$3
entry=$4
case $entry in /coordinator | /connect) ;; *) exit 2 ;; esac
case $port in '' | *[!0-9]*) exit 2 ;; esac
[ "$port" -gt 0 ] && [ "$port" -le 65535 ] || exit 2
current_net=$(readlink /proc/self/ns/net)
if [ -z "${AJO_BKP_PARENT_NET:-}" ] || [ "$current_net" = "$AJO_BKP_PARENT_NET" ]; then
	printf '[ajo] [error] backup test helper requires a private network namespace\n' >&2
	exit 1
fi
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
export PATH="/usr/sbin:/sbin:$PATH"
ip link set lo up
ip addr add 192.0.3.1/32 dev lo
FAKE_DRIVE_ROOT="$fake_root" FAKE_DRIVE_TOKEN_SECONDS=2 \
	php -S "192.0.3.1:$port" "$here/fake-drive.php" > "$fake_root/namespace-fake.log" 2>&1 &
tries=0
until wget -q -O /dev/null "http://192.0.3.1:$port/drive/v3/about" 2>/dev/null; do
	tries=$((tries + 1))
	if [ "$tries" -ge 100 ]; then
		printf '[ajo] [error] private fake Drive did not become ready\n' >&2
		tail -n 15 "$fake_root/namespace-fake.log" >&2
		exit 1
	fi
	sleep 0.05
done
mount -o bind /dev/random "$world/dev/random"
mount -o bind /dev/urandom "$world/dev/urandom"
mount -t proc proc "$world/proc"
# As PID 1, the engine owns the lifetime of the fake server in this namespace.
exec chroot "$world" /bin/ajo-engine "$entry"
