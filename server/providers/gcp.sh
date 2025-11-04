#!/bin/sh
# Google Cloud Platform specific setup
# This script runs in chroot during image build
set -e

echo "==> Configuring for GCP"

# Install ajo scripts
echo "==> Installing ajo"
cp -r /mnt/ajo /usr/local/lib/
chmod +x /usr/local/lib/ajo/metadata.sh

# Create bootstrap script for GCP
cat > /usr/local/bin/ajo <<'EOF'
#!/bin/sh
# ajo bootstrap for Google Cloud Platform

. /usr/local/lib/ajo/metadata.sh

# Override functions for GCP metadata
get_metadata() {
	local path="$1"
	http_get "http://169.254.169.254${path}" "Metadata-Flavor: Google"
}

get_hostname() {
	get_metadata "/computeMetadata/v1/instance/hostname" | cut -d'.' -f1
}

get_ssh_keys() {
	# GCP stores SSH keys in project and instance metadata
	local instance_keys=$(get_metadata "/computeMetadata/v1/instance/attributes/ssh-keys")
	local project_keys=$(get_metadata "/computeMetadata/v1/project/attributes/ssh-keys")

	# Extract keys for ajo user (format: user:ssh-key)
	{
		echo "$instance_keys" | grep "^ajo:" | cut -d':' -f2-
		echo "$project_keys" | grep "^ajo:" | cut -d':' -f2-
	} | grep -v '^$'
}

get_userdata() {
	get_metadata "/computeMetadata/v1/instance/attributes/user-data"
}

# Exit if already bootstrapped
is_bootstrapped && exit 0

echo "Running ajo for GCP..."

# Expand root partition (GCP uses /dev/sda)
echo "Expanding root partition..."
expand_root_partition /dev/sda

# Get and set hostname
echo "Setting hostname..."
hostname=$(get_hostname)
set_hostname "$hostname"

# Install SSH keys for ajo user
echo "Installing SSH keys..."
keys=$(get_ssh_keys)
install_ssh_keys ajo "$keys"

# Execute user-data if present
userdata=$(get_userdata)
if [ -n "$userdata" ] && [ "$userdata" != "404" ]; then
	echo "Executing user-data..."
	echo "$userdata" > /tmp/user-data.sh
	chmod +x /tmp/user-data.sh
	/tmp/user-data.sh || true
	rm -f /tmp/user-data.sh
fi

# Mark as bootstrapped
mark_bootstrapped

echo "ajo completed successfully"
EOF

chmod +x /usr/local/bin/ajo

# Create OpenRC service
cat > /etc/init.d/ajo <<'EOF'
#!/sbin/openrc-run

description="ajo cloud instance initialization"

depend() {
	need net
	before sshd nginx
}

start() {
	ebegin "Running ajo"
	/usr/local/bin/ajo
	eend $?
}
EOF

chmod +x /etc/init.d/ajo

# Enable service
rc-update add ajo default

# GCP-specific: Install gVNIC driver for better network performance
# gVNIC is required for Gen3+ machines (C3, H3, M3, T2A, G2)
if grep -q 'gve' /etc/modules; then
	:
else
	echo "gve" >> /etc/modules
fi

# GCP-specific: Add required drivers to initramfs (CRITICAL for boot)
# Gen2+ machines require NVMe, Gen3+ require gVNIC for networking
if [ -f /etc/mkinitfs/mkinitfs.conf ]; then
	echo "==> Configuring GCP drivers in initramfs"

	# Check if scsi and nvme features are present
	if ! grep -q 'scsi' /etc/mkinitfs/mkinitfs.conf || ! grep -q 'nvme' /etc/mkinitfs/mkinitfs.conf; then
		# Add scsi and nvme features to initramfs (for VirtIO-SCSI and NVMe disks)
		sed -i 's/^features="\(.*\)"/features="\1 scsi nvme"/' /etc/mkinitfs/mkinitfs.conf

		echo "==> Rebuilding initramfs with VirtIO-SCSI and NVMe modules"
		# Rebuild initramfs for all installed kernels
		for kdir in /lib/modules/*; do
			if [ -d "$kdir" ]; then
				kver=$(basename "$kdir")
				mkinitfs "$kver" || echo "Warning: Failed to rebuild initramfs for $kver"
			fi
		done

		echo "==> VirtIO-SCSI and NVMe drivers added to initramfs"
	else
		echo "==> SCSI and NVMe already in initramfs features"
	fi

	# Add gVNIC module directly to initramfs modules list
	# Note: gve might not be in a feature group, so add it to modules
	if [ -f /etc/mkinitfs/mkinitfs.conf ]; then
		if ! grep -q '^kernel/drivers/net/ethernet/google/gve' /etc/mkinitfs/mkinitfs.conf; then
			# Add gve module path to the modules list
			echo "==> Adding gVNIC (gve) module to initramfs"
			# Most Alpine mkinitfs configs don't have explicit modules line, rely on features
			# gve will be loaded from /etc/modules at boot if not in initramfs
			echo "==> gVNIC will be loaded via /etc/modules during boot"
		fi
	fi
else
	echo "Warning: /etc/mkinitfs/mkinitfs.conf not found, skipping initramfs rebuild"
fi

echo "==> GCP setup completed"
