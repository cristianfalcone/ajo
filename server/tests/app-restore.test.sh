#!/bin/sh
# Run the real restore against hostile archives with BusyBox tar, the extractor
# the guest runs; only Podman, doas and the storage boundary are stubbed.
# AJO_RESTORE_BUSYBOX names another BusyBox binary (the guest pins 1.37) to run
# the restore and every tool it calls with.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
fixtures=$root/tests/app-restore
busybox=${AJO_RESTORE_BUSYBOX:-/bin/busybox}
teardown() { [ -z "${child-}" ] || kill "$child" 2>/dev/null || true; }
data=$work/var/lib/ajo-data
lock=$work/var/lib/ajo-ops/deploy/lock
mkdir -p "$work/bin" "$work/busybox" "$work/lib" "$work/etc" "$work/archives" \
	"$data" "${lock%/*}"
"$busybox" --install -s "$work/busybox"
cp "$root/src/guest/resource-limits.conf" "$work/etc/ajo-resource-limits.conf"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
world=$AJO_RESTORE_WORLD
cmd=${0##*/}
# Only the restore itself may hold the deploy lock; every child runs without it.
[ "$cmd" = flock ] ||
	[ "$(readlink /proc/self/fd/9 2>/dev/null || true)" != "$world/var/lib/ajo-ops/deploy/lock" ] ||
	exit 97
case $cmd in
	flock)
		: > "$world/lock-waiting"
		exec /bin/busybox flock "$@" ;;
	doas) exec "$@" ;;
	app-boundary)
		[ "$*" = 'floor deploy' ] || exit 97
		[ ! -e "$world/floor-fails" ] ;;
	podman)
		case $1 in
			# Only moves and removals run in Podman's user namespace; the
			# extraction and its checks run in one that maps only this
			# account. The handover to the App's user is recorded: the test
			# cannot change owners.
			unshare)
				shift
				case $1 in
					mv | rm) exec "$@" ;;
					chown) printf '%s\n' "$*" >> "$world/owned" ;;
					*) exit 97 ;;
				esac ;;
			ps)
				[ "$*" = 'ps --format {{.Names}}' ] || exit 97
				# Read after the extraction, right before any stop.
				set -- "$world"/var/lib/ajo-data/.demo.restore.*/tree/demo
				[ -d "$1" ] || exit 98
				[ ! -e "$world/ps-fails" ] || exit 125
				[ ! -e "$world/running" ] || printf 'other\ndemo\n' ;;
			stop)
				[ "$*" = 'stop demo' ] || exit 97
				printf 'stop\n' >> "$world/calls" ;;
			*) exit 97 ;;
		esac ;;
	app-launch)
		[ "$*" = '--resume demo' ] || exit 97
		printf 'resume\n' >> "$world/calls" ;;
	*) exit 97 ;;
esac
MOCK
chmod 0755 "$work/mock"
for command in flock doas podman; do ln -s "$work/mock" "$work/bin/$command"; done
for command in app-boundary app-launch; do ln -s "$work/mock" "$work/lib/$command"; done
# Every BusyBox the restore names runs through this, which replaces the
# archive at its path, as another writer of that path could, right after the
# restore has copied it.
cat > "$work/bb" <<BB
#!/bin/sh
"$busybox" "\$@" || exit
[ "\$1" != head ] || [ ! -e "$work/swap.tar.gz" ] ||
	mv -f -- "$work/swap.tar.gz" "$work/archives/candidate.tar.gz"
BB
chmod 0755 "$work/bb"
sed -e "s|/var/lib/|$work/var/lib/|g" -e "s|/etc/|$work/etc/|g" \
	-e "s|/usr/local/libexec/ajo|$work/lib|g" -e "s|/bin/busybox|$work/bb|g" \
	"$root/src/guest/app-restore.sh" > "$work/app-restore"
cp "$root/src/guest/lib.sh" "$work/lib/lib.sh"
chmod 0755 "$work/app-restore"
AJO_RESTORE_WORLD=$work
export AJO_RESTORE_WORLD
PATH=$work/bin:$work/busybox:$PATH

