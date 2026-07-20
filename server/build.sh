#!/bin/sh
# Build Alpine Linux images for multiple cloud providers
set -e

PROGNAME="build"

# Track installed packages for cleanup
INSTALLED_PKGS=""

prefix_stream() {
	local prefix="$1"
	local line

	while IFS= read -r line || [ -n "$line" ]; do
		printf '%s%s\n' "$prefix" "$line"
	done
}

log() {
	printf '%s\n' "$@" | prefix_stream '[ajo] '
}

warning() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [warning] ' >&2
}

error() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}

usage_text() {
	cat <<EOF
Usage: $PROGNAME [provider]

Build Alpine Linux cloud image for specified provider.
Requires Alpine Linux host system.

Providers:
  aws           Amazon Web Services (EC2)
  azure         Microsoft Azure
  gcp           Google Cloud Platform
  digitalocean  DigitalOcean (default)
  all           Build for all providers

Example:
  $PROGNAME aws
  $PROGNAME all

EOF
}

usage() {
	local status="$1"

	if [ "$status" -eq 0 ]; then
		usage_text | prefix_stream '[ajo] '
	else
		usage_text | prefix_stream '[ajo] [error] ' >&2
	fi
	exit "$status"
}

die() {
	error "$@"
	cleanup_packages
	exit 1
}

parse_args() {
	[ "$#" -le 1 ] || {
		error 'Expected at most one provider argument'
		usage 2
	}

	case "${1:-digitalocean}" in
		-h|--help|help)
			usage 0
			;;
		aws|azure|gcp|digitalocean|all)
			PROVIDER="${1:-digitalocean}"
			;;
		*)
			error 'Unknown provider. Expected aws, azure, gcp, digitalocean, or all'
			usage 2
			;;
	esac
}

# Check if command exists
has_cmd() {
	command -v "$1" >/dev/null 2>&1
}

# Cleanup installed packages
cleanup_packages() {
	[ -z "$INSTALLED_PKGS" ] && return 0

	log "Cleaning up installed packages..."
	# The package set is an internal space-delimited list.
	# shellcheck disable=SC2086
	apk del $INSTALLED_PKGS 2>/dev/null || warning "Failed to remove some packages"
	log "Cleanup completed"
}

# Install missing dependencies (Alpine Linux only)
check_and_install_deps() {
	log "Checking build dependencies..."

	# Required commands
	local required_cmds="qemu-img qemu-nbd sfdisk partx mkfs.ext4 mkfs.vfat"
	local missing=""

	for cmd in $required_cmds; do
		has_cmd "$cmd" || missing="$missing $cmd"
	done

	[ -z "$missing" ] && {
		log "All dependencies satisfied"
		return 0
	}

	log "Missing dependencies:$missing"

	# Install with apk (Alpine Linux)
	local packages="qemu-img qemu-system-x86_64 e2fsprogs dosfstools util-linux syslinux"
	log "Installing packages with apk..."
	# The package set is an internal space-delimited list.
	# shellcheck disable=SC2086
	apk add --no-cache $packages || die "Failed to install dependencies"
	INSTALLED_PKGS="$packages"

	log "Dependencies installed successfully"
}

