#!/bin/sh
# Digital Ocean specific setup
# This script runs in chroot during image build
set -e

echo "==> Configuring for Digital Ocean"

# Install ajo scripts
echo "==> Installing ajo"
cp -r /mnt/ajo /usr/local/lib/
chmod +x /usr/local/lib/ajo/metadata.sh

# Create bootstrap script for Digital Ocean
cat > /usr/local/bin/ajo <<'EOF'
#!/bin/sh
# ajo bootstrap for Digital Ocean

. /usr/local/lib/ajo/metadata.sh

# Exit if already bootstrapped
is_bootstrapped && exit 0

echo "Running ajo for Digital Ocean..."

# Expand root partition (DigitalOcean always uses /dev/vda)
echo "Expanding root partition..."
expand_root_partition /dev/vda

# Get and set hostname
echo "Setting hostname..."
hostname=$(get_metadata "/metadata/v1/hostname")
if [ -n "$hostname" ] && [ "$hostname" != "404" ] && [ "$hostname" != "Not Found" ]; then
	set_hostname "$hostname"
	echo "Hostname set to: $hostname"
else
	echo "Warning: Could not fetch hostname from metadata, using default"
fi

# Install SSH keys for ajo user
echo "Installing SSH keys..."
keys=$(get_metadata "/metadata/v1/public-keys")
if [ -n "$keys" ] && [ "$keys" != "404" ] && [ "$keys" != "Not Found" ]; then
	install_ssh_keys ajo "$keys"
	echo "SSH keys installed successfully"
else
	echo "ERROR: Could not fetch SSH keys from metadata!"
	echo "Instance will not be accessible via SSH!"
	echo "Please check your DigitalOcean SSH key configuration."
fi

# Execute user-data if present
userdata=$(get_metadata "/metadata/v1/user-data")
if [ -n "$userdata" ] && [ "$userdata" != "404" ] && [ "$userdata" != "Not Found" ]; then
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

echo "==> Digital Ocean setup completed"
