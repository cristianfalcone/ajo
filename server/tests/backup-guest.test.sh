#!/bin/sh
# Backup, containment and launch guest scripts against stub su, doas, podman,
# the root helpers and a busybox that fakes the freezer and ownership. The stub
# app-boundary keeps the backup worker leaf and records which workers run in it.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
children=
teardown() { for child in $children; do kill "$child" 2>/dev/null || true; done; }
mkdir -p "$work/bin" "$work/lib" "$work/var/ajo-ops/deploy" "$work/var/ajo-data" \
	"$work/var/ajo-backups" "$work/var/ajo-env" "$work/var/ajo-bkp" \
	"$work/var/ajo-state/bkp" "$work/var/ajo-state/contain" "$work/var/ajo-state/backup" \
	"$work/cgroup/ajo" "$work/cgroup/ajo-backup"
: > "$work/cgroup/ajo-backup/cgroup.procs"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_BACKUP_WORLD
# alive <pid>: a live process of this world; a zombie has no environment.
alive() { { tr '\0' '\n' < "/proc/$1/environ"; } 2>/dev/null | grep -Fqx "AJO_BACKUP_WORLD=$world"; }
leaf=$world/cgroup/ajo-backup/cgroup.procs
# worker <label>: records whether this process runs in the backup leaf and the
# timeout that started it (busybox timeout execs its command in place).
worker() {
	bound=unconstrained
	if grep -qx "$$" "$leaf"; then
		bound="backup $(awk -v pid="$$" '$1 == pid { print $2, $3, $4 }' "$world/timeouts")"
	fi
	printf '%s %s\n' "$1" "$bound" >> "$world/workers"
}
case ${0##*/} in
	busybox)
		case $1 in
			su) shift; exec su "$@" ;;
			chown) exit 0 ;;
			cat)
				case ${2-} in
					# A thaw that reads back while a worker's descendant lives is recorded.
					*/cgroup.freeze)
						if [ "$(cat "$2")" = 0 ] && [ -s "$world/leftover" ] && alive "$(cat "$world/leftover")"; then
							printf '%s\n' "$2" >> "$world/thawed-early"
						fi
						;;
				esac
				;;
			timeout) printf '%s %s %s %s\n' "$$" "$2" "$3" "$4" >> "$world/timeouts" ;;
			logger)
				[ "$2 $3" = '-t contain-apps' ] || exit 97
				printf '%s\n' "$4" >> "$world/log"
				exit 0
				;;
			du) worker "du $3" ;;
			find) worker "find $2" ;;
			rm) [ ! -e "$world/retention-fails" ] || case $* in *.sha256*) exit 1 ;; esac ;;
			# Env files belong to the App user unless the test hands one to
			# root; the mode and links stay real.
			stat)
				if [ "$2 $3" = '-c %u:%g:%a:%h' ]; then
					owner=1000:1000
					[ ! -e "$world/foreign-env" ] || owner=0:0
					printf '%s:%s\n' "$owner" "$(/bin/busybox stat -c %a:%h "$4")"
					exit 0
				fi
				;;
		esac
		exec /bin/busybox "$@"
		;;
	su)
		[ "$1 $2 $3 $4" = '-s /bin/ash ajo-ops -c' ] || exit 97
		exec sh -c "$5"
		;;
	doas) exec "$@" ;;
	# The restart path records each step; its launch can be made to fail.
	app-deploy) [ "$*" = recover ] || exit 97; printf 'recover\n' >> "$world/restarts" ;;
	app-launch)
		printf '%s\n' "$*" >> "$world/restarts"
		[ ! -e "$world/launch-fails" ]
		;;
	app-domain) case $* in 'origins demo' | 'origins admin') printf 'https://%s.test\n' "$2" ;; *) exit 97 ;; esac ;;
	app-boundary)
		printf '%s\n' "$*" >> "$world/boundary"
		case $1 in
			floor)
				# Counts the checks made while the deployment lock is held.
				flock -n "$world/var/ajo-ops/deploy/lock" true 2>/dev/null ||
					printf x >> "$world/locked-floors"
				# A case lets a number of checks pass before the reserve is reached.
				if [ -e "$world/floor-passes" ]; then
					passes=$(cat "$world/floor-passes")
					[ "$passes" -gt 0 ] || exit 1
					printf '%s\n' "$((passes - 1))" > "$world/floor-passes"
				fi
				exit 0
				;;
			# A lost helper stays lost unless the case heals it after one look.
			verify)
				if grep -Fqx "$2" "$world/helper-lost" 2>/dev/null; then
					[ ! -e "$world/heals" ] || : > "$world/helper-lost"
					exit 2
				fi
				! grep -Fqx "$2" "$world/drift" 2>/dev/null
				;;
			# The worker joins the leaf itself, as the direct parent of the helper.
			backup)
				[ "$#" -eq 2 ] && [ "$2" = "$PPID" ] || exit 97
				[ ! -e "$world/join-fails" ] || exit 1
				printf '%s\n' "$2" >> "$leaf"
				;;
			# The supervisor drains the leaf from outside: every member is killed
			# before the helper reports it empty.
			backup-finish)
				[ "$#" -eq 2 ] && [ "$2" = "$PPID" ] || exit 97
				! grep -qx "$2" "$leaf" || exit 97
				[ ! -e "$world/drain-fails" ] || exit 1
				for member in $(cat "$leaf"); do
					if alive "$member"; then kill -KILL "$member"; fi
				done
				: > "$leaf"
				;;
			prepare) [ "$2" = demo ] || [ "$2" = admin ] ;;
			*) exit 97 ;;
		esac
		;;
	podman)
		case $* in
			'ps --no-trunc --format {{.ID}} {{.Names}}')
				[ ! -e "$world/listing-fails" ] || exit 125
				printf x >> "$world/listings"
				if [ "$(wc -c < "$world/listings")" -eq 1 ] && [ -f "$world/first-listing" ]; then
					cat "$world/first-listing"
				else
					cat "$world/containers"
				fi
				;;
			'stop --time 5 '*) printf '%s\n' "$*" >> "$world/stopped" ;;
			'stop '*) printf '%s\n' "$*" >> "$world/restarts" ;;
			'unshare tar '*)
				shift 2
				for app do :; done
				worker "tar $app"
				[ ! -e "$world/tar-fails" ] || { : > "$2"; exit 1; }
				# The leaf's pids.max refuses a fork past the cap.
				[ ! -e "$world/pids-exhausted" ] || { printf "tar: can't fork\n" >&2; : > "$2"; exit 1; }
				# A worker may leave a descendant behind in its cgroup.
				if [ -e "$world/leave-worker" ]; then
					sleep 5 > /dev/null 2>&1 &
					printf '%s\n' "$!" > "$world/leftover"
					if grep -qx "$$" "$leaf"; then printf '%s\n' "$!" >> "$leaf"; fi
				fi
				freeze=$world/cgroup/ajo/$app/cgroup.freeze
				[ "$app" != admin ] || freeze=$world/cgroup/ajo-admin/cgroup.freeze
				start=$(cat "$freeze")
				/bin/busybox tar "$@"
				: > "$world/tar-started"
				if mkdir "$world/slow" 2>/dev/null; then sleep 1; else sleep 0.1; fi
				printf '%s %s %s\n' "$app" "$start" "$(cat "$freeze")" >> "$world/tars"
				;;
			'unshare chown 1000:1000 '* | 'unshare chmod 0700 '*) ;;
			'run '*)
				printf '%s\n' "$@" > "$world/run-argv"
				shift
				# Options come before the image, each recorded with the value it
				# takes. Podman hands whatever follows the image to the container,
				# so an option there would never apply: it is refused.
				: > "$world/run-options"
				while [ "$#" -gt 0 ]; do
					case $1 in
						--*=*) printf '%s %s\n' "${1%%=*}" "${1#*=}" >> "$world/run-options"; shift ;;
						-d | --rm | --read-only) printf '%s\n' "$1" >> "$world/run-options"; shift ;;
						--name | --env | --env-file | --label | --mount | --log-driver | --log-opt | \
							--tmpfs | --security-opt | --entrypoint | -p)
							[ "$#" -ge 2 ] || exit 125
							printf '%s %s\n' "$1" "$2" >> "$world/run-options"
							shift 2
							;;
						-*) exit 97 ;;
						*) break ;;
					esac
				done
				[ "$#" -ge 1 ] || exit 125
				for argument do case $argument in -*) exit 125 ;; esac; done
				printf '%s\n' "$@" > "$world/run-image"
				case $(head -n 2 "$world/run-options" | tr '\n' ' ') in
					'-d --name demo ' | '-d --name admin ')
						name=$(sed -n 's/^--name //p' "$world/run-options")
						printf 'run %s\n' "$name" >> "$world/boundary"
						printf 'cid-%s\n' "$name"
						;;
				esac
				;;
			'container exists demo') [ ! -e "$world/removed" ] ;;
			'rm -f demo') printf '%s\n' "$*" >> "$world/removed" ;;
			*) exit 97 ;;
		esac
		;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"
