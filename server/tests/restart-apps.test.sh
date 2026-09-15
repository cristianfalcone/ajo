#!/bin/sh
# Execute the boot entry point with a private operator/Podman boundary.
set -eu
export LC_ALL=C
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
fail() { printf '[ajo] [error] restart-apps test: %s\n' "$*" >&2; exit 1; }
umask 077
work=$(mktemp -d /tmp/ajo-restart-test.XXXXXX)
cleanup() {
	[ -z "${child-}" ] || kill "$child" 2>/dev/null || true
	case $work in /tmp/ajo-restart-test.*) rm -rf -- "$work" ;; *) return 1 ;; esac
}
trap cleanup EXIT
mkdir -p "$work/bin" "$work/lib" "$work/state"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_RESTART_WORLD
cmd=${0##*/}
printf '%s\n' "$cmd" >> "$world/calls"
case $cmd in
	su)
		[ "$*" = '-s /bin/ash ajo-ops' ] || exit 97
		exec sh
		;;
	app-deploy)
		[ "$*" = recover ] && [ "$(readlink /proc/self/fd/9)" = "$world/state/lock" ] || exit 97
		[ ! -e "$world/recovery-fails" ] || exit 1
		: > "$world/recovered"
		;;
	podman)
		[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$world/state/lock" ] || exit 97
		[ -f "$world/recovered" ] || exit 97
		[ "$*" = "ps -a --filter restart-policy=always --format {{.Names}}" ] || exit 97
		printf 'demo\nother\n'
		;;
	app-resume)
		[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$world/state/lock" ] || exit 97
		[ -f "$world/recovered" ] || exit 97
		case $1 in demo | other) ;; *) exit 97 ;; esac
		printf '%s\n' "$1" >> "$world/resumed"
		;;
	app-env)
		[ "$1" = project ] || exit 97
		case $2 in demo | other) ;; *) exit 97 ;; esac
		[ "$(readlink /proc/self/fd/9)" = "$world/state/lock" ] || exit 97
		[ -f "$world/recovered" ] || exit 97
		printf '%s\n' "$2" >> "$world/projected"
		;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"
for command in su podman; do ln -s "$work/mock" "$work/bin/$command"; done
for command in app-deploy app-resume app-env; do ln -s "$work/mock" "$work/lib/$command"; done
sed -e "s|/var/lib/ajo-ops/deploy|$work/state|g" -e "s|/usr/local/libexec/ajo|$work/lib|g" \
	"$here/../src/guest/restart-apps.sh" > "$work/boot"
AJO_RESTART_WORLD=$work
export AJO_RESTART_WORLD
PATH=$work/bin:$PATH
export PATH
: > "$work/recovery-fails"
if sh "$work/boot"; then fail 'boot continued after failed recovery'; fi
[ ! -e "$work/resumed" ] || fail 'boot resumed before environment recovery'
! grep -q '^podman$' "$work/calls" || fail 'boot enumerated Apps before recovery'
rm "$work/recovery-fails"
exec 8> "$work/state/lock"
flock 8
sh "$work/boot" 8>&- > "$work/out" 2> "$work/err" &
child=$!
sleep 0.1
[ ! -e "$work/recovered" ] || fail 'boot bypassed deployment lock'
flock -u 8
wait "$child" || fail 'boot failed after lock released'
child=
printf 'demo\nother\n' > "$work/expected"
cmp -s "$work/resumed" "$work/expected" || fail 'boot did not resume the always set'
printf 'demo\nother\n' > "$work/expected-projected"
cmp -s "$work/projected" "$work/expected-projected" || fail 'boot did not project ordinary App configuration'
printf '[ajo] recovery precedes boot resume and projection contracts passed\n'
