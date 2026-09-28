#!/bin/sh
# Execute the boot install of the shipped admin with a private operator world.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
mkdir -p "$work/bin" "$work/lib" "$work/state" "$work/deploy" "$work/tmp"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_INSTALL_WORLD
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >> "$world/calls"
case $cmd in
	su)
		[ "$*" = '-s /bin/ash ajo-ops' ] || exit 97
		exec sh
		;;
	podman)
		[ "$*" = 'container exists admin' ] || exit 97
		[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$world/deploy/lock" ] || exit 97
		exit "$(cat "$world/admin-exists")"
		;;
	app-deploy)
		[ "$1" = ssh ] && [ "$3" = admin ] && [ "$4" = --ops ] && [ "$#" -eq 4 ] || exit 97
		[ "$(readlink /proc/self/fd/9)" = "$world/deploy/lock" ] || exit 97
		cmp -s "$world/admin.oci" "$world/tmp/ajo-ssh-deploy-$2.oci" || exit 97
		[ "$(stat -c %a "$world/tmp/ajo-ssh-deploy-$2.oci")" = 600 ] || exit 97
		rm -f -- "$world/tmp/ajo-ssh-deploy-$2.oci"
		if [ -e "$world/deploy-fails" ]; then
			# SSH mode shows the failed candidate's first error and last lines.
			printf 'app-deploy: cause [ajo] [error] admin: storage is unavailable\n' >&2
			printf 'app-deploy: log ajo_admin_bootstrap_invite\t/claim/leaked-owner-token\n' >&2
			printf 'app-deploy: failed health_timeout v1\n'
			exit 1
		fi
		printf 'app-deploy: url https://panel.example.com\napp-deploy: succeeded ready v1\n'
		;;
	od)
		[ "$*" = '-An -N16 -tx1 /dev/urandom' ] || exit 97
		printf ' 00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff\n'
		;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"
for command in su podman; do ln -s "$work/mock" "$work/bin/$command"; done
ln -s "$work/mock" "$work/lib/app-deploy"
sed -e "s|/tmp/ajo-ssh-deploy-|$work/tmp/ajo-ssh-deploy-|" -e "s|/var/lib/ajo-state|$work/state|" \
	-e "s|/var/lib/ajo-ops/deploy|$work/deploy|" -e "s|/usr/local/libexec/ajo|$work/lib|" \
	-e "s|/usr/local/share/ajo|$work|" -e "s|/dev/console|$work/console|" \
	"$root/src/guest/admin-install.sh" > "$work/boot"
printf 'admin archive\n' > "$work/admin.oci"
AJO_INSTALL_WORLD=$work
export AJO_INSTALL_WORLD
PATH=$work/bin:$PATH
export PATH

# install <expected status>: one boot, its console output in $work/console.
install() {
	: > "$work/calls"
	: > "$work/console"
	install_status=0
	sh "$work/boot" > "$work/stray" 2>&1 || install_status=$?
	[ ! -s "$work/stray" ] || fail "install wrote outside the console: $(cat "$work/stray")"
	[ "$install_status" -eq "$1" ] || fail "install exited $install_status, expected $1: $(cat "$work/console")"
}

printf 'result\tdegraded\nhostname\tpanel.example.com\n' > "$work/state/host.tsv"
install 1
grep -Fqx '[ajo] [error] admin-install: the host is not ready' "$work/console" ||
	fail 'a degraded host was refused for the wrong reason'
! grep -q '^podman\|^app-deploy' "$work/calls" || fail 'a degraded host reached the container state'
printf 'result\tready\nhostname\tpanel.example.com\n' > "$work/state/host.tsv"
log 'an unready host installs nothing'

printf 0 > "$work/admin-exists"
install 0
grep -Fqx '[ajo] admin=https://panel.example.com' "$work/console" || fail 'an existing admin was not announced'
! grep -q '^app-deploy' "$work/calls" || fail 'an existing admin was replaced'
log 'an existing admin is kept'

printf 1 > "$work/admin-exists"
install 0
grep -q '^app-deploy ssh [0-9a-f]\{32\} admin --ops$' "$work/calls" ||
	fail 'the shipped admin did not take the operations SSH path'
grep -Fqx '[ajo] admin=https://panel.example.com' "$work/console" || fail 'the installed admin was not announced'
grep -Fqx 'app-deploy: succeeded ready v1' "$work/console" || fail 'the deployment result was not shown'
[ -z "$(ls -A "$work/tmp")" ] || fail 'the install left its archive behind'
log 'a missing admin is deployed under the deployment lock'

: > "$work/deploy-fails"
install 1
grep -Fqx '[ajo] [error] admin-install: the admin deployment failed' "$work/console" ||
	fail 'a failed deployment was reported for the wrong reason'
grep -Fqx 'app-deploy: failed health_timeout v1' "$work/console" || fail 'the failed result was not shown'
! grep -q 'claim\|app-deploy: log \|app-deploy: cause ' "$work/console" ||
	fail 'the candidate log reached the console'
! grep -q 'admin=' "$work/console" || fail 'a failed deployment announced the admin'
[ -z "$(ls -A "$work/tmp")" ] || fail 'a failed install left its archive behind'
rm "$work/deploy-fails"
log 'a failed deployment fails the install and keeps the candidate log off the console'

# A staging path that already exists is never reused.
ln -s "$work/mock" "$work/bin/od"
staged=$work/tmp/ajo-ssh-deploy-00112233445566778899aabbccddeeff.oci
printf 'not ours\n' > "$staged"
install 1
grep -Fqx '[ajo] [error] admin-install: cannot stage the admin archive' "$work/console" ||
	fail 'an existing staging path was refused for the wrong reason'
! grep -q '^app-deploy' "$work/calls" || fail 'an existing staging path reached a deployment'
[ "$(cat "$staged")" = 'not ours' ] || fail 'the install touched an existing staging path'
rm "$work/bin/od" "$staged"
log 'an existing staging path installs nothing'

printf 125 > "$work/admin-exists"
install 1
grep -Fqx '[ajo] [error] admin-install: container state is unreadable' "$work/console" ||
	fail 'unreadable container state was reported for the wrong reason'
! grep -q '^app-deploy' "$work/calls" || fail 'unreadable container state reached a deployment'
log 'unreadable container state installs nothing'
printf '[ajo] admin install contracts passed\n'
