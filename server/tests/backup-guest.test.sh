#!/bin/sh
# Backup and containment guest scripts against stub su, podman, app-boundary
# and a busybox that fakes only cgroupfs and ownership.
set -eu
export LC_ALL=C
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
fail() { printf '[ajo] [error] backup-guest test: %s\n' "$*" >&2; exit 1; }
umask 077
work=$(mktemp -d /tmp/ajo-backup-guest-test.XXXXXX)
children=
cleanup() {
	for child in $children; do kill "$child" 2>/dev/null || true; done
	case $work in /tmp/ajo-backup-guest-test.*) rm -rf -- "$work" ;; *) return 1 ;; esac
}
trap cleanup EXIT
mkdir -p "$work/bin" "$work/lib" "$work/var/ajo-ops/deploy" "$work/var/ajo-data" \
	"$work/var/ajo-backups" "$work/var/ajo-env" "$work/var/ajo-bkp" \
	"$work/var/ajo-state/bkp" "$work/cgroup/ajo"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_BACKUP_WORLD
case ${0##*/} in
	busybox)
		case $1 in
			su) shift; exec su "$@" ;;
			chown) exit 0 ;;
			rmdir) case $2 in "$world"/cgroup/*) exec /bin/busybox rm -rf -- "$2" ;; esac ;;
			cat) case ${2-} in */cgroup.procs) exit 0 ;; esac ;;
			rm) [ ! -e "$world/retention-fails" ] || case $* in *.sha256*) exit 1 ;; esac ;;
		esac
		exec /bin/busybox "$@"
		;;
	su)
		[ "$1 $2 $3 $4" = '-s /bin/ash ajo-ops -c' ] || exit 97
		exec sh -c "$5"
		;;
	app-boundary)
		printf '%s\n' "$*" >> "$world/boundary"
		case $1 in
			floor)
				# Counts the checks made while the deployment lock is held.
				flock -n "$world/var/ajo-ops/deploy/lock" true 2>/dev/null ||
					printf x >> "$world/locked-floors"
				exit 0
				;;
			verify) ! grep -Fqx "$2" "$world/drift" 2>/dev/null ;;
			*) exit 97 ;;
		esac
		;;
	podman)
		case $* in
			'ps --no-trunc --format {{.ID}} {{.Names}}') cat "$world/containers" ;;
			'stop --time 5 '*) printf '%s\n' "$*" >> "$world/stopped" ;;
			'ps --format {{.Names}}')
				printf x >> "$world/listings"
				if [ "$(wc -c < "$world/listings")" -eq 1 ] && [ -f "$world/first-listing" ]; then
					cat "$world/first-listing"
				else
					cat "$world/running"
				fi
				;;
			'unshare tar '*)
				shift 2
				[ ! -e "$world/tar-fails" ] || { : > "$2"; exit 1; }
				for app do :; done
				freeze=$world/cgroup/ajo/$app/cgroup.freeze
				start=$(cat "$freeze")
				/bin/busybox tar "$@"
				: > "$world/tar-started"
				if mkdir "$world/slow" 2>/dev/null; then sleep 1; else sleep 0.1; fi
				printf '%s %s %s\n' "$app" "$start" "$(cat "$freeze")" >> "$world/tars"
				;;
			'run '*) printf '%s\n' "$@" > "$world/connect-argv" ;;
			*) exit 97 ;;
		esac
		;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"
for command in busybox su podman; do ln -s "$work/mock" "$work/bin/$command"; done
ln -s "$work/mock" "$work/lib/app-boundary"
for script in backup-apps backup-connect backup-kit contain-apps; do
	sed -e 's|/bin/busybox |busybox |g' -e 's|/usr/bin/podman|podman|' \
		-e "s|/usr/local/libexec/ajo|$work/lib|g" -e "s|/var/lib/|$work/var/|g" \
		-e "s|/sys/fs/cgroup|$work/cgroup|g" "$here/../src/guest/$script.sh" > "$work/$script"
done
AJO_BACKUP_WORLD=$work
PATH=$work/bin:$PATH
export AJO_BACKUP_WORLD PATH
field() { awk -F '\t' -v key="$2" '$1 == key { print $2 }' "$1"; }

