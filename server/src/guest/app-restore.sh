#!/bin/sh
# app-restore <app> <archive.tar.gz>: put a verified backup back under the
# App's name. The archive must match its .sha256 sidecar -- an unverified
# restore is a guess, not a recovery -- and may only contain the App's own
# leaf, within the App's own quota. It is copied once into a private stage,
# then verified, extracted without privilege and checked there; only then is
# the current leaf set aside, never deleted: this tool restores data; only the
# operator deletes data.
set -u
LC_ALL=C
export LC_ALL
cd /

data_root=/var/lib/ajo-data
limits=/etc/ajo-resource-limits.conf
# The same five minutes a backup capture may take.
operation_timeout=300
# The listing check keeps every member name to find its directory; 16 MiB of
# names (336 bytes a name at the entry quota) keeps its memory small and fixed.
name_bytes_cap=16777216

app=${1:?usage: app-restore <app> <archive.tar.gz>}
archive=${2:?usage: app-restore <app> <archive.tar.gz>}
[ "$#" -eq 2 ] || {
	printf 'app-restore: takes exactly two arguments\n' >&2
	exit 1
}

# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh
app_name "$app" || {
	printf 'app-restore: refusing an invalid app name\n' >&2
	exit 1
}
# The path crosses into shell commands below: hold it to characters that
# cannot escape them.
case $archive in
	'' | *[!A-Za-z0-9/._-]* | *..*)
		printf 'app-restore: refusing an unsafe archive path\n' >&2
		exit 1
		;;
esac
[ -f "$archive" ] && [ ! -L "$archive" ] || {
	printf 'app-restore: the archive is not a regular file\n' >&2
	exit 1
}
[ -f "$archive.sha256" ] && [ ! -L "$archive.sha256" ] || {
	printf 'app-restore: no checksum sidecar beside the archive\n' >&2
	exit 1
}
expected=$(awk '{ print $1; exit }' "$archive.sha256")
case $expected in
	'' | *[!0-9a-f]*)
		printf 'app-restore: the checksum sidecar is not a checksum\n' >&2
		exit 1
		;;
esac
# shellcheck source=resource-limits.conf
. "$limits"

# Deploys, lifecycle verbs and backup captures hold this lock while they touch
# an App; the restore holds it from the storage check through the resume.
exec 9> /var/lib/ajo-ops/deploy/lock || exit 1
flock 9 || exit 1

# A restored leaf arrives whole, as a deployed App's full quota does.
doas /usr/local/libexec/ajo/app-boundary floor deploy 9>&- || {
	printf 'app-restore: the host storage reserve is unavailable\n' >&2
	exit 1
}

stamp=$(date +%s)
aside=$data_root/.$app.pre-restore.$stamp
stage=$data_root/.$app.restore.$stamp
copy=$stage/archive.tar.gz
tree=$stage/tree
leaf=$tree/$app
mkdir -m 0700 -- "$stage" || {
	printf 'app-restore: cannot create a fresh restore stage\n' >&2
	exit 1
}
stage_identity=$(stat -c '%d:%i' -- "$stage") || exit 1
# Every exit removes the stage, and only the exact one this run created.
# shellcheck disable=SC2329
remove_stage() {
	if [ ! -L "$stage" ] &&
		[ "$(stat -c '%d:%i' -- "$stage" 2>/dev/null)" = "$stage_identity" ]
	then
		podman unshare rm -rf -- "$stage" 9>&-
	fi
}
trap remove_stage EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -m 0700 -- "$tree" || exit 1

# The archive is read once, into the stage, no larger than a backup capture
# may write for one leaf: whoever else can write its path cannot change what
# is hashed, listed, counted and extracted below.
copy_cap=$((AJO_BACKUP_WRITE_KIB_HEADROOM * 1024))
/bin/busybox timeout "$operation_timeout" \
	/bin/busybox head -c "$((copy_cap + 1))" -- "$archive" > "$copy" 9>&- || {
	printf 'app-restore: cannot read the archive\n' >&2
	exit 1
}
[ "$(stat -c %s -- "$copy")" -le "$copy_cap" ] || {
	printf 'app-restore: the archive is larger than a backup of an App leaf\n' >&2
	exit 1
}
actual=$(sha256sum "$copy" 9>&-) || {
	printf 'app-restore: cannot hash the archive\n' >&2
	exit 1
}
actual=${actual%% *}
[ "$expected" = "$actual" ] || {
	printf 'app-restore: the archive does not match its checksum\n' >&2
	exit 1
}

