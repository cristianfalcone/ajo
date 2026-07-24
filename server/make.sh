#!/bin/sh
# Simplified Alpine VM Image Builder
# x86_64 BIOS/UEFI support
set -eu

PROGNAME='make'
IMAGE_SIZE='2G'
BOOT_MODE="${BOOT_MODE:-uefi}"  # 'uefi' or 'bios'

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

error() {
	printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}

die() {
	error "$@"
	exit 1
}

image_profile=${AJO_IMAGE_PROFILE:-legacy}
profile_packages=
write_legacy_os_release=false
case $image_profile in
	digitalocean)
		# shellcheck source=/dev/null
		. ./inputs.conf
		ALPINE_BRANCH=${ALPINE_RELEASE%.*}
		ARCH=$ALPINE_ARCH
		profile_packages='alpine-release busybox-mdev-openrc busybox-openrc'
		;;
	aws|azure|gcp|legacy)
		# Frozen profiles retain the exact pre-DigitalOcean-slice inputs.
		ALPINE_BRANCH='3.22'
		ALPINE_MIRROR='https://dl-cdn.alpinelinux.org/alpine'
		ARCH='x86_64'
		write_legacy_os_release=true
		;;
	*) die "Unknown image profile: $image_profile" ;;
esac

# Cleanup on exit
cleanup() {
	set +eu
	trap '' EXIT HUP INT TERM
	cd /
	[ "$mount_dir" ] && umount -R "$mount_dir" 2>/dev/null || true
	[ "$mount_dir" ] && rm -rf "$mount_dir"
	[ "$disk_dev" ] && [ ! -b "$IMAGE_FILE" ] && qemu-nbd --disconnect "$disk_dev" 2>/dev/null || true
}

# Get available NBD device
get_nbd() {
	for dev in /dev/nbd*; do
		[ "$(blockdev --getsize64 "$dev" 2>/dev/null || printf '1\n')" -eq 0 ] &&
			printf '%s\n' "$dev" &&
			return 0
	done
	die 'No available nbd device'
}

# Attach image as NBD
attach_image() {
	qemu-nbd --connect="$1" --cache=writeback --format=qcow2 "$IMAGE_FILE" || die "Failed to attach $IMAGE_FILE to $1"
	sleep 1
}

# Create partition table (GPT for both BIOS and UEFI, following Alpine's approach)
create_partitions() {
	local dev="$1"

	if [ "$BOOT_MODE" = "bios" ]; then
		# BIOS: GPT with single partition marked as LegacyBIOSBootable
		log "Creating GPT partition table on $dev (boot mode: bios)"
		printf '%s\n' \
			'label: gpt' \
			'name=root,type=L,bootable,attrs=LegacyBIOSBootable' \
			| sfdisk "$dev"
	else
		# UEFI: GPT with EFI partition + root
		log "Creating GPT partition table on $dev (boot mode: uefi)"
		printf '%s\n' \
			'label: gpt' \
			'name=efi,type=U,size=128M,bootable' \
			'name=root,type=L' \
			| sfdisk "$dev"
	fi

	sleep 1
}

# Parse arguments
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
	error "Usage: $PROGNAME <image-file> [setup-script]"
	exit 2