# hostile <archive> [<type> <name> <link target>]...: a gzipped ustar archive of
# empty members, written byte by byte so that names and link targets can be
# anything the format holds.
field() { printf '%s' "$1"; head -c "$(($2 - ${#1}))" /dev/zero; }
member() {
	case $1 in 5) mode=0755 ;; *) mode=0644 ;; esac
	{
		field "$2" 100
		printf '%07o\0%07o\0%07o\0%011o\0%011o\0        %s' "$mode" 1000 1000 0 1767225600 "$1"
		field "$3" 100
		printf ustar
		head -c 1 /dev/zero
		printf 00
		head -c 247 /dev/zero
	} > "$work/header"
	sum=$(od -An -v -tu1 "$work/header" | awk '{ for (i = 1; i <= NF; i++) sum += $i } END { print sum }')
	head -c 148 "$work/header"
	printf '%06o\0 ' "$sum"
	tail -c 356 "$work/header"
}
hostile() {
	hostile_archive=$work/$1.tar.gz
	shift
	{
		while [ "$#" -ge 3 ]; do member "$1" "$2" "$3"; shift 3; done
		head -c 1024 /dev/zero
	} | gzip -c > "$hostile_archive"
	printf '%s\n' "$hostile_archive"
}

leaves() { find "$data" -mindepth 1 -maxdepth 1 -exec basename {} \; | sort | tr '\n' ' '; }
reset() {
	[ ! -d "$data" ] || chmod -R u+rwX "$data"
	rm -rf -- "$data" "$work/calls" "$work/running" "$work/ps-fails" \
		"$work/floor-fails" "$work/lock-waiting" "$work/owned" "$work/swap.tar.gz"
	mkdir -p "$data/demo" "$data/other"
	printf 'live\n' > "$data/demo/db"
	printf 'sibling\n' > "$data/other/x"
	ln -s x "$data/other/sym"
}
restore() {
	cp "$1" "$work/archives/candidate.tar.gz"
	sha256sum "$work/archives/candidate.tar.gz" > "$work/archives/candidate.tar.gz.sha256"
	"$work/app-restore" demo "$work/archives/candidate.tar.gz" > "$work/out" 2> "$work/err"
}
# A refused restore moves no leaf, touches no sibling, leaves no stage and
# names the layer that refused it: the layers overlap, so a missing one would
# otherwise hide behind the next.
refused() {
	if restore "$1"; then fail "$2 was restored"; fi
	[ "$(cat "$data/demo/db")" = live ] || fail "$2 moved the live leaf"
	[ "$(cat "$data/other/x")" = sibling ] && [ "$(stat -c %h "$data/other/x")" = 1 ] &&
		[ "$(stat -c %h "$data/other/sym")" = 1 ] || fail "$2 changed the sibling leaf"
	[ "$(leaves)" = 'demo other ' ] || fail "$2 left a stage or set-aside behind"
	[ ! -e "$work/calls" ] || fail "$2 stopped the App"
	# Only a verified leaf is handed to the App's user.
	[ ! -e "$work/owned" ] || [ -e "$work/ps-fails" ] || fail "$2 was handed to the App"
	[ "$(tail -n 1 "$work/err")" = "app-restore: $3" ] ||
		fail "$2 was refused for another reason: $(tail -n 1 "$work/err")"
	printf '[ajo] refused: %s (%s)\n' "$2" "$3"
}

# An archive its sidecar does not vouch for is never listed or extracted.
reset
cp "$fixtures/good.tar.gz" "$work/archives/unverified.tar.gz"
for sidecar in mismatched missing; do
	if [ "$sidecar" = mismatched ]; then
		printf '%064d  unverified.tar.gz\n' 0 > "$work/archives/unverified.tar.gz.sha256"
	else
		rm -f -- "$work/archives/unverified.tar.gz.sha256"
	fi
	if "$work/app-restore" demo "$work/archives/unverified.tar.gz" 2> /dev/null; then
		fail "an archive with a $sidecar checksum was restored"
	fi
	[ "$(cat "$data/demo/db")" = live ] && [ ! -e "$work/calls" ] ||
		fail "an archive with a $sidecar checksum moved the leaf"
done
printf '[ajo] refused: archives with a mismatched or missing checksum\n'

