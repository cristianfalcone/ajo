#!/bin/sh
# app-boundary prepare and verify, and app-launch --resume over them, against a fixture
# kernel: cgroupfs is a directory tree whose mkdir creates the control files,
# /proc/<pid>/cgroup follows the cgroup.procs file naming the PID, root owns
# every file until chown hands it over, and podman keeps one container. Real
# process migration and quota enforcement belong to QEMU smoke.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
mkdir "$work/bin"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_WORLD
cgroupfs=$world/sys/fs/cgroup
hex() { printf '%064d' 0 | tr 0 "$1"; }
# owner <path>: the owner chown recorded for the file, root otherwise.
owner() {
	key=$(/bin/busybox stat -c %d:%i "$1")
	awk -v key="$key" '$1 == key { owner = $2 } END { print owner == "" ? "0:0" : owner }' "$world/owners"
}
# process <pid>: a live process.
process() { mkdir -p "$world/proc/$1"; }
# membership <pid>: the cgroup whose cgroup.procs names the PID, / when none does.
# Intentional splitting: fixture paths hold no whitespace.
membership() {
	for procs in $(find "$cgroupfs" -name cgroup.procs); do
		if grep -qx -- "$1" "$procs"; then
			group=${procs%/cgroup.procs}
			printf '0::%s\n' "${group#"$cgroupfs"}"
			return
		fi
	done
	printf '0::/\n'
}
# control <cgroup>: the files the kernel creates with a cgroup.
control() {
	[ ! -e "$1/cgroup.type" ] || return 0
	for file in cgroup.procs cgroup.threads cgroup.subtree_control; do : > "$1/$file"; done
	printf 'domain\n' > "$1/cgroup.type"
	printf 'max\n' > "$1/memory.max"
	printf 'max 100000\n' > "$1/cpu.max"
	printf 'max\n' > "$1/pids.max"
}
tool=${0##*/}
[ "$tool" != busybox ] || { tool=$1; shift; }
case $tool in
	id) printf '0\n' ;;
	stat)
		[ "$1" != -L ] || exec /bin/busybox stat "$@"
		for path do :; done
		exec /bin/busybox stat -c "$(printf '%s' "$2" | sed "s/%u:%g/$(owner "$path")/")" "$path"
		;;
	chown)
		to=$1
		shift
		for path do printf '%s %s\n' "$(/bin/busybox stat -c %d:%i "$path")" "$to" >> "$world/owners"; done
		;;
	mkdir)
		/bin/busybox mkdir "$@"
		for path do :; done
		while [ "${path#"$cgroupfs"/}" != "$path" ]; do
			control "$path"
			path=${path%/*}
		done
		;;
	awk)
		for path do :; done
		case $path in
			# A process owning the delegated App parent may move the launcher
			# out before it reads its own membership.
			"$world"/proc/self/cgroup)
				if [ -e "$world/escape" ]; then
					for procs in $(find "$cgroupfs" -name cgroup.procs); do
						awk -v pid="$PPID" '$0 != pid' "$procs" > "$world/left"
						cat "$world/left" > "$procs"
					done
				fi
				membership "$PPID" > "$path"
				;;
			"$world"/proc/*/cgroup)
				pid=${path%/cgroup}
				membership "${pid##*/}" > "$path"
				;;
		esac
		exec /bin/busybox awk "$@"
		;;
	su)
		[ "$1 $2 $3 $4" = '-s /bin/ash ajo-ops -c' ] || exit 97
		exec sh -c "$5"
		;;
	# Project quota: chattr assigns projects and inheritance, lsattr reports
	# them, and repquota lists the last limit setquota gave each project.
	chattr)
		case $1 in
			-R) find "$4" | while IFS= read -r path; do printf '%s\t%s\n' "$path" "$3"; done >> "$world/projects" ;;
			+P) shift; for path do printf '%s\tP\n' "$path"; done >> "$world/projects" ;;
			*) exit 97 ;;
		esac
		;;
	lsattr)
		[ "$1" = -pd ] || exit 97
		awk -F '\t' -v path="$2" '
			$1 == path && $2 == "P" { flags = "----P" }
			$1 == path && $2 != "P" { project = $2 }
			END { printf "%s %s %s\n", project == "" ? 0 : project, flags == "" ? "-----" : flags, path }
		' "$world/projects"
		;;
	setquota) printf '%s,%s,%s\n' "$2" "$4" "$6" >> "$world/quotas" ;;
	repquota)
		printf 'Project,BlockStatus,FileStatus,BlockUsed,BlockSoftLimit,BlockHardLimit,BlockGrace,FileUsed,FileSoftLimit,FileHardLimit,FileGrace\n'
		awk -F , '{ kib[$1] = $2; inodes[$1] = $3 }
			END { for (project in kib) printf "#%s,ok,ok,0,0,%s,0,0,0,%s,0\n", project, kib[project], inodes[project] }
		' "$world/quotas"
		;;
	# Root runs the helper in place of this process; its caller is alive.
	doas)
		printf '%s %s\n' "$2" "$3" >> "$world/calls"
		process "$PPID"
		exec "$@"
		;;
	# start records the caller's cgroup, seeds the payload leaf under the App
	# parent and places the payload there, unless a case leaves it outside.
	# conmon (5000002) and pasta (5000003), which holds the payload's network
	# namespace open, stay in the launcher cgroup, unless a case loses pasta or
	# leaves a stale one (5000004) that holds another namespace.
	podman)
		case $1 in
			start)
				printf 'start %s %s\n' "$2" "$(membership "$PPID")" >> "$world/calls"
				parent=$cgroupfs/ajo/$2
				[ "$2" != admin ] || parent=$cgroupfs/ajo-admin
				leaf=$parent/libpod-$(hex a)
				mkdir -p "$leaf"
				control "$leaf"
				process 5000001
				: > "$world/netns-a"
				: > "$world/netns-b"
				mkdir -p "$world/proc/5000001/ns"
				ln -sf "$world/netns-a" "$world/proc/5000001/ns/net"
				[ -e "$world/payload-outside" ] || printf '5000001\n' >> "$leaf/cgroup.procs"
				process 5000002
				printf '5000002\n' >> "$parent/.launcher/cgroup.procs"
				if [ ! -e "$world/pasta-lost" ]; then
					mkdir -p "$world/proc/5000003/fd"
					ln -sf /dev/null "$world/proc/5000003/fd/0"
					ln -sf "$world/netns-a" "$world/proc/5000003/fd/5"
					printf '5000003\n' >> "$parent/.launcher/cgroup.procs"
				fi
				if [ -e "$world/stale-pasta" ]; then
					mkdir -p "$world/proc/5000004/fd"
					ln -sf "$world/netns-b" "$world/proc/5000004/fd/5"
					printf '5000004\n' >> "$parent/.launcher/cgroup.procs"
				fi
				printf '%s 5000001 5000002 true\n' "$(hex a)" > "$world/container"
				;;
			inspect)
				read -r id pid conmon running < "$world/container"
				case $3 in
					'{{.Id}} {{.State.Pid}} {{.State.ConmonPid}} {{.State.Running}}') printf '%s %s %s %s\n' "$id" "$pid" "$conmon" "$running" ;;
					'{{.State.Running}}') printf '%s\n' "$running" ;;
					*) exit 97 ;;
				esac
				;;
			stop)
				printf 'stop %s\n' "$4" >> "$world/calls"
				read -r id pid conmon running < "$world/container"
				printf '%s %s %s false\n' "$id" "$pid" "$conmon" > "$world/container"
				;;
			*) exit 97 ;;
		esac
		;;
	# A process root never scored runs at the kernel's default. The process
	# named in exits, which exits as root scores it, leaves its PID to a
	# process outside its cgroup.
	cat)
		case $1 in
			"$world"/proc/*/oom_score_adj) [ -e "$1" ] || { printf '0\n'; exit; } ;;
		esac
		if [ -e "$world/exits" ] && [ "$1" = "$world/proc/$(cat "$world/exits")/oom_score_adj" ]; then
			for procs in $(find "$cgroupfs" -name cgroup.procs); do
				awk -v pid="$(cat "$world/exits")" '$0 != pid' "$procs" > "$world/left"
				cat "$world/left" > "$procs"
			done
		fi
		exec /bin/busybox cat "$@"
		;;
	*) exec /bin/busybox "$tool" "$@" ;;
esac
MOCK
chmod 0755 "$work/mock"
for tool in busybox doas podman chattr lsattr setquota repquota; do ln -s "$work/mock" "$work/bin/$tool"; done
PATH=$work/bin:$PATH
export PATH
hex() { printf '%064d' 0 | tr 0 "$1"; }

# world <name>: a host of 1,000,000 KiB whose operator claimed port 8080 for
# the admin and 8081 for demo, with the App cgroup base as boot initialized it
# and no App cgroup yet.
world() {
	w=$work/$1
	cgroup=$w/sys/fs/cgroup/ajo
	AJO_WORLD=$w
	export AJO_WORLD
	mkdir -p "$w/lib" "$w/etc" "$w/proc/self" "$w/var/lib/ajo-data/demo" "$w/var/lib/ajo-data/admin" \
		"$w/var/lib/ajo-state/ports" "$cgroup" "$w/sys/kernel/cgroup"
	: > "$w/owners"
	: > "$w/projects"
	: > "$w/quotas"
	: > "$w/calls"
	for script in app-boundary app-launch lib; do
		sed -e "s|/bin/busybox|$work/bin/busybox|g" -e "s|/bin/chattr|$work/bin/chattr|g" \
			-e "s|/bin/lsattr|$work/bin/lsattr|g" -e "s|/usr/sbin/|$work/bin/|g" \
			-e "s|/usr/local/libexec/ajo/|$w/lib/|g" -e "s|/etc/|$w/etc/|g" \
			-e "s|/var/lib/|$w/var/lib/|g" -e "s|/sys/|$w/sys/|g" -e "s|/proc/|$w/proc/|g" \
			"$root/src/guest/$script.sh" > "$w/lib/$script"
		chmod 0755 "$w/lib/$script"
	done
	mv "$w/lib/lib" "$w/lib/lib.sh"
	cp "$root/src/guest/resource-limits.conf" "$w/etc/ajo-resource-limits.conf"
	ports=$w/var/lib/ajo-state/ports/ports.tsv
	printf 'schema\tajo.ports.state/v1\ngenerated\t1700000000\nresult\tready\nreason\t\nport\tadmin\t8080\nport\tdemo\t8081\n' > "$ports"
	printf 'MemTotal:        1000000 kB\nMemFree:          500000 kB\n' > "$w/proc/meminfo"
	chmod 0644 "$w/etc/ajo-resource-limits.conf" "$ports"
	chmod 0755 "$w/var/lib/ajo-data"
	busybox chown 1000:1000 "$w/var/lib/ajo-data" "$ports"
	printf 'cpuset cpu io memory pids\n' > "$w/sys/fs/cgroup/cgroup.controllers"
	: > "$w/sys/fs/cgroup/cgroup.subtree_control"
	printf 'cgroup.procs\ncgroup.threads\ncgroup.subtree_control\n' > "$w/sys/kernel/cgroup/delegate"
	busybox mkdir -p "$cgroup"
}
# calls <expected> <label>: the doas and podman calls made so far, ;-joined.
calls() { [ "$(tr '\n' ';' < "$w/calls")" = "$1" ] || fail "$2: $(tr '\n' ';' < "$w/calls")"; }
# drift <label>: a resume reports failure rather than a running App.
drift() { if sh "$w/lib/app-launch" --resume demo 2>/dev/null; then fail "app-launch --resume accepted $1"; fi; }
launcher=0::/ajo/demo/.launcher

# Root prepares the bounded, delegated parent and places the launcher in it,
# the launcher checks its own membership, podman starts from there and root
# verifies the running payload.
world resume
sh "$w/lib/app-launch" --resume demo || fail 'app-launch --resume refused a clean start'
calls "prepare demo;start demo $launcher;verify demo;" 'app-launch --resume did not prepare, start from the launcher and verify'
[ "$(cat "$cgroup/demo/memory.max") $(cat "$cgroup/demo/cpu.max") $(cat "$cgroup/demo/pids.max")" = \
	'268435456 50000 100000 128' ] || fail 'the App parent did not receive its limits'
grep -qx 5000001 "$cgroup/demo/libpod-$(hex a)/cgroup.procs" || fail 'the payload was not placed in its leaf'
# Tenants share MemTotal minus the 384 MiB host reserve, which holds the host's
# measured peaks outside /ajo (resource-limits.conf): an overcommit is killed
# inside /ajo. The admin's parent is outside it, so it is never that victim.
. "$root/src/guest/resource-limits.conf"
[ "$(cat "$cgroup/memory.max")" = $((1000000 * 1024 - 384 * 1048576)) ] ||
	fail 'the tenant ceiling is not MemTotal minus the 384 MiB reserve'
# score <pid>: the OOM score root wrote for a process, none when it wrote none.
score() { cat "$w/proc/$1/oom_score_adj" 2>/dev/null || printf none; }
# Inside /ajo the killer takes a launch first: root gives the tenant launcher,
# which podman, conmon, pasta and the engine inherit, the highest score. Once
# verified, the engine drops to the running App's and pasta lower still. conmon
# runs at the App's score too: the restart policy relaunches the engine from
# under it, and the relaunch inherits conmon's floor.
tenant_launcher=$(grep -vx '500000[0-9]' "$cgroup/demo/.launcher/cgroup.procs")
[ "$(score "$tenant_launcher")" = "$AJO_LAUNCH_OOM_SCORE_ADJ" ] ||
	fail "the tenant launcher ran at OOM score $(score "$tenant_launcher")"
[ "$(score 5000001) $(score 5000002) $(score 5000003)" = \
	"$AJO_APP_OOM_SCORE_ADJ $AJO_APP_OOM_SCORE_ADJ $AJO_HELPER_OOM_SCORE_ADJ" ] ||
	fail "the verified engine, conmon and pasta run at $(score 5000001) $(score 5000002) $(score 5000003)"
# Only the pasta of this container is a helper: a stale one that holds
# another namespace keeps its launch score.
world stale
: > "$w/stale-pasta"
sh "$w/lib/app-launch" --resume demo || fail 'a stale pasta stopped a clean start'
[ "$(score 5000003) $(score 5000004)" = "$AJO_HELPER_OOM_SCORE_ADJ none" ] ||
	fail "the stale pasta was taken for the helper: $(score 5000003) $(score 5000004)"
# A pasta or engine that exits while root scores it freed its PID for any
# process, here one at 1000 and one of the admin's at -900, which gets back its
# own score and floor; the App counts as one that lost its helper.
for exited in 5000003:1000 5000001:"$AJO_ADMIN_OOM_SCORE_ADJ"; do
	world "exits-${exited%:*}"
	sh "$w/lib/app-launch" --resume demo || fail 'app-launch --resume refused a clean start'
	printf '%s' "${exited#*:}" > "$w/proc/${exited%:*}/oom_score_adj"
	printf '%s\n' "${exited%:*}" > "$w/exits"
	helper_status=0
	doas "$w/lib/app-boundary" verify demo 2>/dev/null || helper_status=$?
	[ "$helper_status" = 2 ] || fail "verify answered $helper_status for PID ${exited%:*}, which exited as it was scored"
	[ "$(score "${exited%:*}")" = "${exited#*:}" ] ||
		fail "the process that took PID ${exited%:*} was left at $(score "${exited%:*}"), not its own ${exited#*:}"
done
# A contained App without its pasta runs unreachable: verify says so with its
# own status and leaves it running for the sweep to restart.
world lost
: > "$w/pasta-lost"
drift 'an App without its network helper'
calls "prepare demo;start demo $launcher;verify demo;" 'an App without its network helper was stopped'
: > "$w/calls"
helper_status=0
doas "$w/lib/app-boundary" verify demo 2>/dev/null || helper_status=$?
[ "$helper_status" = 2 ] || fail "verify answered $helper_status for an App without its network helper"
calls 'verify demo;' 'verify stopped an App without its network helper'
[ "$(score 5000001) $(score 5000002)" = 'none none' ] ||
	fail 'verify lowered the scores of an App without its network helper'
world admin
sh "$w/lib/app-launch" --resume admin || fail 'app-launch --resume refused a clean admin start'
calls "prepare admin;start admin 0::/ajo-admin/.launcher;verify admin;" 'the admin did not start from its own parent'
[ "$(cat "$w/sys/fs/cgroup/ajo-admin/memory.max")" = 268435456 ] || fail 'the admin parent lost its own limit'
grep -qx 5000001 "$w/sys/fs/cgroup/ajo-admin/libpod-$(hex a)/cgroup.procs" || fail 'the admin payload left its parent'
[ ! -e "$cgroup/admin" ] || fail 'the admin entered the tenant subtree'
# Host work past the reserve is a global OOM; the admin's launcher, which
# podman and the engine inherit from, is its last choice.
[ "$(find "$w/proc" -name oom_score_adj -exec cat {} +)" = "$AJO_ADMIN_OOM_SCORE_ADJ" ] ||
	fail 'the admin launcher kept the default OOM score, or its running processes lost it'
# The admin never depends on the tenant ceiling: a lifted one still verifies
# it, and one a grown MemTotal cannot loosen still launches it, while a tenant
# is refused before podman.
: > "$w/calls"
printf 'max\n' > "$cgroup/memory.max"
doas "$w/lib/app-boundary" verify admin || fail 'verify stopped the admin over the tenant ceiling'
calls 'verify admin;' 'verify touched the admin over the tenant ceiling'
world grown
printf '%s\n' "$((500000 * 1024))" > "$cgroup/memory.max"
sh "$w/lib/app-launch" --resume admin || fail 'the tenant ceiling kept the admin from relaunching'
drift 'a tenant ceiling below MemTotal minus the reserve'
calls 'prepare admin;start admin 0::/ajo-admin/.launcher;verify admin;prepare demo;' \
	'a tenant launched under a ceiling it could not set'
# A host with no memory past its reserve launches nothing, and a ceiling that
# drifted stops a running App.
world small
printf 'MemTotal:        %s kB\n' "$((AJO_HOST_MEMORY_RESERVE / 1024))" > "$w/proc/meminfo"
drift 'a host with no memory past its reserve'
calls 'prepare demo;' 'a host with no memory past its reserve reached podman'
world ceiling
sh "$w/lib/app-launch" --resume demo || fail 'app-launch --resume refused a clean start'
: > "$w/calls"
printf 'max\n' > "$cgroup/memory.max"
if doas "$w/lib/app-boundary" verify demo 2>/dev/null; then fail 'verify accepted a tenant subtree without its ceiling'; fi
calls 'verify demo;stop demo;' 'verify did not stop an App under a lifted ceiling'
# A registry row out of range is drift for every App, as the admin's reader
# holds, not only for the App that claimed it.
world range
printf 'port\tother\t9080\n' >> "$ports"
drift 'a registry with a port out of range'
calls 'prepare demo;' 'a registry with a port out of range reached podman'

# Each limit is root's: one the App could rewrite stops a resume before podman
# runs, unwritten, and makes verify stop a running App.
for limit in memory.max cpu.max pids.max; do
	world "prepare-$limit"
	busybox mkdir "$cgroup/demo"
	cp "$cgroup/demo/$limit" "$work/limit"
	busybox chown 100000:100000 "$cgroup/demo/$limit"
	drift "a $limit root does not own"
	calls 'prepare demo;' "a $limit root does not own reached podman"
	cmp -s "$cgroup/demo/$limit" "$work/limit" || fail "prepare wrote a $limit root does not own"
	world "verify-$limit"
	sh "$w/lib/app-launch" --resume demo || fail 'app-launch --resume refused a clean start'
	: > "$w/calls"
	busybox chown 100000:100000 "$cgroup/demo/$limit"
	if doas "$w/lib/app-boundary" verify demo 2>/dev/null; then fail "verify accepted a $limit root does not own"; fi
	calls 'verify demo;stop demo;' "verify did not stop an App whose $limit root does not own"
done

# A kernel that would delegate a limit is refused: prepare stops the resume
# before podman without handing the limit over, and verify stops a running App.
for limit in memory.max cpu.max pids.max; do
	world "delegate-prepare-$limit"
	printf 'cgroup.procs\ncgroup.threads\ncgroup.subtree_control\n%s\n' "$limit" > "$w/sys/kernel/cgroup/delegate"
	drift "a kernel delegating $limit"
	calls 'prepare demo;' "a kernel delegating $limit reached podman"
	[ "$(busybox stat -c %u:%g "$cgroup/demo/$limit")" = 0:0 ] ||
		fail "prepare handed $limit to the operator"
	world "delegate-verify-$limit"
	sh "$w/lib/app-launch" --resume demo || fail 'app-launch --resume refused a clean start'
	: > "$w/calls"
	printf 'cgroup.procs\ncgroup.threads\ncgroup.subtree_control\n%s\n' "$limit" > "$w/sys/kernel/cgroup/delegate"
	if doas "$w/lib/app-boundary" verify demo 2>/dev/null; then fail "verify accepted a kernel delegating $limit"; fi
	calls 'verify demo;stop demo;' "verify did not stop an App on a kernel delegating $limit"
done

# The App parent holds only the launcher and the payload leaf: an unknown child
# stops the resume before podman, a leaf of another container stops the App.
world child
busybox mkdir -p "$cgroup/demo/escape"
drift 'an unknown child cgroup'
calls 'prepare demo;' 'an unknown child cgroup reached podman'
world leaf
busybox mkdir -p "$cgroup/demo/libpod-$(hex b)"
drift 'a leaf of another container'
calls "prepare demo;start demo $launcher;verify demo;stop demo;" 'a leaf of another container was not stopped'

# A launcher moved out of its cgroup before it checks never starts podman; a
# payload outside its leaf is stopped.
world escape
: > "$w/escape"
drift 'a launcher outside its cgroup'
calls 'prepare demo;' 'a launcher outside its cgroup reached podman'
world payload
: > "$w/payload-outside"
drift 'a payload outside its leaf'
calls "prepare demo;start demo $launcher;verify demo;stop demo;" 'a payload outside its leaf was not stopped'
printf '[ajo] app isolation contracts passed\n'
