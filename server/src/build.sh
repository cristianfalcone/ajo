#!/bin/sh
# Build the sealed DigitalOcean HostImage from the committed source. This file
# sources nothing from the checkout: it captures the commit's src into a
# private workspace and runs only that captured copy.
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
server_root=${script_dir%/*}
mono_root=${server_root%/*}

error() {
	printf '[ajo] [error] %s\n' "$1" >&2
}

die() {
	error "$1"
	exit 1
}

usage() {
	for usage_line in \
		'Usage: build.sh' \
		'' \
		'Build the sealed DigitalOcean HostImage from the committed source into' \
		'the current directory, with the admin archive src/admin.sh prepared' \
		'there for the same commit. Requires a prepared Alpine Linux builder.'
	do
		printf '%s%s\n' "$1" "$usage_line"
	done
}

# Git on the checkout with no system, global or hook configuration.
source_git() {
	env -i \
		HOME=/nonexistent \
		LC_ALL=C \
		PATH="$PATH" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		GIT_NO_REPLACE_OBJECTS=1 \
		git \
		-c "safe.directory=$mono_root" \
		-c core.hooksPath=/dev/null \
		-c core.fsmonitor=false \
		-C "$mono_root" "$@"
}

case $#:${1:-} in
	0:) ;;
	1:-h | 1:--help)
		usage '[ajo] '
		exit 0
		;;
	*)
		error 'build.sh takes no arguments'
		usage '[ajo] [error] ' >&2
		exit 2
		;;
esac

# Resolve HEAD once; every later phase builds exactly this commit.
command -v git >/dev/null 2>&1 || die 'required command is unavailable: git'
[ "$(source_git rev-parse --show-toplevel 2>/dev/null)" = "$mono_root" ] &&
	[ "$server_root" = "$mono_root/server" ] ||
	die 'HostImage source must be a Git checkout'
source_status=$(source_git status --porcelain=v1 --untracked-files=all \
	--ignore-submodules=all) || die 'cannot inspect source state'
[ -z "$source_status" ] ||
	die 'source must be fully committed before building a HostImage'
source_commit=$(source_git rev-parse --verify 'HEAD^{commit}') ||
	die 'cannot resolve source commit'
source_tree=$(source_git rev-parse --verify "$source_commit^{tree}") ||
	die 'cannot resolve source tree'
source_date_epoch=$(source_git show -s --format=%ct "$source_commit") ||
	die 'cannot resolve source commit timestamp'
source_entries=$(source_git ls-tree -r "$source_commit" -- server/src) ||
	die 'cannot list the committed source'
output_parent=$(pwd -P) || die 'cannot resolve image output directory'

# The captured workspace belongs to this process until image.sh takes it over;
# every later phase inherits this umask.
umask 077
work_dir=$(mktemp -d /tmp/ajo-image.XXXXXX) ||
	die 'cannot create the private image workspace'
trap 'rm -rf -- "$work_dir"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Write each committed blob as stored: no worktree bytes, attributes or
# filters. Only plainly named regular files cross, so a committed symlink
# cannot point the build at builder files. Each path keeps its exact bytes:
# git puts a tab before it and quotes a tab, newline or non-ASCII byte in it,
# but not a space, so a trailing space reaches the name check instead of
# shadowing another file.
tab=$(printf '\t')
while IFS=$tab read -r entry_meta entry_path; do
	case $entry_meta in
		'100644 blob '*) entry_access=0644 ;;
		'100755 blob '*) entry_access=0755 ;;
		*) die 'committed source contains a symlink or submodule' ;;
	esac
	entry_object=${entry_meta##* }
	case $entry_path in
		server/src/*) rel_path=${entry_path#server/} ;;
		*) die "committed source path is unsupported: $entry_path" ;;
	esac
	case /$rel_path/ in
		*[!A-Za-z0-9._/-]* | *//* | */./* | */../*)
			die "committed source path is unsupported: $rel_path"
			;;
	esac
	entry_file=$work_dir/source/$rel_path
	# A malformed tree can list one name twice; the later blob must not
	# replace the one a path-based read of the commit shows.
	[ ! -e "$entry_file" ] ||
		die "committed source path is duplicated: $rel_path"
	mkdir -p -- "${entry_file%/*}" ||
		die "cannot create the source directory for $rel_path"
	source_git cat-file blob "$entry_object" > "$entry_file" ||
		die "cannot capture committed source: $rel_path"
	chmod "$entry_access" "$entry_file" ||
		die "cannot set the mode of $rel_path"
done <<EOF
$source_entries
EOF
[ -f "$work_dir/source/src/image.sh" ] && [ -x "$work_dir/source/src/image.sh" ] ||
	die 'committed source has no executable src/image.sh'

# The admin archive admin.sh prepared from this commit, and the SHA-256 it
# recorded; the image phase checks the copy it installs against that record.
admin_dir=$output_parent/ajo-admin-$source_commit
[ -d "$admin_dir" ] && [ ! -L "$admin_dir" ] &&
	[ -f "$admin_dir/admin.oci" ] && [ ! -L "$admin_dir/admin.oci" ] ||
	die "no admin archive for $source_commit here: run src/admin.sh first"
admin_record=$(cat "$admin_dir/checksums.sha256") ||
	die 'cannot read the admin archive checksum'
admin_sha256=${admin_record%'  admin.oci'}
case $admin_sha256 in
	*[!0-9a-f]*) die 'the admin archive checksum is invalid' ;;
esac
[ "${#admin_sha256}" -eq 64 ] && [ "$admin_record" = "$admin_sha256  admin.oci" ] ||
	die 'the admin archive checksum is invalid'
cp -- "$admin_dir/admin.oci" "$work_dir/admin.oci" ||
	die 'cannot capture the admin archive'

printf '[ajo] %s\n' 'building the sealed DigitalOcean HostImage'
exec env -i \
	HOME=/nonexistent \
	LC_ALL=C \
	PATH="$PATH" \
	TZ=UTC \
	AJO_INPUT_CACHE="${AJO_INPUT_CACHE:-/var/cache/ajo-inputs}" \
	AJO_ADMIN_SHA256="$admin_sha256" \
	AJO_SOURCE_COMMIT="$source_commit" \
	AJO_SOURCE_TREE="$source_tree" \
	AJO_WORK_DIR="$work_dir" \
	SOURCE_DATE_EPOCH="$source_date_epoch" \
	"$work_dir/source/src/image.sh" run "$output_parent"
