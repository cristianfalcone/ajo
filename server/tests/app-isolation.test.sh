#!/bin/sh
# app-boundary prepare and verify, and app-resume over them, against a fixture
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
# process <pid> <ppid> <uid> [<file>]: a process status as the kernel reports it.
process() {
	mkdir -p "$world/proc/$1"
	printf 'Name:\tfixture\nPid:\t%s\nPPid:\t%s\nUid:\t%s\t%s\t%s\t%s\n' \
		"$1" "$2" "$3" "$3" "$3" "$3" > "$world/proc/$1/${4:-status}"
}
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
		if /bin/busybox awk "$@"; then status=0; else status=$?; fi
		# A PID reused once root has read it takes its next identity.
		case $path in "$world"/proc/*/status) [ ! -e "${path%status}next" ] || mv "${path%status}next" "$path" ;; esac
		exit "$status"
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
	# Root runs the helper in place of this process. The kernel knows the caller
	# as the operator or, in a reuse case, as the root process its PID passes to
	# once root has read it.
	doas)
		printf '%s %s\n' "$2" "$3" >> "$world/calls"
		process "$PPID" 1 1000
		[ ! -e "$world/reuse" ] || process "$PPID" 1 0 next
		process "$$" "$PPID" 0
		exec "$@"
		;;
	# start records the caller's cgroup, seeds the payload leaf under the App
	# parent and places the payload there, unless a case leaves it outside.
	podman)
		case $1 in
			start)
				printf 'start %s %s\n' "$2" "$(membership "$PPID")" >> "$world/calls"
				leaf=$cgroupfs/ajo/$2/libpod-$(hex a)
				mkdir -p "$leaf"
				control "$leaf"
				process 5000001 1 100000
				[ -e "$world/payload-outside" ] || printf '5000001\n' >> "$leaf/cgroup.procs"
				printf '%s 5000001 true\n' "$(hex a)" > "$world/container"
				;;
			inspect)
				read -r id pid running < "$world/container"
				case $3 in
					'{{.Id}} {{.State.Pid}} {{.State.Running}}') printf '%s %s %s\n' "$id" "$pid" "$running" ;;
					'{{.State.Running}}') printf '%s\n' "$running" ;;
					*) exit 97 ;;
				esac
				;;
			stop)
				printf 'stop %s\n' "$4" >> "$world/calls"
				read -r id pid running < "$world/container"
				printf '%s %s false\n' "$id" "$pid" > "$world/container"
				;;
			*) exit 97 ;;
		esac
		;;
	*) exec /bin/busybox "$tool" "$@" ;;
esac
MOCK
chmod 0755 "$work/mock"
for tool in busybox doas podman chattr lsattr setquota repquota; do ln -s "$work/mock" "$work/bin/$tool"; done
PATH=$work/bin:$PATH
export PATH
hex() { printf '%064d' 0 | tr 0 "$1"; }

# world <name>: a host whose operator claimed port 8081 for demo, with the App
# cgroup base as boot initialized it and no App cgroup yet.
world() {
	w=$work/$1
	cgroup=$w/sys/fs/cgroup/ajo
	AJO_WORLD=$w
	export AJO_WORLD
	mkdir -p "$w/lib" "$w/etc" "$w/proc/self" "$w/var/lib/ajo-data/demo" \
		"$w/var/lib/ajo-state/ports" "$cgroup" "$w/sys/kernel/cgroup"
	: > "$w/owners"
	: > "$w/projects"
	: > "$w/quotas"
	: > "$w/calls"
	for script in app-boundary app-resume lib; do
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
	printf 'schema\tajo.ports.state/v1\ngenerated\t1700000000\nresult\tready\nreason\t\nport\tdemo\t8081\n' > "$ports"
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
# drift <label>: app-resume reports failure rather than a running App.
drift() { if sh "$w/lib/app-resume" demo 2>/dev/null; then fail "app-resume accepted $1"; fi; }
launcher=0::/ajo/demo/.launcher

# Root prepares the bounded, delegated parent and places the launcher in it,
# the launcher checks its own membership, podman starts from there and root
# verifies the running payload.
world resume
sh "$w/lib/app-resume" demo || fail 'app-resume refused a clean start'
calls "prepare demo;start demo $launcher;verify demo;" 'app-resume did not prepare, start from the launcher and verify'
[ "$(cat "$cgroup/demo/memory.max") $(cat "$cgroup/demo/cpu.max") $(cat "$cgroup/demo/pids.max")" = \
	'268435456 50000 100000 128' ] || fail 'the App parent did not receive its limits'
grep -qx 5000001 "$cgroup/demo/libpod-$(hex a)/cgroup.procs" || fail 'the payload was not placed in its leaf'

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
	sh "$w/lib/app-resume" demo || fail 'app-resume refused a clean start'
	: > "$w/calls"
	busybox chown 100000:100000 "$cgroup/demo/$limit"
	if doas "$w/lib/app-boundary" verify demo 2>/dev/null; then fail "verify accepted a $limit root does not own"; fi
	calls 'verify demo;stop demo;' "verify did not stop an App whose $limit root does not own"
done

# A launcher PID that is not the operator process asking root is refused
# before any quota or cgroup changes.
world pid
mkdir "$w/proc/5000002"
printf 'Pid:\t5000002\nPPid:\t1\nUid:\t1000\t1000\t1000\t1000\n' > "$w/proc/5000002/status"
if doas "$w/lib/app-boundary" prepare demo 5000002 2>/dev/null; then fail 'prepare placed another operator process'; fi
[ ! -e "$cgroup/demo" ] && [ ! -s "$w/projects" ] || fail 'prepare changed the host for a launcher that did not ask'

# A launcher whose PID passes to another process while root prepares is never
# placed: root reads the identity again before the move.
world reuse
: > "$w/reuse"
drift 'a launcher PID reused during preparation'
calls 'prepare demo;' 'a reused launcher PID reached podman'
[ ! -s "$cgroup/demo/.launcher/cgroup.procs" ] || fail 'a reused launcher PID was placed'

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