for command in busybox su doas podman; do ln -s "$work/mock" "$work/bin/$command"; done
for command in app-boundary app-domain app-deploy app-launch; do ln -s "$work/mock" "$work/lib/$command"; done
# The sourced environment functions: no fixture App has a recorded revision.
cat > "$work/lib/app-env" <<'ENV'
env_open() { :; }
env_revision() { case $1 in demo | admin) ;; *) return 97 ;; esac; }
ENV
for script in backup-apps backup-connect backup-kit contain-apps app-launch lib.sh; do
	sed -e 's|/bin/busybox |busybox |g' -e 's|/usr/bin/podman|podman|' \
		-e "s|/usr/local/libexec/ajo|$work/lib|g" -e "s|/var/lib/|$work/var/|g" \
		-e "s|/sys/fs/cgroup|$work/cgroup|g" -e "s|/proc/self/cgroup|$work/launcher.cgroup|" \
		"$root/src/guest/${script%.sh}.sh" > "$work/$script"
done
mv "$work/lib.sh" "$work/lib/lib.sh"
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
# A contained App whose network helper is gone is restarted as the operations
# agent restarts one, under the deployment lock, and the sweep records why.
# One that verifies again under the lock is left alone; a held lock defers
# the restart and a failed one is reported, both failing the sweep.
restarted() {
	[ "$(tr '\n' ';' 2>/dev/null < "$work/restarts")" = "$1" ] ||
		fail "$2: $(tr '\n' ';' 2>/dev/null < "$work/restarts")"
	[ "$(field "$contain_state" result) $(field "$contain_state" reason) $(field "$contain_state" contained)" = \
		"failed network_helper_lost $3" ] || fail "$2 was not published as a lost network helper"
	grep -Fq "$4" "$work/log" || fail "$2 was not recorded: $(cat "$work/log")"
	rm -f "$work/restarts" "$work/log"
}
printf '%s web\n' "$(hex b)" > "$work/containers"
: > "$work/drift"
printf 'web\n' > "$work/helper-lost"
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted a lost network helper'; fi
restarted 'recover;stop web;--resume web;' 'the App without its helper was not stopped and resumed' 1 \
	'[ajo] contain-apps: restarted web, which lost its network helper'
