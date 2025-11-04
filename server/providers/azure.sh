#!/bin/sh
# Azure specific setup
# This script runs in chroot during image build
set -e

echo "==> Configuring for Azure"

# Install ajo scripts
echo "==> Installing ajo"
cp -r /mnt/ajo /usr/local/lib/
chmod +x /usr/local/lib/ajo/metadata.sh

# Create bootstrap script for Azure
cat > /usr/local/bin/ajo <<'EOF'
#!/bin/sh
# ajo bootstrap for Azure

. /usr/local/lib/ajo/metadata.sh

# Override functions for Azure IMDS
get_metadata() {
	local path="$1"
	http_get "http://169.254.169.254${path}" "Metadata: true"
}

get_hostname() {
	get_metadata "/metadata/instance/compute/name?api-version=2021-02-01&format=text"
}

get_ssh_keys() {
	# Azure returns JSON, extract first SSH key
	local json=$(get_metadata "/metadata/instance/compute/publicKeys?api-version=2021-02-01")
	echo "$json" | grep -o '"keyData":"[^"]*"' | head -1 | cut -d'"' -f4 | sed 's/\\n/\n/g'
}

get_userdata() {
	get_metadata "/metadata/instance/compute/userData?api-version=2021-02-01&format=text" | base64 -d
}

# Report Ready to Azure WireServer (CRITICAL - prevents VM reboots)
# Azure requires VMs to report successful provisioning or they will be rebooted
report_ready_azure() {
	local wireserver="http://168.63.129.16"
	local version_header="x-ms-version: 2012-11-30"

	echo "Reporting Ready status to Azure WireServer..."

	# Step 1: Get goal state from WireServer
	local goalstate=$(wget -T 10 -q -O - --header="$version_header" \
		"$wireserver/machine?comp=goalstate" 2>/dev/null)

	if [ -z "$goalstate" ]; then
		echo "Warning: Failed to retrieve goal state from WireServer"
		return 1
	fi

	# Step 2: Extract required values from XML
	local container_id=$(echo "$goalstate" | grep -oP '(?<=<ContainerId>)[^<]+' | head -1)
	local instance_id=$(echo "$goalstate" | grep -oP '(?<=<InstanceId>)[^<]+' | head -1)
	local incarnation=$(echo "$goalstate" | grep -oP '(?<=<Incarnation>)[^<]+' | head -1)

	if [ -z "$container_id" ] || [ -z "$instance_id" ] || [ -z "$incarnation" ]; then
		echo "Warning: Failed to parse goal state (ContainerId: $container_id, InstanceId: $instance_id, Incarnation: $incarnation)"
		return 1
	fi

	# Step 3: Build health status XML
	local health_xml="<?xml version=\"1.0\" encoding=\"utf-8\"?>
<Health xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\">
  <GoalStateIncarnation>$incarnation</GoalStateIncarnation>
  <Container>
    <ContainerId>$container_id</ContainerId>
    <RoleInstanceList>
      <Role>
        <InstanceId>$instance_id</InstanceId>
        <Health><State>Ready</State></Health>
      </Role>
    </RoleInstanceList>
  </Container>
</Health>"

	# Step 4: POST health status to WireServer
	echo "$health_xml" | wget -T 10 -q -O - \
		--post-data="$(cat)" \
		--header="$version_header" \
		--header="Content-Type: text/xml; charset=utf-8" \
		"$wireserver/machine?comp=health" 2>/dev/null

	if [ $? -eq 0 ]; then
		echo "Successfully reported Ready status to Azure"
		return 0
	else
		echo "Warning: Failed to report Ready status to Azure"
		return 1
	fi
}

# Exit if already bootstrapped
is_bootstrapped && exit 0

echo "Running ajo for Azure..."

# Expand root partition (Azure uses /dev/sda)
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

# Report Ready to Azure WireServer (CRITICAL)
# This must be done after all provisioning steps complete
# Failure to report ready will cause Azure to reboot the VM
report_ready_azure || echo "Warning: Could not report ready to Azure, VM may be rebooted"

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

# Azure-specific: Install Hyper-V drivers to /etc/modules
if grep -q 'hv_vmbus' /etc/modules; then
	:
else
	echo "hv_vmbus" >> /etc/modules
	echo "hv_storvsc" >> /etc/modules
	echo "hv_netvsc" >> /etc/modules
fi

# Azure-specific: Add Hyper-V drivers to initramfs (CRITICAL for boot)
# Similar to AWS NVMe drivers - Azure requires these in early boot
if [ -f /etc/mkinitfs/mkinitfs.conf ]; then
	echo "==> Configuring Hyper-V drivers in initramfs"

	if ! grep -q 'hyperv' /etc/mkinitfs/mkinitfs.conf; then
		# Add hyperv feature to initramfs
		sed -i 's/^features="\(.*\)"/features="\1 hyperv"/' /etc/mkinitfs/mkinitfs.conf

		echo "==> Rebuilding initramfs with Hyper-V modules"
		# Rebuild initramfs for all installed kernels
		for kdir in /lib/modules/*; do
			if [ -d "$kdir" ]; then
				kver=$(basename "$kdir")
				mkinitfs "$kver" || echo "Warning: Failed to rebuild initramfs for $kver"
			fi
		done

		echo "==> Hyper-V drivers added to initramfs"
	else
		echo "==> Hyper-V already in initramfs features"
	fi
else
	echo "Warning: /etc/mkinitfs/mkinitfs.conf not found, skipping initramfs rebuild"
fi

# Azure-specific: Configure GRUB with rootdelay for Hyper-V storage initialization
# Azure documentation recommends rootdelay=300 for reliable boot
if [ -f /etc/default/grub ]; then
	echo "==> Configuring GRUB for Azure"

	# Check if rootdelay is already present
	if ! grep -q 'rootdelay=' /etc/default/grub; then
		# Add rootdelay to existing GRUB_CMDLINE_LINUX_DEFAULT
		sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"/GRUB_CMDLINE_LINUX_DEFAULT="\1 rootdelay=300"/' /etc/default/grub

		echo "==> Regenerating GRUB configuration"
		grub-mkconfig -o /boot/grub/grub.cfg

		echo "==> Added rootdelay=300 to GRUB"
	else
		echo "==> rootdelay already configured in GRUB"
	fi
else
	echo "Warning: /etc/default/grub not found"
fi

echo "==> Azure setup completed"
