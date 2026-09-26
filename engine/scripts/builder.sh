#!/bin/sh
# Provision pinned inputs and run commands in a disposable Alpine builder.
set -eu
LC_ALL=C
export LC_ALL
# Explicit checkout paths must not inherit another repository's Git state.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
	GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE GIT_GRAFT_FILE \
	GIT_REPLACE_REF_BASE GIT_NO_REPLACE_OBJECTS GIT_IMPLICIT_WORK_TREE GIT_PREFIX
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
LOCK=$REPO/scripts/builder.lock
BASE=alpine-minirootfs-3.24.1-x86_64.tar.gz
PATH_IN_BUILDER=/usr/lib/ninja-build/bin:/usr/sbin:/usr/bin:/sbin:/bin
fail() { printf '[ajo] [error] builder: %s\n' "$*" >&2; exit 1; }
usage() {
	cat <<'EOF'
Usage: scripts/builder.sh fetch|prepare|run STATE [COMMAND ...]
  fetch    Download the locked inputs and pinned test262 into a new STATE.
  prepare  Verify inputs and install a fresh rootfs offline in that STATE.
  run      Execute COMMAND in the prepared, network-isolated builder.
STATE must be an absolute directory outside the checkout, dedicated to this
builder. Source and rootfs are read-only during run; /root/ajo persists in STATE/work. Receipts
go to STATE/receipts, which run never mounts. Commands start at /source.
Only the checkout, test262 and dedicated builder state are mounted; ignored
files within the checkout are also visible.
Run from a Linux host with bwrap, curl, git, python3, sha256sum and tar available.
EOF
}
case ${1:-} in -h|--help) usage; exit 0 ;; esac
[ "$#" -ge 2 ] || { usage >&2; exit 1; }
ACTION=$1
STATE=$2
shift 2
case "$ACTION" in fetch|prepare) [ "$#" -eq 0 ] || fail "$ACTION does not accept a command" ;; run) [ "$#" -gt 0 ] || fail 'run requires a command' ;; *) fail "unknown action: $ACTION" ;; esac
case "$STATE" in /*) ;; *) fail 'STATE must be absolute' ;; esac
[ "$STATE" != / ] || fail 'STATE must be a dedicated directory'
for tool in bwrap git python3 sha256sum tar awk sort; do command -v "$tool" >/dev/null || fail "$tool is missing"; done
[ "$(uname -m)" = x86_64 ] || fail 'builder requires an x86_64 host'
# The lock is data, never sourced as shell code. Names remain single basenames.
awk -F '\t' '
NR == 1 { if ($0 != "ajo.builder.inputs/v1") exit 1; next }
NF != 4 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9.+_-]*$/ || seen[$1]++ ||
length($2) != 64 || $2 ~ /[^0-9a-f]/ || $3 !~ /^[1-9][0-9]*$/ { exit 1 }
$4 != "https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/x86_64/" $1 &&
$4 != "https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/" $1 &&
$4 != "https://dl-cdn.alpinelinux.org/alpine/v3.24/community/x86_64/" $1 { exit 1 }
NR == 2 && $1 != "alpine-minirootfs-3.24.1-x86_64.tar.gz" { exit 1 }
NR > 2 && $1 !~ /\.apk$/ { exit 1 }
END { if (NR < 3) exit 1 }
' "$LOCK" || fail 'invalid input lock'
LOCK_HASH=$(sha256sum "$LOCK")
LOCK_HASH=${LOCK_HASH%% *}
PIN=$(awk -F '\t' 'NR == 2 { print $8; exit }' "$REPO/scripts/test262.should-pass.tsv")
[ "${#PIN}" = 40 ] || fail 'invalid test262 pin'
case "$PIN" in *[!0-9a-f]*) fail 'invalid test262 pin' ;; esac
if [ "$ACTION" = fetch ]; then
	[ ! -e "$STATE" ] && [ ! -L "$STATE" ] || fail 'fetch requires a new STATE'
	mkdir -p "$(dirname -- "$STATE")"
	mkdir "$STATE" || fail 'fetch requires a new STATE'
else
	[ -d "$STATE" ] && [ ! -L "$STATE" ] || fail 'STATE is missing or a symlink'
fi
STATE=$(CDPATH='' cd -- "$STATE" && pwd -P)
# Every run mounts the checkout, so a STATE inside it would expose the receipts.
case "$STATE/" in "$REPO"/*) fail 'STATE must be outside the checkout' ;; esac
[ "$ACTION" != fetch ] || printf '%s\n' "$LOCK_HASH" > "$STATE/identity"
[ -f "$STATE/identity" ] && [ ! -L "$STATE/identity" ] || fail 'STATE has no builder identity'
[ "$(cat "$STATE/identity")" = "$LOCK_HASH" ] || fail 'STATE belongs to different inputs; use a new directory'
mkdir "$STATE/active" 2>/dev/null || fail 'STATE is busy; an active or interrupted command owns it'
# Called by the exit trap; resetting traps inside it confuses ShellCheck.
# shellcheck disable=SC2329
unlock() {
	result=$?
	trap - 0 1 2 15
	rmdir "$STATE/active" || result=1
	exit "$result"
}
trap 'unlock' EXIT
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15
for entry in inputs rootfs test262 work receipts; do
	[ ! -L "$STATE/$entry" ] || fail "STATE/$entry must not be a symlink"
done
verify_file() {
	[ -f "$STATE/inputs/$1" ] && [ ! -L "$STATE/inputs/$1" ] || fail "input missing: $1"
	[ "$(wc -c < "$STATE/inputs/$1" | tr -d ' ')" = "$3" ] || fail "input size mismatch: $1"
	sum=$(sha256sum "$STATE/inputs/$1")
	[ "${sum%% *}" = "$2" ] || fail "input hash mismatch: $1"
}
if [ "$ACTION" = fetch ]; then
	command -v curl >/dev/null || fail 'curl is missing'
	mkdir "$STATE/inputs"
	while IFS="$(printf '\t')" read -r name hash size url; do
		[ "$name" != 'ajo.builder.inputs/v1' ] || continue
		printf '[ajo] fetching %s\n' "$name"
		curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
			--connect-timeout 20 --max-time 300 --output "$STATE/inputs/$name" "$url" || fail "download failed: $name"
		verify_file "$name" "$hash" "$size"
	done < "$LOCK"
	git --git-dir="$STATE/test262/.git" --work-tree="$STATE/test262" -c core.hooksPath=/dev/null -c core.autocrlf=false init -q "$STATE/test262"
	git -C "$STATE/test262" --work-tree=. -c core.hooksPath=/dev/null -c core.autocrlf=false fetch -q --depth=1 https://github.com/tc39/test262.git "$PIN" || fail 'test262 fetch failed'
	git -C "$STATE/test262" --work-tree=. -c core.hooksPath=/dev/null -c core.autocrlf=false checkout -q --detach FETCH_HEAD
	printf '[ajo] inputs fetched; prepare installs them offline\n'
	exit 0
fi
# Reject unlisted inputs; the builder sees only the verified lock.
for file in "$STATE/inputs/"* "$STATE/inputs/".[!.]* "$STATE/inputs/"..?*; do
	[ -e "$file" ] || [ -L "$file" ] || continue
	name=${file##*/}
	awk -F '\t' -v name="$name" 'NR > 1 && $1 == name { found = 1 } END { exit !found }' "$LOCK" || fail "unlisted input: $name"