# Convert qcow2 to provider-specific format
convert_image() {
	local provider="$1"
	local src="$2"
	local dst="$3"

	case "$provider" in
		aws)
			log "Converting to raw format for AWS..."
			qemu-img convert -f qcow2 -O raw "$src" "$dst"
			;;
		azure)
			log "Converting to VHD format for Azure..."
			# Azure requires 1MB alignment - force_size ensures this
			qemu-img convert -f qcow2 -O vpc -o subformat=fixed,force_size "$src" "$dst"
			;;
		gcp)
			log "Converting to raw format for GCP..."
			local temp_dir
			temp_dir=$(mktemp -d)
			qemu-img convert -f qcow2 -O raw "$src" "$temp_dir/disk.raw"

			# GCP requires size to be a multiple of 1GB (IMAGE_SIZE=2G aligns naturally)
			log "Aligning disk size to 1GB boundary..."
			local current_size target_size
			current_size=$(stat -c%s "$temp_dir/disk.raw")
			target_size=$(( ((current_size + 1073741823) / 1073741824) * 1073741824 ))
			truncate -s "$target_size" "$temp_dir/disk.raw"
			log "Aligned to $target_size bytes"

			# Create tar.gz with oldgnu format (required by GCP)
			log "Creating tar.gz archive..."

			# GCP requires GNU tar with --format=oldgnu (BusyBox tar doesn't support it)
			if ! tar --format=oldgnu --version >/dev/null 2>&1; then
				log "Installing GNU tar (required for GCP image format)..."
				apk add --no-cache tar || die "Failed to install tar"
				INSTALLED_PKGS="$INSTALLED_PKGS tar"
			fi

			tar --format=oldgnu -Sczf "$dst" -C "$temp_dir" disk.raw
			rm -rf "$temp_dir"
			;;
		digitalocean)
			log "Compressing qcow2 for DigitalOcean..."
			bzip2 -zkf "$src"
			mv "${src}.bz2" "$dst"
			;;
	esac
}

# Build image for specific provider
build_for_provider() {
	local provider="$1"
	local base_name="ajo-${provider}-${TIMESTAMP}"
	local qcow2_image="${base_name}.qcow2"
	local provider_script="./providers/${provider}.sh"
	local boot_mode final_image

	log "Building image for $provider..."

	# Configure provider settings
	case "$provider" in
		aws)
			boot_mode="uefi"
			final_image="${base_name}.raw"
			;;
		azure)
			boot_mode="uefi"
			final_image="${base_name}.vhd"
			;;
		gcp)
			boot_mode="uefi"
			final_image="${base_name}.tar.gz"
			;;
		digitalocean)
			boot_mode="bios"
			final_image="${base_name}.qcow2.bz2"
			;;
		*)
			die "Unknown provider: $provider"
			;;
	esac

	export BOOT_MODE="$boot_mode"
	local boot_mode_upper
	boot_mode_upper=$(printf '%s\n' "$boot_mode" | tr '[:lower:]' '[:upper:]')
	log "Using $boot_mode_upper boot mode"

	# Create combined setup script
	temp_setup=$(mktemp)
	cat > "$temp_setup" <<'SETUP_EOF'
#!/bin/sh
set -e
SETUP_EOF

	cat providers/common.sh >> "$temp_setup"
	cat "$provider_script" >> "$temp_setup"
	chmod +x "$temp_setup"

	# Export project directory for use in provider scripts
	PROJECT_DIR=$(pwd)
	export PROJECT_DIR

	# Build base image
	./make.sh "$qcow2_image" "$temp_setup"
	rm -f "$temp_setup"

	# Convert to provider format
	convert_image "$provider" "$qcow2_image" "$final_image"

	# Clean up intermediate qcow2
	[ "$provider" != "digitalocean" ] && rm -f "$qcow2_image"

	log "Image built successfully: $final_image"

	# Output version file for CI
	if [ "${CI:-}" = "true" ]; then
		printf '%s\n' "$final_image" > "version-${provider}"
	fi
}

# Parse before probing or installing host dependencies.
parse_args "$@"
TIMESTAMP=$(date +%Y-%m-%d-%H%M)

# Trap cleanup on exit
trap cleanup_packages EXIT INT TERM

# Main
log "ajo - Alpine Linux Cloud Image Builder"

# Check and install dependencies
check_and_install_deps

case "$PROVIDER" in
	aws|azure|gcp|digitalocean)
		build_for_provider "$PROVIDER"
		;;
	all)
		for provider in aws azure gcp digitalocean; do
			log "Building for $provider..."
			build_for_provider "$provider"
		done
		;;
esac

log "Build completed!"
log "Temporary packages will be cleaned up automatically"