reset
# The listing: each member other than the leaf must be a plain path, listed
# once under a directory listed before it, so that the extraction stays in the
# leaf, creates at most one entry per member and never writes through a
# symlink. BusyBox strips a leading "/" and everything up to a "/../" from
# member names, so such members list, and would land, outside the leaf.
unlisted='the archive creates a directory it does not list'
refused "$fixtures/traversal.tar.gz" 'a member with a .. component' "$unlisted"
refused "$fixtures/absolute.tar.gz" 'an absolute member' "$unlisted"
plain='the archive names a member by a path that is not plain'
refused "$fixtures/dot-component.tar.gz" 'a member with a . component' "$plain"
# These pass the directory rules, so only the component check refuses them.
# BusyBox 1.38 lists "demo/.." as an empty name; the guest's 1.37 lists it as
# it is.
refused "$(hostile empty-component 5 demo/ '' 5 demo// '')" 'a member with an empty component' "$plain"
dot_dot=$(hostile dot-dot 5 demo/ '' 0 demo/.. '')
if "$busybox" tar -tzf "$dot_dot" | grep -Fqx demo/..; then
	refused "$dot_dot" 'a member named ..' "$plain"
else
	refused "$dot_dot" 'a member named ..' "$unlisted"
fi
refused "$fixtures/unlisted-parent.tar.gz" 'a member whose directories are not listed' "$unlisted"
refused "$fixtures/under-symlink.tar.gz" 'a member under a symlink' "$unlisted"
# demo/s leads to demo/x, which the extractor makes last, climbing to the data
# root, so without the directory rules demo/s/planted would be made there.
planting=$(hostile planting 5 demo/ '' 2 demo/s x 2 demo/x ../../.. 0 demo/data '' \
	1 demo/s/planted demo/data)
refused "$planting" 'a hard link under a symlink that later climbs out' "$unlisted"
refused "$fixtures/link-escape.tar.gz" 'a hard link to a sibling, then a member of its name' \
	'the archive lists a member twice'
# A name with a newline would read as two members. This archive also carries
# a hard link out of the stage.
nl='
'
refused "$(hostile newline 5 demo/ '' 0 "demo/a${nl}demo/b" '' 1 demo/h "$data/other/x")" \
	'a name with a newline' 'cannot read the archive listing'
# A continuation line can read as a mode too. Where the plain listing escapes
# the newline (BusyBox 1.38), the verbose one then holds a line more, and each
# later member would take the type of the one before it: demo/s would read as
# the directory demo/d, and the hard link demo/s/planted would be made in the
# data root, as in the planting archive. The guest's 1.37 lists the
# continuation as a member of its own, outside the leaf.
shifted=$(hostile shifted 5 demo/ '' 0 "demo/a${nl}-rw-r--r-- x" '' 5 demo/d/ '' \
	2 demo/s x 2 demo/x ../../.. 0 demo/data '' 1 demo/s/planted demo/data)
if "$busybox" tar -tzf "$shifted" | grep -Fqx -- '-rw-r--r-- x'; then
	refused "$shifted" 'a newline whose next line reads as a mode' "$unlisted"
else
	refused "$shifted" 'a newline whose next line reads as a mode' 'cannot read the archive listing'
fi

# What the extraction made: the checks of it confine links, types and
# symlinks. The extraction runs in the stage's tree, next to the private copy
# of the archive. BusyBox 1.38 strips "/" and "../" from hard-link targets, so
# there such links fail to extract; the guest's 1.37 makes them, and only the
# checks refuse them.
mkdir -p "$work/probe/stage"
: > "$work/probe/x"
if "$busybox" unshare -r "$busybox" tar -oxzf "$(hostile probe 5 demo/ '' 1 demo/x ../x)" \
	-C "$work/probe/stage" 2> /dev/null
then
	direct='the archive links outside the App leaf'
else
	direct='the archive did not extract'