# contain-apps: the ceremony name is skipped exactly, drift still reaches the
# boundary and a name outside the App grammar is stopped by its full ID.
hex() { printf "%064d" 0 | tr 0 "$1"; }
contain_state=$work/var/ajo-state/contain/last.tsv
printf '%s ajo_bkp_connect\n%s web\n' "$(hex a)" "$(hex b)" > "$work/containers"
sh "$work/contain-apps" || fail 'contain-apps failed beside the connect ceremony'
[ "$(cat "$work/boundary")" = 'verify web' ] || fail 'contain-apps did not skip exactly the connect ceremony'
[ "$(field "$contain_state" result) $(field "$contain_state" contained)" = 'ok 1' ] ||
	fail 'contain-apps did not publish the clean sweep'
printf '%s drifty\n' "$(hex c)" > "$work/containers"
printf 'drifty\n' > "$work/drift"
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted drift'; fi
grep -Fqx 'verify drifty' "$work/boundary" || fail 'a drifting App skipped its boundary verification'
[ "$(field "$contain_state" reason)" = boundary_did_not_land ] || fail 'drift was not published'
printf '%s rogue_name\n' "$(hex d)" > "$work/containers"
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted a name outside the App grammar'; fi
[ "$(cat "$work/stopped")" = "stop --time 5 $(hex d)" ] || fail 'contain-apps did not stop the stray by its ID'
[ "$(field "$contain_state" result) $(field "$contain_state" reason)" = 'failed container_name_invalid' ] ||
	fail 'the stopped stray was not published as a failed sweep'

# backup-connect runs only the reserved coordinator image and never pulls.
printf 'AJO_BKP_CLIENT_ID=id\nAJO_BKP_CLIENT_SECRET=secret\n' > "$work/var/ajo-env/bkp.env"
for image in localhost/app:1 localhost/bkp:latest localhost/bkp:v0 localhost/bkp:v1234567890123 \
	localhost/web:v1700000000 docker.io/x/bkp:v1; do
	if sh "$work/backup-connect" "$image" 2>/dev/null; then fail "backup-connect accepted $image"; fi
done
[ ! -e "$work/connect-argv" ] || fail 'a refused image reached podman'
sh "$work/backup-connect" localhost/bkp:v1700000000 || fail 'backup-connect refused the coordinator image'
grep -Fqx -- --pull=never "$work/connect-argv" || fail 'backup-connect may pull a missing tag'
grep -A1 -Fx -- --name "$work/connect-argv" | grep -Fqx ajo_bkp_connect ||
	fail 'the ceremony is not named for the containment skip'
[ "$(tail -n 2 "$work/connect-argv" | tr '\n' ' ')" = 'localhost/bkp:v1700000000 /connect ' ] ||
	fail 'backup-connect did not run the named image'

# backup-kit: one snapshot per source, the recipient bound to the coordinator,
# nothing printed unless every check passes and stdout is private.
recipient=age1testrecipient
fingerprint=$(printf '%s' "$recipient" | sha256sum | cut -d' ' -f1)
drive=$work/var/ajo-bkp/drive.tsv
env_file=$work/var/ajo-env/bkp.env
printf 'ajo.bkp.drive/v1\nclient_id\tcid\nclient_secret\tcsecret\nrefresh_token\trtoken\npermission_id\tperm\nroot_id\troot\n' > "$drive"
printf 'ajo.bkp.state/v1\nresult\tdegraded\nwriter_public_key_ed25519\twkey\nage_recipient_fingerprint\t%s\nsource\tapp\tfile\n' \
	"$fingerprint" > "$work/var/ajo-state/bkp/last.tsv"
printf 'AJO_BKP_RECIPIENT=%s\n' "$recipient" > "$env_file"
printf 'ajo.bkp.kit/v1\nclient_id\tcid\nclient_secret\tcsecret\npermission_id\tperm\nroot_id\troot\nwriter_public_key_ed25519\twkey\nage_recipient\t%s\n' \
	"$recipient" > "$work/kit-expected"
