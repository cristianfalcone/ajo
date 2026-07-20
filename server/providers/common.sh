#!/bin/sh
# Common setup for all cloud providers
# This script runs in chroot during image build
set -e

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

log "Running common setup"

# Install shared first-boot primitives
log "Installing ajo metadata"
mkdir -p /usr/local/lib/ajo
cp /mnt/metadata.sh /usr/local/lib/ajo/metadata.sh
chmod 0755 /usr/local/lib/ajo/metadata.sh

# Configure SSH
log "Configuring SSH"
sed -i 's/#PermitRootLogin.*/PermitRootLogin prohibit-password/' /etc/ssh/sshd_config
sed -i 's/#PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sed -i 's/#PubkeyAuthentication.*/PubkeyAuthentication yes/' /etc/ssh/sshd_config

# Pre-generate SSH host keys to avoid delays on first boot
log "Pre-generating SSH host keys"
ssh-keygen -A 2>/dev/null || true

# Create SSH directory for ajo user
mkdir -p /home/ajo/.ssh
chmod 700 /home/ajo/.ssh
chown ajo:ajo /home/ajo/.ssh

# Configure nginx
log "Configuring nginx"

# Create nginx user (nginx package pre-install does this on normal install,
# but not in chroot builds)
addgroup -S nginx 2>/dev/null
adduser -S -D -H -h /var/lib/nginx -s /sbin/nologin -G nginx -g nginx nginx 2>/dev/null

mkdir -p /var/www/html
cat > /var/www/html/index.html <<'EOF'
<!DOCTYPE html>
<html>
<head><title>ajo</title></head>
<body>
<h1>ajo deployment server</h1>
<p>ready to deploy.</p>
</body>
</html>
EOF

chown -R nginx:nginx /var/www/html

# Basic nginx config
cat > /etc/nginx/http.d/default.conf <<'EOF'
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;

    root /var/www/html;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }
}
EOF

# Configure podman
log "Configuring podman"
mkdir -p /etc/containers

# Enable cgroups service (required for podman)
rc-update add cgroups boot

# Enable tun module for rootless networking
echo "tun" >> /etc/modules

# Configure subuid/subgid for rootless podman
echo "ajo:100000:65536" > /etc/subuid
echo "ajo:100000:65536" > /etc/subgid

# Enable podman service for API access
rc-update add podman default

# Configure root filesystem as shared mount (required for some podman operations)
mkdir -p /etc/local.d
cat > /etc/local.d/mount-rshared.start <<'EOF'
#!/bin/sh
mount --make-rshared /
EOF
chmod +x /etc/local.d/mount-rshared.start

# Fix /dev/net/tun permissions for rootless podman
cat > /etc/local.d/tun-permissions.start <<'EOF'
#!/bin/sh
# Wait for tun device to be created
for i in 1 2 3 4 5; do
    [ -e /dev/net/tun ] && break
    sleep 1
done
[ -e /dev/net/tun ] && chmod 666 /dev/net/tun
EOF
chmod +x /etc/local.d/tun-permissions.start

rc-update add local default

# Configure timezone
log "Setting timezone to UTC"
# Manually set timezone without alpine-conf package
ln -sf /usr/share/zoneinfo/UTC /etc/localtime
echo "UTC" > /etc/timezone

# Configure NTP with BusyBox ntpd
log "Configuring BusyBox ntpd"

# Create OpenRC service for BusyBox ntpd
cat > /etc/init.d/ntpd <<'EOF'
#!/sbin/openrc-run

name="ntpd"
description="BusyBox NTP daemon"
command="/bin/busybox"
command_args="ntpd -n -p pool.ntp.org"
command_background="yes"
pidfile="/run/${RC_SVCNAME}.pid"

depend() {
    need net
    after firewall
}
EOF

chmod +x /etc/init.d/ntpd
rc-update add ntpd default

# Set up serial console
log "Configuring serial console"
echo "ttyS0" >> /etc/securetty

# Enable getty on ttyS0 for login prompt
echo "ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100" >> /etc/inittab

# Configure motd
cat > /etc/motd <<'EOF'
ajo server
build · deploy · profit
EOF

# Disable unnecessary services for cloud VMs
log "Disabling unnecessary services"
rc-update del hwdrivers boot 2>/dev/null || true
rc-update del machine-id boot 2>/dev/null || true

# System optimizations for minimal memory/disk usage
log "Applying system optimizations"

# Disable IPv6 to save memory (2-5 MB runtime)
cat > /etc/sysctl.d/99-disable-ipv6.conf <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF

# Optimize nginx for minimal memory usage
# worker_processes already set to 'auto' (will be 1 on small VMs)
# Reduce worker_connections to save memory
sed -i '/worker_connections/c\    worker_connections  512;' /etc/nginx/nginx.conf 2>/dev/null || true

log "Common setup completed"