fi
refused "$(hostile absolute-link 5 demo/ '' 1 demo/x "$data/other/x")" 'an absolute hard link' "$direct"
refused "$(hostile climbing-link 5 demo/ '' 1 demo/x ../../other/x)" 'a ../ hard link' "$direct"
refused "$(hostile copy-link 5 demo/ '' 1 demo/x ../archive.tar.gz)" 'a hard link to the private copy' "$direct"
linked='the archive links outside the App leaf'
# Both BusyBox versions create climbing symlinks and hard links last, in
# archive order, so a hard link can resolve through such a symlink.
refused "$fixtures/link-chain.tar.gz" 'a hard link through a climbing symlink' "$linked"
refused "$(hostile symlink-link 5 demo/ '' 2 demo/up ../../.. 1 demo/s demo/up/other/sym)" \
	'a hard link to a sibling symlink' "$linked"
leaves_leaf='the archive carries a symlink that leaves the App leaf'
refused "$(hostile absolute-symlink 5 demo/ '' 2 demo/l "$data/other")" 'an absolute symlink' "$leaves_leaf"
refused "$(hostile climbing-symlink 5 demo/ '' 5 demo/d/ '' 2 demo/d/l ../../other)" \
	'a symlink that climbs out' "$leaves_leaf"
refused "$fixtures/fifo.tar.gz" 'a FIFO' \
	'the archive carries an entry that is not a file, directory or symlink'
one_leaf='the archive does not hold one App leaf'
refused "$fixtures/empty.tar.gz" 'an empty archive' "$one_leaf"
refused "$fixtures/leaf-file.tar.gz" 'a leaf that is a file' "$one_leaf"
refused "$fixtures/leaf-link.tar.gz" 'a leaf that is a symlink to the data root' "$one_leaf"

mkdir -p "$work/many/demo" "$work/zeros/demo"
(cd "$work/many/demo" && seq 1 50000 | xargs touch)
/bin/busybox tar -czf "$work/many.tar.gz" -C "$work/many" demo
rm -rf -- "$work/many"
refused "$work/many.tar.gz" '50,001 entries' 'the archive holds more entries than an App leaf may'
truncate -s 536870913 "$work/zeros/demo/zeros"
/bin/busybox tar -czf "$work/zeros.tar.gz" -C "$work/zeros" demo
rm -rf -- "$work/zeros"
refused "$work/zeros.tar.gz" 'members above 512 MiB' 'the archive holds more bytes than an App leaf may'
# 4,500 names of about 3.8 KB each, well under the entry quota: the names
# the listing check keeps are bounded by bytes too.
part=$(printf '%0200d' 0)
deep=$work/names/demo
for _level in $(seq 1 18); do deep=$deep/$part; done
mkdir -p "$deep"
(cd "$deep" && seq -w 1 4500 | sed "s/^/$part/" | xargs touch)
/bin/busybox tar -czf "$work/names.tar.gz" -C "$work/names" demo
rm -rf -- "$work/names"
refused "$work/names.tar.gz" 'more than 16 MiB of names' 'the archive names more bytes than a restore reads'

# The copy stops at what a backup capture may write for one leaf, here 1 KiB.
limits=$work/etc/ajo-resource-limits.conf
cp "$limits" "$work/limits"
sed -i 's/^AJO_BACKUP_WRITE_KIB_HEADROOM=.*/AJO_BACKUP_WRITE_KIB_HEADROOM=1/' "$limits"
head -c 1025 /dev/zero > "$work/large.tar.gz"
refused "$work/large.tar.gz" 'an archive above the copy bound' \
	'the archive is larger than a backup of an App leaf'
mv -f -- "$work/limits" "$limits"
# The byte bound counts what the members hold; the quota counts the blocks the
# leaf takes. Here the quota is 64 KiB, and 30 one-byte members plus one that
# brings the bytes to exactly 64 KiB pass every earlier check but take a block
# each (at the guest's 512 MiB, 49,997 such members take about 708 MiB).
mkdir -p "$work/small/demo"
for small in $(seq 1 30); do printf x > "$work/small/demo/$small"; done
head -c "$((65536 - 30))" /dev/zero > "$work/small/demo/fill"
/bin/busybox tar -czf "$work/small.tar.gz" -C "$work/small" demo
rm -rf -- "$work/small"
cp "$limits" "$work/limits"
sed -i 's/^AJO_APP_QUOTA_KIB=.*/AJO_APP_QUOTA_KIB=64/' "$limits"
refused "$work/small.tar.gz" 'small members whose blocks exceed the quota' \
	'the restored leaf uses more than an App leaf may'