: > "$work/heals"
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted a lost network helper'; fi
rm "$work/heals"
[ "$(tr '\n' ';' < "$work/restarts")" = 'recover;' ] || fail 'an App that verified under the lock was restarted'
[ "$(field "$contain_state" contained)" = 1 ] || fail 'an App that verified under the lock was not counted'
rm -f "$work/restarts" "$work/log"
printf 'web\n' > "$work/helper-lost"
exec 8> "$work/var/ajo-ops/deploy/lock"
flock -n 8 || fail 'the test could not take the deployment lock'
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted a lost network helper'; fi
exec 8>&-
: > "$work/restarts"
restarted '' 'a restart under a held deployment lock' 0 'the next sweep restarts it'
: > "$work/launch-fails"
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted a failed restart'; fi
rm "$work/launch-fails" "$work/helper-lost"
restarted 'recover;stop web;--resume web;' 'a failed restart' 0 'web lost its network helper and did not restart'
# An empty host is a clean sweep; a listing that fails is not an empty host.
: > "$work/containers"
: > "$work/boundary"
sh "$work/contain-apps" || fail 'contain-apps failed on an empty host'
[ "$(field "$contain_state" result) $(field "$contain_state" contained)" = 'ok 0' ] ||
	fail 'contain-apps did not publish an empty host as clean'
