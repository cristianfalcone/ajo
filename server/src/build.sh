#!/bin/sh
# Build Alpine Linux images for the supported provider profiles.
set -eu

LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH

PROGNAME=build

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

usage_text() {
	cat <<EOF
Usage: $PROGNAME [provider]

Build an Alpine Linux image for one provider profile.
Requires a prepared Alpine Linux builder.

Providers:
  digitalocean  sealed HostImage profile (default, and the only one)

Example:
  $PROGNAME digitalocean
EOF
}

usage() {
	status=$1

	if [ "$status" -eq 0 ]; then
		usage_text | prefix_stream '[ajo] '
	else
		usage_text | prefix_stream '[ajo] [error] ' >&2
	fi
	exit "$status"
}

die() {
	error "$@"
	exit 1
}

parse_args() {
	[ "$#" -le 1 ] || {
		error 'expected at most one provider argument'
		usage 2
	}

	case "${1:-digitalocean}" in
		-h|--help|help)
			usage 0
			;;
		digitalocean)
			provider=digitalocean
			;;
		*)
			error 'unknown provider: expected digitalocean'
			usage 2
			;;
	esac
}

validate_object_id() {
	case ${#1} in
		40|64) ;;
		*) return 1 ;;
	esac
	case $1 in
		*[!0-9a-f]*) return 1 ;;
	esac
}

validate_uint() {
	case $1 in
		0|[1-9][0-9]*) ;;
		*) return 1 ;;
	esac
}

resolve_script_dir() {
	case $0 in
		*/*) script_path=$0 ;;
		*)
			script_path=$(command -v "$0") ||
				die 'cannot resolve build command path'
			;;
	esac
	script_path=$(realpath "$script_path") ||
		die 'cannot resolve build command path'
	[ -f "$script_path" ] && [ ! -L "$script_path" ] ||
		die 'build command path is invalid'
	script_dir=${script_path%/*}
	[ -n "$script_dir" ] || script_dir=.
	script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P) ||
		die 'cannot resolve build command directory'
	# The script lives in src/; the source tree that provenance speaks for is
	# the directory above it.
	source_root=$(CDPATH='' cd -- "$script_dir/.." && pwd -P) ||
		die 'cannot resolve the source root'
}

source_git() {
	env -i \
		HOME=/nonexistent \
		LC_ALL=C \
		PATH="$PATH" \
		GIT_CONFIG_NOSYSTEM=1 \
		GIT_CONFIG_GLOBAL=/dev/null \
		GIT_NO_REPLACE_OBJECTS=1 \
		git \
		-c "safe.directory=$source_root" \
		-c core.hooksPath=/dev/null \
		-c core.fsmonitor=false \
		-C "$source_root" "$@"
}

resolve_source_provenance() {
	repo_root=
	command -v git >/dev/null 2>&1 ||
		die 'Git is required to authenticate HostImage source'
	repo_root=$(source_git rev-parse --show-toplevel \
		2>/dev/null || :)

	if [ "$repo_root" = "$source_root" ]; then
		source_status=$(source_git status \
			--porcelain=v1 --untracked-files=all \
			--ignore-submodules=all -- 2>/dev/null) ||
			die 'cannot inspect source state'
		[ -z "$source_status" ] ||
			die 'source must be fully committed before building a HostImage'
		AJO_SOURCE_COMMIT=$(source_git rev-parse \
			--verify 'HEAD^{commit}') ||
			die 'cannot resolve source commit'
		AJO_SOURCE_TREE=$(source_git rev-parse \
			--verify 'HEAD^{tree}') ||
			die 'cannot resolve source tree'
		SOURCE_DATE_EPOCH=$(source_git show -s \
			--format=%ct "$AJO_SOURCE_COMMIT") ||
			die 'cannot resolve source commit timestamp'
		AJO_SOURCE_PROVENANCE=git-verified
	else
		AJO_SOURCE_COMMIT=${AJO_SOURCE_COMMIT:-}
		AJO_SOURCE_TREE=${AJO_SOURCE_TREE:-}
		SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-}
		[ -n "$AJO_SOURCE_COMMIT" ] &&
			[ -n "$AJO_SOURCE_TREE" ] &&
			[ -n "$SOURCE_DATE_EPOCH" ] ||
			die 'source provenance is unavailable'
		AJO_SOURCE_PROVENANCE=archive-declared
	fi

	validate_object_id "$AJO_SOURCE_COMMIT" ||
		die 'source commit is invalid'
	validate_object_id "$AJO_SOURCE_TREE" ||
		die 'source tree is invalid'
	validate_uint "$SOURCE_DATE_EPOCH" ||
		die 'source commit timestamp is invalid'
	export AJO_SOURCE_COMMIT AJO_SOURCE_TREE SOURCE_DATE_EPOCH
	export AJO_SOURCE_PROVENANCE
}

build_digitalocean() {
	resolve_source_provenance
	output_parent=$(pwd -P) ||
		die 'cannot resolve image output directory'
	input_cache=${AJO_INPUT_CACHE:-/var/cache/ajo-inputs}
	image_module=$script_dir/providers/digitalocean.sh
	[ -f "$image_module" ] && [ ! -L "$image_module" ] &&
		[ -x "$image_module" ] ||
		die 'DigitalOcean HostImage module is unavailable'
	log 'building the sealed DigitalOcean HostImage'
	env -i \
		HOME=/nonexistent \
		LC_ALL=C \
		PATH="$PATH" \
		TZ=UTC \
		AJO_INPUT_CACHE="$input_cache" \
		AJO_SOURCE_COMMIT="$AJO_SOURCE_COMMIT" \
		AJO_SOURCE_TREE="$AJO_SOURCE_TREE" \
		AJO_SOURCE_PROVENANCE="$AJO_SOURCE_PROVENANCE" \
		SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
		"$image_module" run "$output_parent"
}

resolve_script_dir
parse_args "$@"

# One provider, so parse_args has already rejected everything else and this is
# the whole dispatch. It stays a case rather than a bare call because the next
# profile lands here, and by then it will be written against the sealed builder
# rather than against what used to be under src/providers/.
case $provider in
	digitalocean)
		build_digitalocean
		;;
esac