mv -f -- "$work/limits" "$limits"

: > "$work/floor-fails"
refused "$fixtures/good.tar.gz" 'a host below its storage floor' 'the host storage reserve is unavailable'
reset
: > "$work/ps-fails"
refused "$fixtures/good.tar.gz" 'a failed running check' 'cannot read which Apps are running'

reset
restore "$fixtures/good.tar.gz" || fail "a stopped App was not restored: $(cat "$work/err")"
[ "$(cat "$data/demo/data")" = restored ] || fail 'restored bytes differ'
[ "$(readlink "$data/demo/link")" = data ] || fail 'the in-leaf symlink did not restore'
[ "$(stat -c %i "$data/demo/pair")" = "$(stat -c %i "$data/demo/data")" ] ||
	fail 'the in-leaf hard link did not restore'
set -- "$data"/.demo.pre-restore.*
[ "$#" -eq 1 ] && [ "$(cat "$1/db")" = live ] || fail 'the previous leaf was not set aside'
[ "$(leaves)" = "${1##*/} demo other " ] || fail 'the stage was left behind'
[ ! -e "$work/calls" ] || fail 'a stopped App was stopped or resumed'
case $(cat "$work/owned") in
	"chown -R -h 1000:1000 -- $data/.demo.restore."*"/tree/demo
chown 1000:0 -- $data/.demo.restore."*/tree/demo) ;;
	*) fail 'the restored leaf was not given to the App user' ;;
esac
printf '[ajo] a stopped App restores with its symlink and hard link and keeps the old leaf\n'

# The restore reads only its private copy: an archive put at the path once
# the copy is made is never hashed, listed, counted or extracted.
for swap in "$planting" "$work/zeros.tar.gz"; do
	reset
	cp "$swap" "$work/swap.tar.gz"
	restore "$fixtures/good.tar.gz" ||
		fail "a swapped archive stopped the restore: $(cat "$work/err")"
	[ ! -e "$work/swap.tar.gz" ] || fail 'the archive was not swapped'
	[ "$(cat "$data/demo/data")" = restored ] && [ ! -e "$data/demo/s" ] ||
		fail 'the swapped archive was restored'
	[ ! -e "$data/planted" ] || fail 'the swapped archive planted a file in the data root'
done
printf '[ajo] an archive swapped after the copy is never read\n'

# Directories the archive makes read-only restore with their contents.
reset
restore "$fixtures/read-only.tar.gz" ||
	fail "an archive with read-only directories was not restored: $(cat "$work/err")"
[ "$(stat -c %a "$data/demo/cache")" = 555 ] && [ "$(stat -c %a "$data/demo/sealed")" = 0 ] &&
	[ "$(cat "$data/demo/cache/entry")" = cached ] &&
	[ "$("$busybox" unshare -r cat "$data/demo/sealed/entry")" = sealed ] ||
	fail 'the read-only directories did not restore with their contents'
printf '[ajo] read-only directories restore with their contents\n'

# A running App is not touched while another holder has the deploy lock.
reset
: > "$work/running"
exec 7> "$lock"
/bin/busybox flock 7
# exec, not a redirection on the call: ash would keep a saved copy of fd 7.
(exec 7>&-; restore "$fixtures/good.tar.gz") &
child=$!
for _attempt in $(seq 1 100); do [ ! -f "$work/lock-waiting" ] || break; sleep 0.05; done
[ -f "$work/lock-waiting" ] || fail 'the restore never asked for the deploy lock'
sleep 0.3
[ ! -e "$work/calls" ] || fail 'the restore stopped the App while the deploy lock was held'
[ "$(cat "$data/demo/db")" = live ] || fail 'the restore moved the leaf while the deploy lock was held'
exec 7>&-
wait "$child" || fail "a running App was not restored: $(cat "$work/err")"
child=
[ "$(cat "$data/demo/data")" = restored ] || fail 'the running App kept its old leaf'
[ "$(cat "$work/calls")" = "$(printf 'stop\nresume')" ] ||
	fail 'a running App was not stopped and resumed exactly once'
printf '[ajo] a running App restores after the deploy lock is released, stopped and resumed once\n'