printf '%s web\n' "$(hex b)" > "$work/containers"
: > "$work/listing-fails"
if sh "$work/contain-apps" 2>/dev/null; then fail 'contain-apps accepted a failed listing'; fi
rm -f "$work/listing-fails"
[ ! -s "$work/boundary" ] || fail 'contain-apps verified Apps from a failed listing'
[ "$(field "$contain_state" result) $(field "$contain_state" reason) $(field "$contain_state" contained)" = \
	'failed operator_listing_failed 0' ] || fail 'a failed listing was not published as a failed sweep'

# app-launch: every App runs without capabilities or privilege gain on a
# read-only root, published on loopback at its claimed port, with read-only
# state and receipts; only --ops mounts the operations tree. Each of these is
# an option podman parses before the image, which comes last. Root places the
# launcher in the App's boundary before podman runs and verifies it after.
mkdir -p "$work/var/ajo-state/ports"
claim_port() { printf 'schema\tajo.ports.state/v1\nport\tdemo\t8081\nport\tadmin\t8082\n' > "$work/var/ajo-state/ports/ports.tsv"; }
claim_port
printf '0::/ajo/demo/.launcher\n' > "$work/launcher.cgroup"
launched=demo
launch() {
	rm -f "$work/run-argv"
	: > "$work/boundary"
	sh "$work/app-launch" "$launched" "localhost/$launched:v1" "$@" > "$work/launch-out" & launcher=$!
	wait "$launcher" || fail "app-launch $launched $* failed"
	[ "$(cat "$work/launch-out")" = "cid-$launched" ] || fail "app-launch $launched $* did not print the container ID"
	[ "$(tr '\n' ' ' < "$work/boundary")" = "prepare $launched $launcher run $launched verify $launched " ] ||
		fail "app-launch $launched $* did not prepare, run and verify in order: $(cat "$work/boundary")"
	[ "$(cat "$work/run-image")" = "localhost/$launched:v1" ] ||
		fail "app-launch $launched $* did not end podman run with its image: $(cat "$work/run-image")"
}
# option <option> [<value>]: the last run passed the option, with that value,
# before its image.
option() { grep -Fqx -- "$*" "$work/run-options"; }
# refused <label>: app-launch exits non-zero before podman runs anything.
refused() {
	rm -f "$work/run-argv"
	: > "$work/boundary"
	if sh "$work/app-launch" demo localhost/demo:v1 > "$work/launch-out" 2>/dev/null; then
		fail "app-launch accepted $1"
	fi
	[ ! -s "$work/launch-out" ] || fail "app-launch printed a container ID for $1"
	[ ! -e "$work/run-argv" ] || fail "$1 reached podman run"
}
# mounts <label>: the last run mounted exactly the sources and modes on stdin.
mounts() {
	sed -n 's/^--mount //p' "$work/run-options" | sort > "$work/mounts"
	sort > "$work/mounts-expected"
	cmp -s "$work/mounts" "$work/mounts-expected" || fail "$1 mounted: $(cat "$work/mounts")"
}
for capability in plain --ops; do
	case $capability in plain) launch ;; *) launch "$capability" ;; esac
	for hardening in '--cap-drop ALL' '--security-opt no-new-privileges' --read-only \
		'--cgroups no-conmon' '--cgroup-parent /ajo/demo' '--restart always'
	do
		option "$hardening" || fail "app-launch $capability ran without $hardening"
	done
	[ "$(sed -n 's/^-p //p' "$work/run-options")" = 127.0.0.1:8081:8080 ] ||
		fail "app-launch $capability did not publish the claimed port on loopback only"
	if grep -Fq -- keep-id "$work/run-argv"; then fail "app-launch $capability mapped the App onto the operator"; fi
	if grep -Fq -- TRUST_PROXY "$work/run-argv"; then fail "app-launch $capability trusted a proxy for an App"; fi
	if grep -Fq -- --env-file "$work/run-argv"; then fail "app-launch $capability passed an env file that does not exist"; fi
	option --log-driver k8s-file || fail "app-launch $capability did not pin the k8s-file log driver"
	for log_option in "path=$work/var/ajo-logs/demo/ctr.log" max-size=4mb; do
		option --log-opt "$log_option" || fail "app-launch $capability logged without $log_option"
	done
	case $capability in
		plain)
			mounts 'app-launch plain' <<EOF
