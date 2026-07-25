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
  digitalocean  active sealed HostImage profile (default)
  aws           frozen legacy profile
  azure         frozen legacy profile
  gcp           frozen legacy profile
  all           legacy multi-provider build

Example:
  $PROGNAME digitalocean
  $PROGNAME all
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
		aws|azure|gcp|digitalocean|all)
			provider=${1:-digitalocean}
			;;
		*)
			error 'unknown provider: expected aws, azure, gcp, digitalocean, or all'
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
		-c "safe.directory=$script_dir" \
		-c core.hooksPath=/dev/null \
		-c core.fsmonitor=false \
		-C "$script_dir" "$@"
}

resolve_source_provenance() {
	repo_root=
	command -v git >/dev/null 2>&1 ||
		die 'Git is required to authenticate HostImage source'
	repo_root=$(source_git rev-parse --show-toplevel \
		2>/dev/null || :)

	if [ "$repo_root" = "$script_dir" ]; then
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
	image_module=$script_dir/digitalocean-image.sh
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

check_legacy_dependencies() {
	legacy_dependency_profile=$1
	missing=
	for command_name in \
		bzip2 mkfs.ext4 mkfs.vfat qemu-img qemu-nbd sfdisk \
		partx stat tar truncate
	do
		if ! command -v "$command_name" >/dev/null 2>&1; then
			missing="$missing $command_name"
		fi
	done
	[ -z "$missing" ] ||
		die "required legacy build commands are unavailable:$missing"
	case $legacy_dependency_profile in
		gcp|all)
			tar --format=oldgnu --version >/dev/null 2>&1 ||
				die 'GNU tar is required for the legacy GCP image format'
			;;
	esac
}

convert_legacy_image() {
	legacy_provider=$1
	source_image=$2
	final_image=$3

	case $legacy_provider in
		aws)
			log 'converting the legacy AWS image to raw'
			qemu-img convert -f qcow2 -O raw \
				"$source_image" "$final_image"
			;;
		azure)
			log 'converting the legacy Azure image to fixed VHD'
			qemu-img convert -f qcow2 -O vpc \
				-o subformat=fixed,force_size \
				"$source_image" "$final_image"
			;;
		gcp)
			log 'converting the legacy GCP image to raw'
			legacy_temp=$(mktemp -d /tmp/ajo-gcp.XXXXXX) ||
				die 'cannot create legacy GCP conversion workspace'
			qemu-img convert -f qcow2 -O raw \
				"$source_image" "$legacy_temp/disk.raw"
			current_size=$(stat -c '%s' "$legacy_temp/disk.raw")
			target_size=$((
				(current_size + 1073741823) /
					1073741824 * 1073741824
			))
			truncate -s "$target_size" "$legacy_temp/disk.raw"
			tar --format=oldgnu -Sczf "$final_image" \
				-C "$legacy_temp" disk.raw
			rm -rf -- "$legacy_temp"
			;;
	esac
}

build_legacy_provider() {
	legacy_provider=$1
	base_name=ajo-$legacy_provider-$legacy_timestamp
	qcow2_image=$base_name.qcow2
	provider_script=$script_dir/providers/$legacy_provider.sh

	case $legacy_provider in
		aws)
			boot_mode=uefi
			final_image=$base_name.raw
			;;
		azure)
			boot_mode=uefi
			final_image=$base_name.vhd
			;;
		gcp)
			boot_mode=uefi
			final_image=$base_name.tar.gz
			;;
		*) die "unknown legacy provider: $legacy_provider" ;;
	esac

	log "building frozen legacy profile: $legacy_provider"
	temp_setup=$(mktemp /tmp/ajo-setup.XXXXXX) ||
		die 'cannot create legacy setup script'
	{
		printf '%s\n' '#!/bin/sh' 'set -e'
		cat "$script_dir/providers/common.sh"
		cat "$provider_script"
	} > "$temp_setup"
	chmod 0700 "$temp_setup"

	BOOT_MODE=$boot_mode
	AJO_IMAGE_PROFILE=$legacy_provider
	PROJECT_DIR=$script_dir
	export BOOT_MODE AJO_IMAGE_PROFILE PROJECT_DIR
	"$script_dir/make.sh" "$qcow2_image" "$temp_setup"
	rm -f -- "$temp_setup"
	convert_legacy_image "$legacy_provider" "$qcow2_image" "$final_image"
	rm -f -- "$qcow2_image"
	log "legacy image built: $final_image"
}

resolve_script_dir
parse_args "$@"

case $provider in
	digitalocean)
		build_digitalocean
		;;
	aws|azure|gcp)
		legacy_timestamp=$(date +%Y-%m-%d-%H%M)
		check_legacy_dependencies "$provider"
		build_legacy_provider "$provider"
		;;
	all)
		legacy_timestamp=$(date +%Y-%m-%d-%H%M)
		check_legacy_dependencies all
		build_digitalocean
		for legacy_provider in aws azure gcp; do
			build_legacy_provider "$legacy_provider"
		done
		;;
esac
