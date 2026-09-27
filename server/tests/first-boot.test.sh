#!/bin/sh
# first-boot's atomic publication of the host key pair, the private receipt and
# the public host state. Every tool call it makes is numbered so that each one
# can fail in turn.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
AJO_KEYGEN=$(command -v ssh-keygen) || fail 'required command not found: ssh-keygen'
export AJO_KEYGEN
# Everything first-boot defines before its main sequence starts.
awk '
	$0 == "if [ -r \"$dmi_path\" ] && [ ! -L \"$dmi_path\" ]; then" { found = 1; exit }
	{ print }
	END { exit found ? 0 : 1 }
' "$root/src/guest/first-boot.sh" > "$work/first-boot" || fail 'cannot find the first-boot main sequence'
mkdir "$work/bin"
cat > "$work/mock" <<'MOCK'
#!/bin/sh
# Appends each call to the world's call log, whose line number numbers it. Call
# number $AJO_FAULT fails or, in the mode and bytes faults, runs and then leaves
# its last argument world-writable or with a byte appended. The boot runs as
# root, so every file is root's.
set -eu
world=$AJO_WORLD
tool=${0##*/}
[ "$tool" != busybox ] || { tool=$1; shift; }
call=$(printf '%s' "$tool $*" | tr '\n' ' ')
exec 7>> "$world/calls"
/bin/busybox flock 7
printf '%s\n' "$call" >&7
count=$(wc -l < "$world/calls")
exec 7>&-
fault=
if [ "$count" = "${AJO_FAULT:-0}" ]; then
	fault=$AJO_FAULT_MODE
	printf '%s\n' "$call" > "$world/fault"
fi
[ "$fault" != fail ] || exit 1
for path do :; done
case $tool in
	ssh-keygen) "$AJO_KEYGEN" "$@" ;;
	chown) ;;
	stat) /bin/busybox stat -c "$(printf '%s' "$2" | sed 's/%u:%g/0:0/')" "$path" ;;
	*) /bin/busybox "$tool" "$@" ;;
esac
case $fault in
	mode) chmod 0666 "$path" ;;
	bytes) printf 'x\n' >> "$path" ;;
esac
MOCK
chmod 0755 "$work/mock"
for tool in busybox ssh-keygen; do ln -s "$work/mock" "$work/bin/$tool"; done

# world <name>: a host whose private and public state directories are empty.
world() {
	w=$work/$1
	receipt=$w/var/lib/ajo/first-boot.receipt
	state=$w/var/lib/ajo-state/host.tsv
	key=$w/etc/ssh/ssh_host_ed25519_key
	AJO_WORLD=$w
	export AJO_WORLD
	mkdir -p "$w/lib" "$w/etc/ssh" "$w/var/lib/ajo" "$w/var/lib/ajo-state"
	chmod 0755 "$w/etc" "$w/etc/ssh" "$w/var/lib/ajo-state"
	chmod 0700 "$w/var/lib/ajo"
	for source in "$work/first-boot" "$root/src/guest/lib.sh" "$root/src/guest/boot-record.sh"; do
		sed -e "s|/bin/busybox|$work/bin/busybox|g" -e "s|/usr/bin/ssh-keygen|$work/bin/ssh-keygen|g" \
			-e "s|/usr/local/libexec/ajo/|$w/lib/|g" -e "s|=/etc\$|=$w/etc|" -e "s|/etc/|$w/etc/|g" \
			-e "s|/var/lib/|$w/var/lib/|g" -e "s|/home/|$w/home/|g" "$source" > "$w/lib/${source##*/}"
	done
}
# boot <fault> <mode> <command>...: runs first-boot functions in a fresh shell
# for a ready host, with call <fault> faulted (0: none).
boot() {
	: > "$w/calls"
	rm -f "$w/fault"
	# The sourced first-boot functions read these values.
	# shellcheck disable=SC2034
	(
		AJO_FAULT=$1
		AJO_FAULT_MODE=$2
		export AJO_FAULT AJO_FAULT_MODE
		shift 2
		# shellcheck source=/dev/null
		. "$w/lib/first-boot"
		machine_id=0123456789abcdef0123456789abcdef
		host_key_fingerprint=SHA256:fixture
		dmi_vendor=DigitalOcean
		instance_id=123456
		applied_hostname=app.example
		authorized_key_count=1
		growth_occurred=yes
		filesystem_size_bytes=1048576
		"$@"
	)
}
# invalid <kind>: a ready publication that claims no filesystem growth outcome.
# It runs inside boot, which sources the functions and reads the values.
# shellcheck disable=SC2034,SC2329
invalid() {
	receipt_result=ready
	receipt_reason=
	growth_occurred=unavailable
	atomic_write "$1"
}
owned() { "$work/bin/busybox" stat -c %u:%g:%a "$1"; }
# temps <label>: no temporary file is left beside the published ones.
temps() {
	[ -z "$(find "$w/etc" "$w/var/lib" -name '.ajo.*')" ] || fail "$1 left a temporary file"
}
# faulted <label>: the failure of the last boot followed an injected fault.
faulted() { [ -s "$w/fault" ] || fail "$1 failed without a fault"; }
# ordered <label>: the last boot hashed, synced and renamed as stdin lists,
# with world paths relative and temporary names as TEMP.
ordered() {
	grep -E '^(sync|mv|sha256sum) ' "$w/calls" |
		sed -e "s|$w||g" -e 's|/\.ajo\.[^ /]*\.[A-Za-z0-9]\{6\}|/TEMP|g' > "$work/sequence"
	cat > "$work/sequence-expected"
	cmp -s "$work/sequence" "$work/sequence-expected" ||
		fail "$1 is not synced, renamed and read back in order: $(cat "$work/sequence")"
}