type=bind,src=$work/var/ajo-origins/demo,dst=/ajo/origin,ro=true
type=bind,src=$work/var/ajo-state,dst=/ajo/state,ro=true
type=bind,src=$work/var/ajo-data/demo,dst=/ajo/data
EOF
			;;
		--ops)
			mounts 'app-launch --ops' <<EOF
type=bind,src=$work/var/ajo-origins/demo,dst=/ajo/origin,ro=true
type=bind,src=$work/var/ajo-state,dst=/ajo/state,ro=true
type=bind,src=$work/var/ajo-data/demo,dst=/ajo/data
type=bind,src=$work/var/ajo-ops/requests,dst=/ajo/ops/requests
type=bind,src=$work/var/ajo-ops/results,dst=/ajo/ops/results,ro=true
type=bind,src=$work/var/ajo-ops/config/requests,dst=/ajo/ops/config/requests
type=bind,src=$work/var/ajo-ops/config/views,dst=/ajo/ops/config/views,ro=true
type=bind,src=$work/var/ajo-logs,dst=/ajo/logs,ro=true
EOF
			;;
	esac
done
printf '0::/ajo/other/.launcher\n' > "$work/launcher.cgroup"
refused 'a launcher outside its App boundary'
printf '0::/ajo/demo/.launcher\n' > "$work/launcher.cgroup"
printf 'schema\tajo.ports.state/v1\n' > "$work/var/ajo-state/ports/ports.tsv"
refused 'an App without a claimed port'
[ ! -s "$work/boundary" ] || fail 'app-launch prepared a boundary for an App without a claimed port'
claim_port
printf 'SECRET=1\n' > "$work/env-target"
ln -s "$work/env-target" "$work/var/ajo-env/demo.env"
refused 'a symlinked env file'
rm "$work/var/ajo-env/demo.env"
printf 'SECRET=1\n' > "$work/var/ajo-env/demo.env"
chmod 0644 "$work/var/ajo-env/demo.env"
refused 'an env file other users can read'
chmod 0600 "$work/var/ajo-env/demo.env"
: > "$work/foreign-env"
refused 'an env file the App user does not own'
rm "$work/foreign-env"
ln "$work/var/ajo-env/demo.env" "$work/env-link"
refused 'an env file with a second link'
rm "$work/env-link"
# A private env file reaches the App, and an APP_URL it sets replaces the
# default origin.
printf 'APP_URL=https://shop.test\n' > "$work/var/ajo-env/demo.env"
launch
option --env-file "$work/var/ajo-env/demo.env" || fail 'app-launch did not hand the private env file to podman'
if grep -Fq -- APP_URL= "$work/run-argv"; then fail 'app-launch overrode the APP_URL the env file sets'; fi
rm "$work/var/ajo-env/demo.env"
launch
option --env APP_URL=https://demo.test || fail 'app-launch did not default APP_URL to the App origin'
# Only the sealed admin trusts its loopback proxy for client addresses.
launched='admin'
printf '0::/ajo-admin/.launcher\n' > "$work/launcher.cgroup"
launch
option --env TRUST_PROXY=true || fail 'the admin launch does not trust its loopback proxy'
option --cgroup-parent /ajo-admin || fail 'the admin launch entered the tenant subtree'
option -p 127.0.0.1:8082:8080 || fail 'the admin launch did not publish its claimed port on loopback'
launched=demo
printf '0::/ajo/demo/.launcher\n' > "$work/launcher.cgroup"
# A container whose boundary does not verify is removed and never reported.
printf 'demo\n' > "$work/drift"
if sh "$work/app-launch" demo localhost/demo:v1 > "$work/launch-out" 2>/dev/null; then
	fail 'app-launch accepted a boundary that did not verify'
