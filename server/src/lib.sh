#!/bin/sh
# Helpers shared by image.sh and inputs.sh; sourcing runs nothing.

# Every command the image build needs on the builder. The snapshot phase hashes
# each one into the builder identity.
# shellcheck disable=SC2034
builder_tools='awk blockdev bzip2 cat chattr chmod chown chroot cp dd du e2fsck
env find git gpg grep id ln lsattr mkdir mkfs.ext4 mktemp mknod mount mv partx
qemu-img qemu-nbd readlink rm sfdisk sha256sum sleep sort stat sync tar timeout
umount uname unshare wc'

prefix_stream() {
	prefix=$1
	line=
	while IFS= read -r line || [ -n "$line" ]; do
		printf '%s%s\n' "$prefix" "$line"
	done
}

log() {
	printf '%s\n' "$@" | prefix_stream '[ajo] '
}

error() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}

die() {
	error "$@"
	exit 1
}

# Print a captured tool log as error lines, then stop.
die_with_log() {
	[ ! -f "$2" ] || prefix_stream '[ajo] [error] ' < "$2" >&2
	die "$1"
}

require() {
	for required_tool; do
		command -v "$required_tool" >/dev/null 2>&1 ||
			die "required command is unavailable: $required_tool"
	done
}

sha256_file() {
	hash_output=$(sha256sum "$1") || die "cannot hash ${1##*/}"
	printf '%s\n' "${hash_output%% *}"
}

# Print "name version arch" for each package in an APK installed database,
# sorted; fail on a record without all three.
apk_packages() {
	apk_packages_list=$(awk '
		BEGIN {
			RS = ""
			FS = "\n"
			OFS = "\t"
		}
		{
			name = version = arch = ""
			for (line = 1; line <= NF; line++) {
				if ($line ~ /^P:/)
					name = substr($line, 3)
				else if ($line ~ /^V:/)
					version = substr($line, 3)
				else if ($line ~ /^A:/)
					arch = substr($line, 3)
			}
			if (!name || !version || !arch)
				invalid = 1
			else
				print name, version, arch
		}
		END { exit invalid }
	' "$1") || return 1
	printf '%s\n' "$apk_packages_list" | LC_ALL=C sort
}

# Succeed when an apk_packages listing names exactly the package files
# ("name-version.apk") an inputs lock pins, each once.
packages_match_lock() {
	awk -F '\t' '
		FILENAME == ARGV[1] {
			if ($1 ~ /[.]apk$/) {
				file = $1
				sub(/.*\//, "", file)
				locked[file]++
			}
			next
		}
		{ installed[$1 "-" $2 ".apk"]++ }
		END {
			for (file in locked)
				if (locked[file] != 1 || installed[file] != 1)
					exit 1
			for (file in installed)
				if (!(file in locked))
					exit 1
		}
	' "$2" "$1"
}
