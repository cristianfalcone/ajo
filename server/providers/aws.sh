#!/bin/sh
# AWS EC2 specific setup
# This script runs in chroot during image build
set -e

echo "==> Configuring for AWS EC2"

# Install ajo scripts
echo "==> Installing ajo"
cp -r /mnt/ajo /usr/local/lib/
chmod +x /usr/local/lib/ajo/metadata.sh

# Create bootstrap script for AWS
cat > /usr/local/bin/ajo <<'EOF'
#!/bin/sh
# ajo bootstrap for AWS EC2

. /usr/local/lib/ajo/metadata.sh

# Override functions for AWS IMDS v2
AWS_TOKEN=""

get_aws_token() {
	AWS_TOKEN=$(wget -T "$TIMEOUT" -q -O - \
		--method=PUT \
		--header="X-aws-ec2-metadata-token-ttl-seconds: 21600" \
		"http://169.254.169.254/latest/api/token" 2>/dev/null)
}

get_metadata() {
	local path="$1"
	local result

	# Try IMDSv2 first
	[ -z "$AWS_TOKEN" ] && get_aws_token
	result=$(http_get "http://169.254.169.254${path}" "X-aws-ec2-metadata-token: $AWS_TOKEN" 2>/dev/null)

	# Fall back to IMDSv1 if IMDSv2 fails
	if [ -z "$result" ] || [ "$?" -ne 0 ]; then
		result=$(wget -T "$TIMEOUT" -q -O - "http://169.254.169.254${path}" 2>/dev/null)
	fi

	echo "$result"
}

get_hostname() {
	get_metadata "/latest/meta-data/local-hostname"
}

get_ssh_keys() {
	get_metadata "/latest/meta-data/public-keys/0/openssh-key"
}

get_userdata() {
	get_metadata "/latest/user-data"
}

# Exit if already bootstrapped
is_bootstrapped && exit 0

echo "Running ajo for AWS EC2..."

# Expand root partition
echo "Expanding root partition..."

# Auto-detect root device
root_part=$(findmnt -n -o SOURCE / 2>/dev/null)
if [ -n "$root_part" ]; then
	root_device=$(echo "$root_part" | sed 's/p\?[0-9]*$//')
	expand_root_partition "$root_device"
else
	# Fallback to checking common devices
	if [ -e /dev/nvme0n1 ]; then
		expand_root_partition /dev/nvme0n1
	elif [ -e /dev/xvda ]; then
		expand_root_partition /dev/xvda
	elif [ -e /dev/vda ]; then
		expand_root_partition /dev/vda
	else
		echo "Warning: Could not detect root device for expansion"
	fi
fi

# Get and set hostname
echo "Setting hostname..."
hostname=$(get_hostname)
if [ -n "$hostname" ] && [ "$hostname" != "404" ] && [ "$hostname" != "Not Found" ]; then
	set_hostname "$hostname"
	echo "Hostname set to: $hostname"
else
	echo "Warning: Could not fetch hostname from metadata, using default"
fi

# Install SSH keys for ajo user
echo "Installing SSH keys..."
keys=$(get_ssh_keys)
if [ -n "$keys" ] && [ "$keys" != "404" ] && [ "$keys" != "Not Found" ]; then
	install_ssh_keys ajo "$keys"
	echo "SSH keys installed successfully"
else
	echo "ERROR: Could not fetch SSH keys from metadata!"
	echo "Instance will not be accessible via SSH!"
	echo "Please check your EC2 key pair configuration."
fi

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
	need net.eth0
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

# AWS-specific: Install NVMe and ENA drivers in initramfs
echo "==> Configuring kernel modules for AWS Nitro"

# Add modules to /etc/modules (loaded at runtime)
for module in nvme nvme-core ena; do
	if ! grep -q "^${module}$" /etc/modules 2>/dev/null; then
		echo "$module" >> /etc/modules
	fi
done

# Add modules to initramfs features
if [ -f /etc/mkinitfs/mkinitfs.conf ]; then
	# Check current features
	if ! grep -q 'nvme' /etc/mkinitfs/mkinitfs.conf; then
		# Add nvme and ena to features
		sed -i 's/^features="\(.*\)"/features="\1 nvme ena"/' /etc/mkinitfs/mkinitfs.conf

		echo "==> Rebuilding initramfs with NVMe and ENA modules"
		# Rebuild initramfs for all installed kernels
		for kernel in /lib/modules/*; do
			if [ -d "$kernel" ]; then
				kver=$(basename "$kernel")
				mkinitfs "$kver" || echo "Warning: Failed to rebuild initramfs for $kver"
			fi
		done
	else
		echo "==> NVMe/ENA already in initramfs features"
	fi
fi

echo "==> AWS setup completed"