fi
[ ! -s "$work/launch-out" ] || fail 'app-launch printed the ID of an unverified container'
[ "$(cat "$work/removed")" = 'rm -f demo' ] || fail 'app-launch kept a container whose boundary did not verify'
rm -f "$work/drift" "$work/removed" "$work/run-argv"

# backup-connect runs only the reserved coordinator image and never pulls.
printf 'AJO_BKP_CLIENT_ID=id\nAJO_BKP_CLIENT_SECRET=secret\n' > "$work/var/ajo-env/bkp.env"
for image in localhost/app:1 localhost/bkp:latest localhost/bkp:v0 localhost/bkp:v1234567890123 \
	localhost/web:v1700000000 docker.io/x/bkp:v1; do
	if sh "$work/backup-connect" "$image" 2>/dev/null; then fail "backup-connect accepted $image"; fi
done
[ ! -e "$work/run-argv" ] || fail 'a refused image reached podman'
sh "$work/backup-connect" localhost/bkp:v1700000000 || fail 'backup-connect refused the coordinator image'
option --pull never || fail 'backup-connect may pull a missing tag'
option --name ajo_bkp_connect || fail 'the ceremony is not named for the containment skip'
for hardening in --read-only '--cap-drop ALL' '--security-opt no-new-privileges'; do
	option "$hardening" || fail "backup-connect ran without $hardening"
done
mounts backup-connect <<EOF
type=bind,src=$work/var/ajo-bkp,dst=/ajo/bkp
EOF
[ "$(tr '\n' ' ' < "$work/run-image")" = 'localhost/bkp:v1700000000 /connect ' ] ||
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
for app in a b; do
	mkdir -p "$work/var/ajo-data/$app" "$work/cgroup/ajo/$app"
	printf '%s\n' "$app" > "$work/var/ajo-data/$app/data.db"
	printf '0\n' > "$work/cgroup/ajo/$app/cgroup.freeze"
done
backup_state=$work/var/ajo-state/backup/last.tsv
: > "$work/timeouts"
mkdir -p "$work/var/ajo-backups/a" "$work/slow"
printf 'outside\n' > "$work/outside"
: > "$work/var/ajo-backups/a/.partial.4242.tar.gz"
ln -s "$work/outside" "$work/var/ajo-backups/a/.partial.4343.tar.gz"
: > "$work/first-listing"
: > "$work/listings"
printf '%s b\n' "$(hex b)" > "$work/containers"
sh "$work/backup-apps" || fail 'backup-apps failed'
[ "$(cat "$work/locked-floors")" = xx ] || fail 'a leaf checked the host reserve outside the deployment lock'
[ "$(field "$backup_state" result)" = ok ] || fail 'backup-apps did not publish success'
grep -Fqx 'b 1 1' "$work/tars" || fail 'an App started after an earlier listing was archived live'
grep -Fqx 'a 0 0' "$work/tars" || fail 'a stopped App was frozen'
for partial in "$work"/var/ajo-backups/a/.partial.*; do
	[ ! -e "$partial" ] && [ ! -L "$partial" ] || fail "a stale partial survived: $partial"