kit_refused() {
	rm -f "$work/refused"
	if sh "$work/backup-kit" > "$work/refused" 2> "$work/kit-err"; then fail "backup-kit printed $1"; fi
	[ ! -s "$work/refused" ] || fail "backup-kit wrote part of $1"
}
{ sh "$work/backup-kit" 2>/dev/null; echo "$?" > "$work/kit-status"; } | cat > "$work/kit"
[ "$(cat "$work/kit-status")" = 0 ] || fail 'backup-kit refused a pipe'
cmp -s "$work/kit" "$work/kit-expected" || fail 'backup-kit printed a different kit to a pipe'
: > "$work/kit"
sh "$work/backup-kit" > "$work/kit" 2>/dev/null || fail 'backup-kit refused a private file'
cmp -s "$work/kit" "$work/kit-expected" || fail 'backup-kit printed a different kit to a private file'
chmod 0644 "$work/kit"
if sh "$work/backup-kit" > "$work/kit" 2>/dev/null; then fail 'backup-kit printed to a 0644 file'; fi
[ ! -s "$work/kit" ] || fail 'backup-kit wrote secrets into a 0644 file'
printf 'AJO_BKP_RECIPIENT=%s\n' "$recipient" >> "$env_file"
kit_refused 'a duplicated recipient'
printf 'AJO_BKP_RECIPIENT=age1otherrecipient\n' > "$env_file"
kit_refused 'a recipient the coordinator does not use'
grep -Fq 'restart the coordinator or restore the recipient' "$work/kit-err" || fail 'the recipient refusal names no remedy'
printf 'AJO_BKP_RECIPIENT=%s\n' "$recipient" > "$env_file"
sed -i 1d "$drive"
kit_refused 'a drive record without its schema'

# backup-apps: each App's running state is read under the deployment lock,
# and only one capture runs at a time.
printf 'memory cpu\n' > "$work/cgroup/cgroup.controllers"
for app in a b; do
	mkdir -p "$work/var/ajo-data/$app" "$work/cgroup/ajo/$app"
	printf '%s\n' "$app" > "$work/var/ajo-data/$app/data.db"
	printf '0\n' > "$work/cgroup/ajo/$app/cgroup.freeze"
done
backup_state=$work/var/ajo-state/backup/last.tsv
mkdir -p "$work/var/ajo-backups/a" "$work/slow"
printf 'outside\n' > "$work/outside"
: > "$work/var/ajo-backups/a/.partial.4242.tar.gz"
ln -s "$work/outside" "$work/var/ajo-backups/a/.partial.4343.tar.gz"
: > "$work/first-listing"
printf 'b\n' > "$work/running"
sh "$work/backup-apps" || fail 'backup-apps failed'
[ "$(cat "$work/locked-floors")" = xx ] || fail 'a leaf checked the host reserve outside the deployment lock'
[ "$(field "$backup_state" result)" = ok ] || fail 'backup-apps did not publish success'
grep -Fqx 'b 1 1' "$work/tars" || fail 'an App started after an earlier listing was archived live'
grep -Fqx 'a 0 0' "$work/tars" || fail 'a stopped App was frozen'
for partial in "$work"/var/ajo-backups/a/.partial.*; do
	[ ! -e "$partial" ] && [ ! -L "$partial" ] || fail "a stale partial survived: $partial"
done
[ -f "$work/outside" ] || fail 'partial cleanup followed a symlink'

rm -f "$work/first-listing" "$work/tars"
printf 'a\nb\n' > "$work/running"
exec 8> "$work/var/ajo-ops/deploy/lock"
flock 8
sh "$work/backup-apps" 8>&- &
children=$!
sleep 0.5
if [ -e "$work/tars" ] || [ "$(cat "$work/cgroup/ajo/a/cgroup.freeze")" != 0 ]; then
	fail 'backup-apps froze an App while the deployment lock was held'
fi
flock -u 8
exec 8>&-
wait "$children" || fail 'backup-apps failed after the lock was released'
children=