# The listing keeps the extraction inside the stage and bounds what it
# creates: every member other than the leaf must be a plain relative path,
# listed once, whose directory is an earlier directory member, so every member
# is in the leaf, the extractor creates at most one entry per member, within
# the entry quota, and it never writes through a symlink. The verbose listing
# is read only for each member's type, and each of its lines must start with a
# mode: BusyBox prints names raw there, so a name with a newline, which would
# read as two members, is refused. awk runs both listings itself so that a
# failed or timed-out tar is read from its exit status.
refusal=$(awk -v app="$app" -v archive="$copy" -v limit="$operation_timeout" \
	-v max_entries="$AJO_APP_QUOTA_INODES" -v max_name_bytes="$name_bytes_cap" '
	function refuse(reason) { print reason; exit 1 }
	BEGIN {
		verbose = "/bin/busybox timeout " limit " /bin/busybox tar -tvzf " archive
		names = "/bin/busybox timeout " limit " /bin/busybox tar -tzf " archive
		while ((more = (verbose | getline line)) > 0) {
			if (++entries > max_entries)
				refuse("the archive holds more entries than an App leaf may")
			if (line !~ /^[-a-z][-a-zA-Z]{9} /)
				refuse("cannot read the archive listing")
			type[entries] = substr(line, 1, 1)
		}
		if (more < 0 || close(verbose))
			refuse("cannot read the archive")
		while ((more = (names | getline name)) > 0) {
			if (++member > entries)
				refuse("cannot read the archive listing")
			if ((name_bytes += length(name)) > max_name_bytes)
				refuse("the archive names more bytes than a restore reads")
			path = name
			sub(/\/$/, "", path)
			count = split(path, parts, "/")
			for (part = 1; part <= count; part++)
				if (parts[part] == "" || parts[part] == "." || parts[part] == "..")
					refuse("the archive names a member by a path that is not plain")
			if (path in seen)
				refuse("the archive lists a member twice")
			parent = substr(path, 1, length(path) - length(parts[count]) - 1)
			if (path != app && !((parent in seen) && seen[parent] == "d"))
				refuse("the archive creates a directory it does not list")
			seen[path] = type[member]
		}
		if (more < 0 || close(names) || member != entries)
			refuse("cannot read the archive listing")
	}
' 9>&-) || {
	printf 'app-restore: %s\n' "$refusal" >&2
	exit 1
}
# The bytes the members hold, read as the extractor would write them. tar's
# status arrives on its own line before the count, so a failed read is never
# taken for a size.
counted=$({ {
	/bin/busybox timeout "$operation_timeout" /bin/busybox tar -xOzf "$copy"
	printf 'status %s\n' "$?" >&3
} | wc -c; } 3>&1 9>&-)
# shellcheck disable=SC2086 # three words, each checked below
set -- $counted
[ "$#" -eq 3 ] && [ "$1 $2" = 'status 0' ] || {
	printf 'app-restore: cannot read the archive\n' >&2
	exit 1
}
[ "$3" -le "$((AJO_APP_QUOTA_KIB * 1024))" ] || {
	printf 'app-restore: the archive holds more bytes than an App leaf may\n' >&2
	exit 1
}