# The private receipt is published before the public state that repeats it,
# each synced before its rename and read back after the directory is synced.
world publish
boot 0 fail publish_receipt degraded boot_interrupted || fail 'a degraded receipt was not published'
cp -p "$receipt" "$work/old.receipt"
cp -p "$state" "$work/old.state"
boot 0 fail publish_receipt ready '' || fail 'a ready receipt was not published'
cp -p "$receipt" "$work/new.receipt"
cp -p "$state" "$work/new.state"
{ grep -Fqx 'result	ready' "$receipt" && grep -Fqx 'result	ready' "$state"; } || fail 'the ready publication did not land'
[ "$(owned "$receipt") $(owned "$state")" = '0:0:600 0:0:644' ] ||
	fail "the receipt is not private or the state not public: $(owned "$receipt") $(owned "$state")"
temps 'a clean publication'
ordered 'the publication' <<'EOF'
sha256sum /var/lib/ajo/TEMP
sync /var/lib/ajo/TEMP
mv -f -- /var/lib/ajo/TEMP /var/lib/ajo/first-boot.receipt
sync /var/lib/ajo
sha256sum /var/lib/ajo/first-boot.receipt
sha256sum /var/lib/ajo-state/TEMP
sync /var/lib/ajo-state/TEMP
mv -f -- /var/lib/ajo-state/TEMP /var/lib/ajo-state/host.tsv
sync /var/lib/ajo-state
sha256sum /var/lib/ajo-state/host.tsv
EOF
cp "$w/calls" "$work/clean-calls"

# Every call failing in turn leaves each file old or new, never partial and
# never with other modes, and the new state only behind the new receipt.
fault=1
: > "$work/faults"
while :; do
	cp -p "$work/old.receipt" "$receipt"
	cp -p "$work/old.state" "$state"
	if boot "$fault" fail publish_receipt ready '' 2>/dev/null; then
		[ ! -e "$w/fault" ] || fail "the publication ignored a failed call: $(cat "$w/fault")"
		break
	fi
	faulted 'the publication'
	cat "$w/fault" >> "$work/faults"
	at="call $fault ($(cut -c1-60 "$w/fault"))"
	cmp -s "$receipt" "$work/new.receipt" || cmp -s "$receipt" "$work/old.receipt" || fail "$at left a partial receipt"
	cmp -s "$state" "$work/new.state" || cmp -s "$state" "$work/old.state" || fail "$at left a partial state"
	if cmp -s "$state" "$work/new.state" && ! cmp -s "$receipt" "$work/new.receipt"; then
		fail "$at published the state before its receipt"
	fi
	[ "$(owned "$receipt") $(owned "$state")" = '0:0:600 0:0:644' ] || fail "$at changed a published mode"
	temps "$at"
	fault=$((fault + 1))
done
for step in mktemp sha256sum chown chmod stat awk sync mv; do
	[ "$(grep -c "^$step " "$work/faults")" -ge 2 ] || fail "the fault walk did not fail $step in both publications"
done

# Content that does not validate is never published.
for kind in receipt state; do
	cp -p "$work/old.receipt" "$receipt"
	cp -p "$work/old.state" "$state"
	if boot 0 fail invalid "$kind" 2>/dev/null; then fail "an invalid $kind was published"; fi
	cmp -s "$receipt" "$work/old.receipt" || fail "an invalid $kind replaced the receipt"
	cmp -s "$state" "$work/old.state" || fail "an invalid $kind replaced the state"
	temps "an invalid $kind"
