#!/bin/sh
set -eu
export LC_ALL=C

log() {
	printf '[ajo] %s\n' "$*" >&2
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

usage_error() {
	error 'usage: ./measurement/node-placeholder/build-oci.sh --output FILE'
	exit 2
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e

	case ${work_dir:-} in
		"$output_dir"/.ajo-node-placeholder.*)
			rm -rf -- "$work_dir"
			remove_status=$?
			if [ "$remove_status" -ne 0 ]; then
				error 'cannot remove archive build temporary directory'
				if [ "$cleanup_status" -eq 0 ]; then
					cleanup_status=1
				fi
			fi
			;;
		'')
			;;
		*)
			error 'refusing to remove an unexpected temporary directory'
			if [ "$cleanup_status" -eq 0 ]; then
				cleanup_status=1
			fi
			;;
	esac

	exit "$cleanup_status"
}

run_podman() {
	step_error=$1
	shift

	if "$@" >"$command_log" 2>&1; then
		return 0
	fi
	error "$step_error"
	while IFS= read -r diagnostic || [ -n "$diagnostic" ]; do
		error "$diagnostic"
	done <"$command_log"
	return 1
}

if [ "$#" -ne 2 ] || [ "$1" != --output ]; then
	usage_error
fi
output_argument=$2
case $output_argument in
	''|-|*/) usage_error ;;
esac

for required_command in mktemp mv podman rm sha256sum stat; do
	if ! command -v "$required_command" >/dev/null 2>&1; then
		error "required command not found: $required_command"
		exit 1
	fi
done

case $0 in
	*/*) script_dir=${0%/*} ;;
	*) script_dir=. ;;
esac
if ! script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P); then
	error 'cannot resolve placeholder build directory'
	exit 1
fi

for context_file in Containerfile placeholder-server.mjs; do
	if [ ! -f "$script_dir/$context_file" ] ||
		[ -L "$script_dir/$context_file" ]
	then
		error "required build context file is unavailable: $context_file"
		exit 1
	fi
done

case $output_argument in
	/*) output_candidate=$output_argument ;;
	*) output_candidate=$PWD/$output_argument ;;
esac
output_parent=${output_candidate%/*}
if [ -z "$output_parent" ]; then
	output_parent=/
fi
output_name=${output_candidate##*/}
if ! output_dir=$(CDPATH='' cd -- "$output_parent" && pwd -P); then
	error 'archive output directory is unavailable'
	exit 1
fi
archive_path=$output_dir/$output_name
if [ -e "$archive_path" ] || [ -L "$archive_path" ]; then
	error "archive output already exists: $archive_path"
	exit 1
fi

umask 077
if ! work_dir=$(mktemp -d "$output_dir/.ajo-node-placeholder.XXXXXX"); then
	error 'cannot create archive build temporary directory'
	exit 1
fi
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

command_log=$work_dir/command.log
temporary_archive=$work_dir/archive.oci
image_reference=localhost/ajo-node-measurement-placeholder:1

log 'building the Node measurement placeholder image'
if ! run_podman 'container image build failed' \
	podman build \
		--file "$script_dir/Containerfile" \
		--format oci \
		--no-cache \
		--platform linux/amd64 \
		--pull=missing \
		--timestamp 0 \
		--tls-verify=true \
		--tag "$image_reference" \
		"$script_dir"
then
	exit 1
fi

log 'writing the OCI archive'
if ! run_podman 'OCI archive export failed' \
	podman save \
		--format oci-archive \
		--output "$temporary_archive" \
		--quiet \
		"$image_reference"
then
	exit 1
fi
if [ ! -f "$temporary_archive" ] || [ -L "$temporary_archive" ]; then
	error 'podman did not produce a regular OCI archive'
	exit 1
fi

if ! hash_output=$(sha256sum <"$temporary_archive"); then
	error 'cannot hash OCI archive'
	exit 1
fi
archive_sha256=${hash_output%% *}
if [ "${#archive_sha256}" -ne 64 ]; then
	error 'OCI archive digest is malformed'
	exit 1
fi

if ! archive_size_bytes=$(stat -c '%s' -- "$temporary_archive"); then
	error 'cannot measure OCI archive'
	exit 1
fi
case $archive_size_bytes in
	''|*[!0-9]*)
		error 'OCI archive size is malformed'
		exit 1
		;;
esac
if [ "$archive_size_bytes" -eq 0 ]; then
	error 'OCI archive is empty'
	exit 1
fi

if ! mv -n -- "$temporary_archive" "$archive_path"; then
	error 'cannot publish OCI archive'
	exit 1
fi
if [ -e "$temporary_archive" ] || [ -L "$temporary_archive" ]; then
	error 'archive output became unavailable before publication'
	exit 1
fi

printf 'archive_sha256\tsha256:%s\n' "$archive_sha256"
printf 'archive_size_bytes\t%s\n' "$archive_size_bytes"