rm -rf "$work/tars" "$work/slow"
sh "$work/backup-apps" & first=$!
sh "$work/backup-apps" & second=$!
children="$first $second"
wait "$first" || fail 'the first of two overlapping runs failed'
wait "$second" || fail 'the second of two overlapping runs failed'
children=
[ "$(grep -c ' 1 1$' "$work/tars")" = 4 ] || fail 'an overlapping run thawed an App under the other run'"'"'s tar'

rm -rf "$work/slow" "$work/tar-started"
sh "$work/backup-apps" 2>/dev/null & children=$!
while [ ! -e "$work/tar-started" ]; do sleep 0.05; done
kill -TERM "$children"
if wait "$children"; then fail 'an interrupted run reported success'; fi
children=
for partial in "$work"/var/ajo-backups/*/.partial.*; do
	[ ! -e "$partial" ] || fail 'an interrupted run left its partial archive'
done
[ "$(cat "$work/cgroup/ajo/a/cgroup.freeze")" = 0 ] || fail 'an interrupted run left the App frozen'

# Stale partials go before anything is written: a partial filling the quota
# cannot make every later tar fail, and an App whose data is gone keeps none.
rm -rf "$work/slow"
mkdir -p "$work/var/ajo-backups/gone"
: > "$work/var/ajo-backups/a/.partial.4444.tar.gz"
: > "$work/var/ajo-backups/gone/.partial.4545.tar.gz"
: > "$work/tar-fails"
if sh "$work/backup-apps" 2>/dev/null; then fail 'a failing tar reported success'; fi
rm -f "$work/tar-fails"
for partial in "$work"/var/ajo-backups/*/.partial.*; do
	[ ! -e "$partial" ] || fail "a stale partial survived a failing tar: $partial"
done
[ "$(field "$backup_state" reason)" = leaf_backup_failed ] || fail 'the failing tar was not published'

# A retention failure fails its App once: two rows for one App void the state.
for epoch in 1000000001 1000000002 1000000003; do
	: > "$work/var/ajo-backups/a/a-$epoch.tar.gz"
	: > "$work/var/ajo-backups/a/a-$epoch.tar.gz.sha256"
done
: > "$work/retention-fails"
if sh "$work/backup-apps" 2>/dev/null; then fail 'a failed retention reported success'; fi
rm -f "$work/retention-fails"
[ "$(awk -F '\t' '$1 == "backup" && $2 == "a" { print $6 }' "$backup_state")" = failed ] ||
	fail 'a failed retention did not leave exactly one failed row'

# The admin's transient uploads spool is neither measured nor archived: a spool
# alone past the budget still leaves the accounts database backed up.
mkdir -p "$work/var/ajo-data/admin/uploads" "$work/cgroup/ajo/admin"
printf 'accounts\n' > "$work/var/ajo-data/admin/database.sqlite"
truncate -s 600M "$work/var/ajo-data/admin/uploads/spool"
printf '0\n' > "$work/cgroup/ajo/admin/cgroup.freeze"
sh "$work/backup-apps" || fail 'an admin spool past the budget failed the sweep'
[ "$(awk -F '\t' '$1 == "backup" && $2 == "admin" { print $6 }' "$backup_state")" = ok ] ||
	fail 'the admin leaf was not archived beside its spool'
admin_archive=$(ls "$work"/var/ajo-backups/admin/admin-*.tar.gz)
tar -tzf "$admin_archive" > "$work/admin-members"
grep -Fqx admin/database.sqlite "$work/admin-members" || fail 'the admin archive lost its database'
if grep -q '^admin/uploads' "$work/admin-members"; then fail 'the admin archive holds the uploads spool'; fi
rm -rf "$work/var/ajo-data/admin"

# A lock that cannot even be opened still publishes its reason.
rm -f "$work/var/ajo-ops/deploy/lock"
mkdir "$work/var/ajo-ops/deploy/lock"
if sh "$work/backup-apps" 2>/dev/null; then fail 'backup-apps ran without the deployment lock'; fi
rmdir "$work/var/ajo-ops/deploy/lock"
[ "$(field "$backup_state" reason)" = deploy_lock_failed ] || fail 'a lock open failure was not published'
printf '[ajo] backup and containment guest contracts passed\n'