done

# A mode that did not land is refused before the rename; a rename that did not
# land as written, in bytes or mode, is reported rather than trusted.
for kind in receipt state; do
	case $kind in receipt) target=$receipt ;; state) target=$state ;; esac
	chmod_call=$(awk -v temp="/.ajo.${target##*/}." '$1 == "chmod" && index($NF, temp) { print NR }' "$work/clean-calls")
	rename_call=$(awk -v target="$target" '$1 == "mv" && $NF == target { print NR }' "$work/clean-calls")
	cp -p "$work/old.receipt" "$receipt"
	cp -p "$work/old.state" "$state"
	if boot "$chmod_call" mode publish_receipt ready '' 2>/dev/null; then fail "the $kind was published with a mode that did not land"; fi
	faulted "the $kind chmod"
	cmp -s "$target" "$work/old.$kind" || fail "the $kind was renamed with a mode that did not land"
	temps "the $kind chmod"
	for altered in bytes mode; do
		if boot "$rename_call" "$altered" publish_receipt ready '' 2>/dev/null; then
			fail "the $kind was trusted after its rename landed other $altered"
		fi
		faulted "the $kind rename"
	done
done

# The host key pair appears whole, root's, private at 0600 and public at 0644,
# or not at all: both halves are synced before the public one is renamed and
# each is read back after its rename, and every call failing in turn rolls both
# halves back.
world key
boot 0 fail atomic_write host_key || fail 'the host key pair was not generated'
[ "$(owned "$key") $(owned "$key.pub")" = '0:0:600 0:0:644' ] || fail 'the host key pair has other modes'
[ "$("$AJO_KEYGEN" -y -f "$key" | cut -d' ' -f1-2)" = "$(cut -d' ' -f1-2 "$key.pub")" ] ||
	fail 'the published host keys are not one pair'
temps 'a clean host key'
ordered 'the host key pair' <<'EOF'
sha256sum /etc/ssh/TEMP
sha256sum /etc/ssh/TEMP.pub
sync /etc/ssh/TEMP /etc/ssh/TEMP.pub
mv -f -- /etc/ssh/TEMP.pub /etc/ssh/ssh_host_ed25519_key.pub
sha256sum /etc/ssh/ssh_host_ed25519_key.pub
sync /etc/ssh
mv -f -- /etc/ssh/TEMP /etc/ssh/ssh_host_ed25519_key
sync /etc/ssh
sha256sum /etc/ssh/ssh_host_ed25519_key
sha256sum /etc/ssh/ssh_host_ed25519_key.pub
EOF
# A rename of either half that did not land as written is reported; one that
# landed with another mode is rolled back with its pair.
cp "$w/calls" "$work/key-calls"
for half in "$key.pub" "$key"; do
	rename_call=$(awk -v target="$half" '$1 == "mv" && $NF == target { print NR }' "$work/key-calls")
	for altered in bytes mode; do
		rm -f "$key" "$key.pub"
		if boot "$rename_call" "$altered" atomic_write host_key 2>/dev/null; then
			fail "the host key was trusted after ${half##*/} landed other $altered"
		fi
		faulted "the ${half##*/} rename"
	done
	[ ! -e "$key" ] && [ ! -e "$key.pub" ] || fail "${half##*/} renamed with another mode left half a pair"
done
fault=1
: > "$work/faults"
while :; do
	rm -f "$key" "$key.pub"
	if boot "$fault" fail atomic_write host_key 2>/dev/null; then
		[ ! -e "$w/fault" ] || fail "the host key ignored a failed call: $(cat "$w/fault")"
		break
	fi
	faulted 'the host key'
	cat "$w/fault" >> "$work/faults"
	at="call $fault ($(cut -c1-60 "$w/fault"))"
	[ ! -e "$key" ] && [ ! -e "$key.pub" ] || fail "$at left half a host key pair"
	temps "$at"
	fault=$((fault + 1))
done
for step in mktemp rm ssh-keygen chown chmod stat sha256sum sync mv; do
	grep -q "^$step " "$work/faults" || fail "the fault walk did not fail $step for the host key"
done
# Half a pair left by an interrupted boot is never completed or replaced.
cp "$work/new.state" "$key.pub"
rm -f "$key"
if boot 0 fail atomic_write host_key 2>/dev/null; then fail 'a host key was generated beside a stray public half'; fi
[ ! -e "$key" ] || fail 'a private key was generated beside a stray public half'
cmp -s "$key.pub" "$work/new.state" || fail 'a stray public half was replaced'
printf '[ajo] first-boot publication contracts passed\n'