done
[ -f "$work/outside" ] || fail 'partial cleanup followed a symlink'
# Every worker, the measure and the copy, runs in app-boundary's backup leaf,
# under its memory, CPU and process ceilings, started by the five-minute timeout
# with a five-second kill grace.
for worker in "du $work/var/ajo-data/a" 'tar a' "du $work/var/ajo-data/b" 'tar b'; do
	grep -Fqx "$worker backup -k 5 300" "$work/workers" ||
		fail "a backup worker ran outside its bounds: $(grep -F "$worker " "$work/workers")"
done
[ "$(grep -c '' "$work/workers")" -eq 4 ] || fail 'a backup worker other than the measure and the copy ran'
[ ! -s "$work/cgroup/ajo-backup/cgroup.procs" ] || fail 'the backup leaf was not drained'

rm -f "$work/first-listing" "$work/tars"
printf '%s a\n%s b\n' "$(hex a)" "$(hex b)" > "$work/containers"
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
# alone past the budget still leaves the accounts database backed up. The
# running admin is frozen in its own cgroup, outside the tenant subtree.
mkdir -p "$work/var/ajo-data/admin/uploads" "$work/cgroup/ajo-admin"
printf 'accounts\n' > "$work/var/ajo-data/admin/database.sqlite"
truncate -s 600M "$work/var/ajo-data/admin/uploads/spool"
printf '0\n' > "$work/cgroup/ajo-admin/cgroup.freeze"
cp "$work/containers" "$work/containers.tenants"
printf '%s admin\n' "$(hex c)" >> "$work/containers"
rm -f "$work/tars"
sh "$work/backup-apps" || fail 'an admin spool past the budget failed the sweep'
mv "$work/containers.tenants" "$work/containers"
[ "$(awk -F '\t' '$1 == "backup" && $2 == "admin" { print $6 }' "$backup_state")" = ok ] ||
	fail 'the admin leaf was not archived beside its spool'
grep -Fqx 'admin 1 1' "$work/tars" || fail 'the running admin was not frozen in its own cgroup'
admin_archive=$(ls "$work"/var/ajo-backups/admin/admin-*.tar.gz)
tar -tzf "$admin_archive" > "$work/admin-members"
grep -Fqx admin/database.sqlite "$work/admin-members" || fail 'the admin archive lost its database'
if grep -q '^admin/uploads' "$work/admin-members"; then fail 'the admin archive holds the uploads spool'; fi
rm -rf "$work/var/ajo-data/admin"

# A leaf past 512 MiB of apparent bytes, sparse holes included, fails before
# tar; the other leaves are still archived.
over_budget() {
	: > "$work/workers"
	if sh "$work/backup-apps" 2>/dev/null; then fail "backup-apps accepted $2"; fi
	[ "$(awk -F '\t' -v app="$1" '$1 == "backup" && $2 == app { print $6 }' "$backup_state")" = failed ] ||
		fail "$2 did not fail its leaf"
	if grep -q "^tar $1 " "$work/workers"; then fail "$2 was archived"; fi
	grep -q '^tar b ' "$work/workers" || fail "$2 stopped the other leaves"
	rm -rf "$work/var/ajo-data/$1"
}
mkdir "$work/var/ajo-data/big"
truncate -s 600M "$work/var/ajo-data/big/blob"
over_budget big 'a leaf past 512 MiB'

# Not knowing which Apps run fails the sweep before anything is archived.
: > "$work/workers"
: > "$work/listing-fails"
if sh "$work/backup-apps" 2>/dev/null; then fail 'backup-apps accepted a failed container listing'; fi
rm -f "$work/listing-fails"
[ "$(field "$backup_state" reason)" = operator_listing_failed ] || fail 'a failed listing was not published'
if grep -q '^tar ' "$work/workers"; then fail 'backup-apps archived without knowing which Apps run'; fi

