#!/bin/sh
# Metadata service HTTP client functions
# Minimal implementation for cloud provider IMDS

IMDS_BASE="http://169.254.169.254"
TIMEOUT=5

# HTTP GET with timeout
# Usage: http_get <url> [extra_headers]
http_get() {
	local url="$1"
	local headers="${2:-}"

	wget -T "$TIMEOUT" -q -O - \
		${headers:+--header="$headers"} \
		"$url" 2>/dev/null
}

# Get metadata from standard IMDS path
# Usage: get_metadata <path>
get_metadata() {
	local path="$1"
	http_get "${IMDS_BASE}${path}"
}

# Get hostname from metadata
# Provider-specific, override in provider scripts
get_hostname() {
	get_metadata "/metadata/v1/hostname"
}

# Get SSH public keys from metadata
# Provider-specific, override in provider scripts
get_ssh_keys() {
	get_metadata "/metadata/v1/public-keys"
}

# Get user-data script
# Provider-specific, override in provider scripts
get_userdata() {
	get_metadata "/metadata/v1/user-data"
}

# Write SSH keys to authorized_keys file
# Usage: install_ssh_keys <user> <keys>
install_ssh_keys() {
	local user="$1"
	local keys="$2"
	local home_dir

	[ -z "$keys" ] && return 0

	home_dir=$(eval echo "~$user")
	mkdir -p "$home_dir/.ssh"
	echo "$keys" > "$home_dir/.ssh/authorized_keys"
	chmod 700 "$home_dir/.ssh"
	chmod 600 "$home_dir/.ssh/authorized_keys"
	chown -R "$user:" "$home_dir/.ssh"
}

# Set system hostname
# Usage: set_hostname <hostname>
set_hostname() {
	local hostname="$1"
	[ -z "$hostname" ] && return 0

	echo "$hostname" > /etc/hostname
	hostname "$hostname"
}

# Expand root partition to fill disk
# Usage: expand_root_partition <device>
expand_root_partition() {
	local device="${1:-/dev/vda}"
	local root_part part_num

	# Auto-detect root partition by finding the mounted root filesystem
	root_part=$(awk '$2 == "/" {print $1}' /proc/mounts | head -1)

	if [ -z "$root_part" ]; then
		echo "ERROR: Could not detect root partition"
		return 1
	fi

	# Extract partition number (handles both /dev/vda1 and /dev/nvme0n1p1)
	part_num=$(echo "$root_part" | grep -o '[0-9]*$')

	if [ -z "$part_num" ]; then
		echo "ERROR: Could not extract partition number from $root_part"
		return 1
	fi

	echo "Expanding partition $root_part (partition $part_num) on device $device"

	# Expand partition (use detected partition number)
	echo ", +" | sfdisk --no-reread -N "$part_num" "$device" 2>/dev/null || true

	# Reload partition table
	partx -u "$root_part" 2>/dev/null || partprobe "$device" 2>/dev/null || true

	# Resize filesystem
	resize2fs "$root_part" 2>/dev/null || true
}

# Check if already bootstrapped
# Usage: is_bootstrapped
is_bootstrapped() {
	[ -f /var/lib/ajo/.bootstrapped ]
}

# Mark as bootstrapped
# Usage: mark_bootstrapped
mark_bootstrapped() {
	mkdir -p /var/lib/ajo
	touch /var/lib/ajo/.bootstrapped
}