fi
# Convert to absolute path (Alpine-compatible)
case "$1" in
	/*) IMAGE_FILE="$1" ;;
	*) IMAGE_FILE="$(pwd)/$1" ;;
esac
SETUP_SCRIPT="${2:-}"

trap cleanup EXIT HUP INT TERM

# Load NBD kernel module
modprobe nbd max_part=16 2>/dev/null || true

#-----------------------------------------------------------------------
log "Creating qcow2 image: $IMAGE_FILE ($IMAGE_SIZE)"
[ -f "$IMAGE_FILE" ] && die "Image already exists: $IMAGE_FILE"
qemu-img create -f qcow2 "$IMAGE_FILE" "$IMAGE_SIZE"

#-----------------------------------------------------------------------
log "Attaching image as NBD device"
disk_dev=$(get_nbd)
attach_image "$disk_dev"
log "Using device: $disk_dev"

#-----------------------------------------------------------------------
create_partitions "$disk_dev"

if [ "$BOOT_MODE" = "bios" ]; then
	# BIOS (MBR): single partition for root
	root_dev="${disk_dev}p1"
else
	# UEFI (GPT): partition 1 is EFI (128MB), partition 2 is root
	esp_dev="${disk_dev}p1"
	root_dev="${disk_dev}p2"
fi

# Wait for partition nodes to appear
sleep 2
[ -e "$root_dev" ] || die "Partition $root_dev not created"

#-----------------------------------------------------------------------
log "Creating filesystems"
if [ "$BOOT_MODE" = "bios" ]; then
	# BIOS boot partition doesn't need formatting
	mkfs.ext4 -L root -O ^64bit -E nodiscard "$root_dev"
	blkid -s UUID -o value "$root_dev" >/dev/null
else
	# UEFI: format EFI partition
	mkfs.vfat -F32 -n EFI "$esp_dev"
	mkfs.ext4 -L root -O ^64bit -E nodiscard "$root_dev"
	blkid -s UUID -o value "$root_dev" >/dev/null
	esp_uuid=$(blkid -s UUID -o value "$esp_dev")
fi

mount_dir=$(mktemp -d /tmp/$PROGNAME.XXXXXX)

#-----------------------------------------------------------------------
log "Mounting filesystems at $mount_dir"
mount "$root_dev" "$mount_dir"

if [ "$BOOT_MODE" = "uefi" ]; then
	mkdir -p "$mount_dir/boot"
	mount "$esp_dev" "$mount_dir/boot"
fi

cd "$mount_dir"

#-----------------------------------------------------------------------
log "Installing minimal Alpine system"

mkdir -p etc/apk/keys
cat > etc/apk/repositories <<EOF
$ALPINE_MIRROR/v$ALPINE_BRANCH/main
$ALPINE_MIRROR/v$ALPINE_BRANCH/community
EOF

# Use apk-tools-static from host (installed by build.sh dependencies)
APK_STATIC=/sbin/apk.static
[ -f "$APK_STATIC" ] || die "apk.static not found (run build.sh to install dependencies)"

# Copy Alpine keys from host system
cp /etc/apk/keys/*.pub etc/apk/keys/ || die "Alpine keys not found in /etc/apk/keys/"

# Install minimal packages
if [ "$BOOT_MODE" = "bios" ]; then
	boot_pkg="syslinux"
else
	boot_pkg="grub-efi efibootmgr"
fi

# The boot package set contains one or two trusted package names.
# shellcheck disable=SC2086
"$APK_STATIC" --root . --arch "$ARCH" --update-cache --initdb --no-scripts add \
	alpine-baselayout \
	busybox \
	$profile_packages \
	openrc \
	linux-virt \
	$boot_pkg \
	openssh \
	doas \
	e2fsprogs-extra \
	podman \
	iptables \
	nginx

#-----------------------------------------------------------------------
log "Setting up busybox symlinks"
chroot . /bin/busybox --install -s

#-----------------------------------------------------------------------
log "Preparing chroot environment"
mount -t proc none proc
mount --bind /dev dev
mount --bind /sys sys

# Setup resolv.conf
cat > etc/resolv.conf <<EOF
nameserver 1.1.1.1
nameserver 8.8.8.8
EOF

#-----------------------------------------------------------------------
log "Configuring system"

# Create ajo user with wheel group
chroot . addgroup -g 1000 ajo
chroot . adduser -D -u 1000 -G wheel -s /bin/sh ajo

# Set a password for ajo user (required for SSH key auth to work in Alpine)
# Using a random password since login will be key-only anyway
echo "ajo:$(head -c 32 /dev/urandom | base64)" | chroot . chpasswd

# Configure doas for wheel group (no password)
cat > etc/doas.conf <<EOF
permit nopass :wheel
EOF
chmod 0400 etc/doas.conf

# fstab
# Use LABEL for root filesystem (works for both BIOS and UEFI)
if [ "$BOOT_MODE" = "bios" ]; then
	cat > etc/fstab <<EOF
LABEL=root	/		ext4	relatime	0 1
EOF
else
	cat > etc/fstab <<EOF
LABEL=root	/		ext4	relatime	0 1
UUID=$esp_uuid	/boot		vfat	rw,relatime	0 2
EOF
fi

# Network interfaces
cat > etc/network/interfaces <<EOF
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF

# Hostname (will be overridden by cloud metadata on first boot)
echo "ajo-server" > etc/hostname

# Enable essential services
mkdir -p \
	etc/runlevels/sysinit \
	etc/runlevels/boot \
	etc/runlevels/default \
	etc/runlevels/shutdown
for svc in devfs mdev; do
	ln -s /etc/init.d/$svc etc/runlevels/sysinit/$svc
done
for svc in modules sysctl bootmisc syslog; do
	ln -s /etc/init.d/$svc etc/runlevels/boot/$svc
done
for svc in networking sshd nginx podman; do
	ln -s /etc/init.d/$svc etc/runlevels/default/$svc
done
for svc in killprocs mount-ro; do
	ln -s /etc/init.d/$svc etc/runlevels/shutdown/$svc
done

#-----------------------------------------------------------------------
log "Generating initramfs"

# Configure mkinitfs with Alpine's recommended features for VMs
# scsi: SCSI/disk controllers (needed for most cloud providers)
# virtio: Paravirtualized devices, ext4: ext4 filesystem support
# Note: kms (Kernel Mode Setting/graphics) removed - unnecessary for headless VMs
cat > etc/mkinitfs/mkinitfs.conf <<EOF
features="base scsi virtio ext4"
EOF

kernel_version=$(chroot . ls /lib/modules/ | head -1)
[ -n "$kernel_version" ] || die "Kernel modules not found"
chroot . mkinitfs "$kernel_version"

#-----------------------------------------------------------------------
log "Installing bootloader (mode: $BOOT_MODE)"

if [ "$BOOT_MODE" = "bios" ]; then
	# BIOS: Install extlinux
	log "Installing extlinux bootloader"

	# Find kernel and initramfs
	kernel_file=
	for candidate in boot/vmlinuz-*; do
		[ -f "$candidate" ] || continue
		kernel_file=${candidate##*/}
		break
	done
	initrd_file=
	for candidate in boot/initramfs-*; do
		[ -f "$candidate" ] || continue
		initrd_file=${candidate##*/}
		break
	done

	[ -z "$kernel_file" ] && die "Kernel not found in /boot"
	[ -z "$initrd_file" ] && die "Initramfs not found in /boot"

	# Create extlinux configuration (paths relative to /boot)
	cat > boot/extlinux.conf <<EXTLINUX_EOF
SERIAL 0 115200
TIMEOUT 10
PROMPT 0
DEFAULT virt

LABEL virt
	MENU LABEL Linux virt
	LINUX $kernel_file
	INITRD $initrd_file
	APPEND root=LABEL=root console=ttyS0,115200 modules=ext4,virtio_pci,virtio_blk quiet
EXTLINUX_EOF

	log "Created extlinux configuration: $mount_dir/boot/extlinux.conf"

	# Install extlinux bootloader to /boot
	log "Installing extlinux to /boot"
	chroot . extlinux --install /boot

	# Install MBR code using gptmbr.bin for GPT
	log "Writing GPT MBR code to $disk_dev"
	dd bs=440 count=1 conv=notrunc if="$mount_dir/usr/share/syslinux/gptmbr.bin" of="$disk_dev" 2>/dev/null
	sync

else
	# UEFI: Install GRUB
	chroot . grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=alpine --no-nvram

	if [ "$write_legacy_os_release" = true ]; then
		# Preserve the frozen UEFI profile behavior until those profiles resume.
		cat > etc/os-release <<EOF
NAME="Alpine Linux"
ID=alpine
VERSION_ID=3.22.2
PRETTY_NAME="Alpine Linux v3.22 (ajo)"
HOME_URL="https://alpinelinux.org/"
BUG_REPORT_URL="https://gitlab.alpinelinux.org/alpine/aports/-/issues"
EOF
	fi

	# GRUB config
	cat > etc/default/grub <<EOF
GRUB_TIMEOUT=1
GRUB_DISABLE_SUBMENU=y
GRUB_DISABLE_RECOVERY=true
GRUB_CMDLINE_LINUX_DEFAULT="console=ttyS0,115200 modules=ext4,virtio_pci,virtio_blk quiet"
GRUB_DISABLE_LINUX_UUID=true
EOF

	chroot . grub-mkconfig -o /boot/grub/grub.cfg

	# Replace UUID and device paths with LABEL=root
	sed -i 's/root=UUID=[^ ]*/root=LABEL=root/g; s|root=/dev/[^ ]*|root=LABEL=root|g' boot/grub/grub.cfg
fi

#-----------------------------------------------------------------------
# Execute custom setup script if provided
if [ -n "$SETUP_SCRIPT" ] && [ -f "$SETUP_SCRIPT" ]; then
	log "Executing setup script: $SETUP_SCRIPT"

	script_name=$(basename "$SETUP_SCRIPT")

	# Use PROJECT_DIR if available for mounting project resources
	if [ -n "$PROJECT_DIR" ]; then
		mkdir -p "$mount_dir/mnt"
		mount --bind "$PROJECT_DIR" "$mount_dir/mnt"
	fi

	# Copy script into chroot
	cp "$SETUP_SCRIPT" "$mount_dir/tmp/$script_name"
	chmod +x "$mount_dir/tmp/$script_name"

	# Execute in chroot
	chroot "$mount_dir" /bin/sh "/tmp/$script_name"

	# Cleanup
	rm -f "$mount_dir/tmp/$script_name"
	if [ -n "$PROJECT_DIR" ]; then
		umount "$mount_dir/mnt"
	fi
fi

#-----------------------------------------------------------------------
log "Cleaning up"

# Clear APK cache
rm -rf var/cache/apk/*
rm -rf var/cache/misc/*

# Remove temporary files
rm -rf tmp/* var/tmp/*

# Remove kernel debugging files (saves ~5.8 MB)
rm -f boot/System.map-*
rm -f boot/config-*

# Remove bootloader data files after installation (saves 3.4 MB for BIOS)
# BIOS: syslinux already copied ldlinux.* to /boot, source files not needed
# UEFI: grub-efi already installed to /boot/EFI, data files not needed at runtime
rm -rf usr/share/syslinux 2>/dev/null || true
rm -rf usr/share/grub 2>/dev/null || true

# Remove empty man directory
rm -rf usr/share/man

# Clean up root user artifacts
rm -f root/.ash_history
rm -rf root/.cache

cd /
umount -R "$mount_dir"
rm -rf "$mount_dir"
mount_dir=""

qemu-nbd --disconnect "$disk_dev"
disk_dev=""

log "Image created successfully: $IMAGE_FILE"