# The extraction and the checks of what it made run in a user namespace that
# maps only this account, as root (uid 0 there): they can write and read
# directories the archive makes read-only, while the kernel
# (fs.protected_hardlinks) still refuses a hard link to a file of another
# account unless this one may read and write it.
userns() { /bin/busybox unshare -r "$@" 9>&-; }
userns /bin/busybox timeout "$operation_timeout" \
	/bin/busybox tar -oxzf "$copy" -C "$tree" || {
	printf 'app-restore: the archive did not extract\n' >&2
	exit 1
}
# What the extraction made is checked before anything else trusts it. The
# tree must hold the leaf as a directory with nothing but files, directories
# and symlinks, all this account's own (it made every entry, so another owner
# is a hard link to someone else's file). Every name of a multiply-linked
# entry must be in the leaf: a hard link to one of this account's own files
# elsewhere has a name outside it. A symlink stays in the leaf when its target
# is relative and never climbs, since then every symlink it passes through
# descends too.
[ "$(ls -A -- "$tree")" = "$app" ] && [ -d "$leaf" ] && [ ! -L "$leaf" ] || {
	printf 'app-restore: the archive does not hold one App leaf\n' >&2
	exit 1
}
# shellcheck disable=SC2016 # the inner sh expands its own script
if ! odd=$(userns find "$leaf" ! -type f ! -type d ! -type l) ||
	! foreign=$(userns find "$leaf" ! -user 0) ||
	! links=$(userns find "$leaf" ! -type d -links +1 -exec stat -c '%i %h' {} +) ||
	! climbing=$(userns find "$leaf" -type l -exec sh -c '
		for link do
			target=$(readlink -- "$link") || { echo "$link"; continue; }
			case /$target/ in //* | */../*) echo "$link" ;; esac
		done' sh {} +)
then
	printf 'app-restore: cannot read the restored leaf\n' >&2
	exit 1
fi
[ -z "$odd" ] || {
	printf 'app-restore: the archive carries an entry that is not a file, directory or symlink\n' >&2
	exit 1
}
[ -z "$foreign" ] || {
	printf 'app-restore: the archive links to a file of another account\n' >&2
	exit 1
}
printf '%s\n' "$links" | awk '
	NF == 2 { paths[$1]++; count[$1] = $2 }
	END { for (inode in paths) if (paths[inode] != count[inode]) exit 1 }
' || {
	printf 'app-restore: the archive links outside the App leaf\n' >&2
	exit 1
}
[ -z "$climbing" ] || {
	printf 'app-restore: the archive carries a symlink that leaves the App leaf\n' >&2
	exit 1
}
# The quota counts the blocks the leaf takes, not the bytes counted above:
# many small members take a block each.
used=$(userns du -sk "$leaf") && used=${used%%[!0-9]*} && [ -n "$used" ] &&
	[ "$used" -le "$AJO_APP_QUOTA_KIB" ] || {
	printf 'app-restore: the restored leaf uses more than an App leaf may\n' >&2
	exit 1
}
# The leaf belongs to the App's user, as app-deploy creates it.
if ! podman unshare chown -R -h 1000:1000 -- "$leaf" 9>&- ||
	! podman unshare chown 1000:0 -- "$leaf" 9>&-
then
	printf 'app-restore: cannot give the restored leaf to the App\n' >&2
	exit 1
fi

# Read right before the stop, after an extraction that may take minutes: an
# App a restart policy brought back meanwhile is still stopped and resumed.
running=$(podman ps --format '{{.Names}}' 9>&-) || {
	printf 'app-restore: cannot read which Apps are running\n' >&2
	exit 1
}
was_running=
if printf '%s\n' "$running" | grep -Fqx "$app"; then
	was_running=yes
	podman stop "$app" >/dev/null 9>&- || {
		printf 'app-restore: cannot stop %s\n' "$app" >&2
		exit 1
	}
fi
if [ -e "$data_root/$app" ] || [ -L "$data_root/$app" ]; then
	podman unshare mv -- "$data_root/$app" "$aside" 9>&- || {
		printf 'app-restore: cannot set the current leaf aside\n' >&2
		exit 1
	}
fi
podman unshare mv -- "$leaf" "$data_root/$app" 9>&- || {
	printf 'app-restore: the restore failed; the previous leaf is %s\n' "$aside" >&2
	exit 1
}
if [ -n "$was_running" ]; then
	if ! /usr/local/libexec/ajo/app-launch --resume "$app" >/dev/null 9>&-; then
		printf 'app-restore: restored, but %s did not start\n' "$app" >&2
		exit 1
	fi
fi
printf 'app-restore: %s restored from %s\n' "$app" "$archive"
printf 'app-restore: the previous leaf was set aside at %s\n' "$aside"
exit 0