done
# Verify the complete lock before executing any code from the builder.
while IFS="$(printf '\t')" read -r name hash size url; do
	[ "$name" != 'ajo.builder.inputs/v1' ] || continue
	verify_file "$name" "$hash" "$size"
done < "$LOCK"
sh "$REPO/scripts/test262.sh" "$STATE/test262" "$REPO/scripts/test262.should-pass.tsv" >/dev/null
if [ "$ACTION" = prepare ]; then
	for entry in rootfs work receipts rootfs.sha256 prepared; do
		[ ! -e "$STATE/$entry" ] && [ ! -L "$STATE/$entry" ] || fail "prepare requires a new $entry; use a new STATE"
	done
	mkdir "$STATE/rootfs" "$STATE/work" "$STATE/receipts"
	tar -xzf "$STATE/inputs/$BASE" -C "$STATE/rootfs"
	mkdir -p "$STATE/rootfs/source" "$STATE/rootfs/root/ajo" "$STATE/rootfs/root/test262"
	# Install exactly the packages the lock names.
	while IFS="$(printf '\t')" read -r name rest; do
		case "$name" in *.apk) set -- "$@" "/inputs/$name" ;; esac
	done < "$LOCK"
	# No resolver, host network, or writable host paths other than this rootfs.
	bwrap --unshare-all --die-with-parent --uid 0 --gid 0 \
		--bind "$STATE/rootfs" / --ro-bind "$STATE/inputs" /inputs \
		--proc /proc --dev /dev --tmpfs /tmp --clearenv \
		--setenv PATH "$PATH_IN_BUILDER" --setenv LC_ALL C \
		/bin/sh -ec 'apk add --no-network --repositories-file /dev/null --no-cache "$@"; apk info --repositories-file /dev/null -v > /builder-packages.unsorted; sort /builder-packages.unsorted > /builder-packages; rm /builder-packages.unsorted; cc --version > /builder-compiler' sh "$@" || fail 'offline provisioning failed'
	[ "$(cat "$STATE/rootfs/etc/alpine-release")" = 3.24.1 ] || fail 'provisioned Alpine release differs'
	python3 "$REPO/scripts/builder-tree.py" "$STATE/rootfs" > "$STATE/rootfs.sha256"
	printf '%s\n' "$LOCK_HASH" > "$STATE/prepared"
	printf '[ajo] builder prepared: %s\n' "$STATE"
	exit 0