# floor_reached <passes>: a host reserve reached after that many leaves stops
# the sweep before the next leaf writes.
floor_reached() {
	printf '%s\n' "$1" > "$work/floor-passes"
	: > "$work/workers"
	if sh "$work/backup-apps" 2>/dev/null; then fail "backup-apps passed a reserve reached after $1 leaves"; fi
	rm -f "$work/floor-passes"
	[ "$(field "$backup_state" reason)" = leaf_backup_failed ] ||
		fail "a reserve reached after $1 leaves was not published"
	[ "$(grep -c '^tar ' "$work/workers")" -eq "$1" ] ||
		fail "backup-apps archived past a reserve reached after $1 leaves"
}
floor_reached 0
floor_reached 1

# A descendant a worker leaves in its cgroup is stopped before the App thaws.
: > "$work/leave-worker"
sh "$work/backup-apps" || fail 'backup-apps failed beside a lingering worker'
rm -f "$work/leave-worker"
[ ! -e "$work/thawed-early" ] || fail "an App thawed while its backup worker still ran: $(cat "$work/thawed-early")"

# leaf_fails <flag> <label>: the running App's leaf fails closed, thawed and
# without an archive, and the sweep publishes the failure.
leaf_fails() {
	: > "$work/$1"
	rm -f "$work"/var/ajo-backups/b/b-*.tar.gz
	if sh "$work/backup-apps" 2>/dev/null; then fail "$2 reported success"; fi
	rm -f "$work/$1"
	[ "$(awk -F '\t' '$1 == "backup" && $2 == "b" { print $6 }' "$backup_state")" = failed ] ||
		fail "$2 did not fail its leaf"
	[ "$(field "$backup_state" reason)" = leaf_backup_failed ] || fail "$2 was not published"
	[ "$(cat "$work/cgroup/ajo/b/cgroup.freeze")" = 0 ] || fail "$2 left the App frozen"
	for archive in "$work"/var/ajo-backups/b/b-*.tar.gz "$work"/var/ajo-backups/b/.partial.*; do
		[ ! -e "$archive" ] || fail "$2 left an archive: $archive"
	done
}
printf '%s b\n' "$(hex b)" > "$work/containers"
: > "$work/workers"
leaf_fails join-fails 'a worker the backup leaf refused'
if grep -q '^tar ' "$work/workers"; then fail 'a worker ran outside the backup leaf'; fi
leaf_fails pids-exhausted 'a worker past the pids cap'

# A worker that cannot be drained keeps its App frozen: the sweep stops
# instead of thawing an App under a live copy.
printf '%s a\n' "$(hex a)" > "$work/containers"
: > "$work/drain-fails"
if sh "$work/backup-apps" 2>/dev/null; then fail 'an undrained worker reported success'; fi
rm -f "$work/drain-fails"
[ "$(field "$backup_state" reason)" = worker_drain_failed ] || fail 'an undrained worker was not published'
[ "$(cat "$work/cgroup/ajo/a/cgroup.freeze")" = 1 ] || fail 'an App thawed while its worker could still run'
printf '0\n' > "$work/cgroup/ajo/a/cgroup.freeze"
: > "$work/cgroup/ajo-backup/cgroup.procs"

# A lock that cannot even be opened still publishes its reason.
rm -f "$work/var/ajo-ops/deploy/lock"
mkdir "$work/var/ajo-ops/deploy/lock"
if sh "$work/backup-apps" 2>/dev/null; then fail 'backup-apps ran without the deployment lock'; fi
rmdir "$work/var/ajo-ops/deploy/lock"
[ "$(field "$backup_state" reason)" = deploy_lock_failed ] || fail 'a lock open failure was not published'
printf '[ajo] backup and containment guest contracts passed\n'