fi
[ -f "$STATE/prepared" ] && [ ! -L "$STATE/prepared" ] && [ -d "$STATE/receipts" ] && [ ! -L "$STATE/rootfs.sha256" ] && [ "$(cat "$STATE/prepared")" = "$LOCK_HASH" ] || fail 'builder is not prepared'
CURRENT=$(python3 "$REPO/scripts/builder-tree.py" "$STATE/rootfs") || fail 'cannot fingerprint rootfs'
[ "$CURRENT" = "$(cat "$STATE/rootfs.sha256")" ] || fail 'prepared rootfs changed'
# Receipts live outside every sandbox mount, so a command cannot see or rewrite them.
RUN=$(mktemp -d "$STATE/receipts/run.XXXXXX")
cp "$LOCK" "$RUN/inputs.lock"
cp "$STATE/rootfs/builder-packages" "$RUN/packages.txt"
cp "$STATE/rootfs/builder-compiler" "$RUN/compiler.txt"
git -C "$REPO" --work-tree=. rev-parse HEAD > "$RUN/source-commit"
# Includes new source/tooling files during development, excluding local outputs.
python3 "$REPO/scripts/builder-tree.py" "$REPO" src runtime scripts tests patches vendor/quickjs vendor/tweetnacl > "$RUN/source.sha256"
git -C "$REPO" --work-tree=. status --porcelain --untracked-files=all > "$RUN/source-status"
printf '%s\n' "$@" > "$RUN/command.txt"
printf '%s\n' "$PIN" > "$RUN/test262-pin"
set +e
bwrap --unshare-all --die-with-parent --uid 0 --gid 0 --cap-add CAP_NET_ADMIN \
	--ro-bind "$STATE/rootfs" / --ro-bind "$REPO" /source \
	--tmpfs /root --bind "$STATE/work" /root/ajo --ro-bind "$STATE/test262" /root/test262 \
	--proc /proc --dev /dev --tmpfs /tmp --tmpfs /run --clearenv \
	--setenv PATH "$PATH_IN_BUILDER" --setenv LC_ALL C --setenv HOME /root \
	--setenv AJO_FETCH_NETNS 1 --setenv AJO_RELEASE_OUTPUT /root/ajo/dist \
	--setenv GIT_CONFIG_COUNT 2 --setenv GIT_CONFIG_KEY_0 safe.directory \
	--setenv GIT_CONFIG_VALUE_0 /root/test262 --setenv GIT_CONFIG_KEY_1 safe.directory \
	--setenv GIT_CONFIG_VALUE_1 /source --chdir /source \
	/bin/sh -c 'ip link set lo up || exit; exec "$@"' sh "$@"
STATUS=$?
set -e
printf '%s\n' "$STATUS" > "$RUN/status"
printf '[ajo] builder exit %s; receipt: %s\n' "$STATUS" "$RUN"
exit "$STATUS"
