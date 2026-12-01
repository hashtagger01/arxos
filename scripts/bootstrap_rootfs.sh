#!/usr/bin/env bash
# ==============================================================================
# Script Name: bootstrap_rootfs.sh
# Description: Automates the bootstrapping of the Alpine-based minirootfs for ArxOS.
# Usage:       sudo ./bootstrap_rootfs.sh
# Author:      Abhinav Kumar — ArxOS Build Engineer
# ==============================================================================

set -euo pipefail

# Configuration variables
ALPINE_VERSION="3.21"
ALPINE_MINOR="3.21.0"
ARCH="x86_64"
ALPINE_MIRROR="https://dl-cdn.alpinelinux.org/alpine"
BASE_DIR="$(realpath "$(dirname "$0")/..")"
BUILD_DIR="${BASE_DIR}/build"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
SRC_DIR="${BUILD_DIR}/sources"
MINIROOTFS_TARBALL="${SRC_DIR}/alpine-minirootfs-${ALPINE_MINOR}-${ARCH}.tar.gz"

START_TIME=$(date +%s)

# Logging functions
log() { echo -e "[$(date +'%Y-%m-%dT%H:%M:%S%z')] $1"; }
info() { log "\e[32m[INFO]\e[0m $1"; }
warn() { log "\e[33m[WARN]\e[0m $1"; }
error() { log "\e[31m[ERROR]\e[0m $1" >&2; }
die() { error "$1"; exit 1; }

# Must run as root
if [ "$(id -u)" -ne 0 ]; then
    die "This script must be run as root."
fi

# Trap for cleanup and error handling
cleanup() {
    local exit_code=$?
    if [ "$exit_code" -ne 0 ]; then
        error "Script failed with exit code ${exit_code}."
    fi
    
    # Unmount bind mounts safely if they exist
    for mount_point in dev/pts dev sys proc; do
        if mountpoint -q "${ROOTFS_DIR}/${mount_point}"; then
            info "Unmounting ${ROOTFS_DIR}/${mount_point}..."
            umount -l "${ROOTFS_DIR}/${mount_point}" || warn "Failed to unmount ${ROOTFS_DIR}/${mount_point}"
        fi
    done
    info "Cleanup complete."
}
trap cleanup EXIT INT TERM

info "Starting ArxOS rootfs bootstrap process..."

mkdir -p "${SRC_DIR}"
mkdir -p "${ROOTFS_DIR}"

# Step 1: Download Alpine minirootfs tarball
MINIROOTFS_URL="${ALPINE_MIRROR}/v${ALPINE_VERSION}/releases/${ARCH}/alpine-minirootfs-${ALPINE_MINOR}-${ARCH}.tar.gz"
if [ -f "${MINIROOTFS_TARBALL}" ]; then
    info "Alpine minirootfs already downloaded."
else
    info "Downloading Alpine minirootfs..."
    wget -q --show-progress -O "${MINIROOTFS_TARBALL}" "${MINIROOTFS_URL}" || die "Failed to download Alpine minirootfs."
fi

# Step 2: Extract to ROOTFS_DIR
if [ -f "${ROOTFS_DIR}/etc/alpine-release" ]; then
    info "Rootfs already seems to be populated. Wiping and restarting..."
    rm -rf "${ROOTFS_DIR:?}/"*
fi

info "Extracting minirootfs to ${ROOTFS_DIR}..."
tar -xzf "${MINIROOTFS_TARBALL}" -C "${ROOTFS_DIR}" || die "Failed to extract minirootfs."

info "Setting up resolv.conf for chroot..."
cp /etc/resolv.conf "${ROOTFS_DIR}/etc/resolv.conf"

# Bind mount essential filesystems for chroot
info "Mounting virtual filesystems..."
mkdir -p "${ROOTFS_DIR}/proc" "${ROOTFS_DIR}/sys" "${ROOTFS_DIR}/dev" "${ROOTFS_DIR}/dev/pts"
mount --bind /proc "${ROOTFS_DIR}/proc"
mount --bind /sys "${ROOTFS_DIR}/sys"
mount --bind /dev "${ROOTFS_DIR}/dev"
mount --bind /dev/pts "${ROOTFS_DIR}/dev/pts"

# Step 3: Set up apk repositories and install packages
info "Setting up apk repositories..."
cat <<EOF > "${ROOTFS_DIR}/etc/apk/repositories"
${ALPINE_MIRROR}/v${ALPINE_VERSION}/main
${ALPINE_MIRROR}/v${ALPINE_VERSION}/community
EOF

info "Updating apk cache and installing base packages..."
chroot "${ROOTFS_DIR}" /bin/sh -c "apk update && apk add --no-cache \
    busybox musl musl-utils alpine-baselayout \
    openrc eudev e2fsprogs util-linux \
    apparmor apparmor-utils audit \
    iptables iproute2 openssh sudo \
    bash grep sed findutils coreutils less nano \
    python3 py3-gobject3 \
    firefox nmap zenmap \
    dnsmasq dhclient wpa_supplicant wireless-tools \
    xfce4 xfce4-terminal xfce4-panel xfce4-session \
    lightdm lightdm-gtk-greeter \
    dbus-x11 polkit \
    fontconfig terminus-font ttf-dejavu" || die "Failed to install packages."

# Step 4: Configure system
info "Configuring system files..."
echo "arxos" > "${ROOTFS_DIR}/etc/hostname"
cat <<EOF > "${ROOTFS_DIR}/etc/hosts"
127.0.0.1   localhost
::1         localhost ip6-localhost ip6-loopback
127.0.1.1   arxos.localdomain arxos
EOF

cat <<EOF > "${ROOTFS_DIR}/etc/fstab"
# <file system> <dir> <type> <options> <dump> <pass>
proc            /proc   proc    defaults    0       0
sysfs           /sys    sysfs   defaults    0       0
devtmpfs        /dev    devtmpfs defaults   0       0
tmpfs           /tmp    tmpfs   nosuid,noexec 0       0
tmpfs           /run    tmpfs   defaults    0       0
EOF

info "Configuring OpenRC services..."
chroot "${ROOTFS_DIR}" /bin/sh -c "
    rc-update add devfs sysinit   2>/dev/null || true
    rc-update add dmesg sysinit   2>/dev/null || true
    rc-update add mdev sysinit    2>/dev/null || true
    rc-update add hwclock boot    2>/dev/null || true
    rc-update add modules boot    2>/dev/null || true
    rc-update add sysctl boot     2>/dev/null || true
    rc-update add hostname boot   2>/dev/null || true
    rc-update add bootmisc boot   2>/dev/null || true
    rc-update add networking default 2>/dev/null || true
    rc-update add dhcpcd default  2>/dev/null || true
    rc-update add dbus default    2>/dev/null || true
    rc-update add lightdm default 2>/dev/null || true
    rc-update add sshd default    2>/dev/null || true
    rc-update add local default   2>/dev/null || true
"

info "Configuring network for internet connectivity..."
# Configure dhcpcd for automatic IP assignment
cat <<EOF > "${ROOTFS_DIR}/etc/dhcpcd.conf"
# ArxOS Network Configuration
# Enable automatic IPv4 and IPv6 configuration
hostname
option domain_name_servers, domain_name, domain_search, host_name
option classless_static_routes
option interface_mtu
require dhcp_server_identifier
slaac private
nohook lookup-hostname
EOF

# Configure network interfaces
mkdir -p "${ROOTFS_DIR}/etc/network"
cat <<EOF > "${ROOTFS_DIR}/etc/network/interfaces"
# ArxOS Network Interfaces
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF

# Enable DNS resolution
mkdir -p "${ROOTFS_DIR}/etc/resolv.conf.head"
cat <<EOF > "${ROOTFS_DIR}/etc/resolv.conf.head"
# ArxOS DNS Configuration
nameserver 8.8.8.8
nameserver 8.8.4.4
nameserver 1.1.1.1
EOF

info "Configuring desktop environment..."
# Configure LightDM for autologin
mkdir -p "${ROOTFS_DIR}/etc/lightdm"
cat <<EOF > "${ROOTFS_DIR}/etc/lightdm/lightdm.conf"
[Seat:*]
autologin-user=arxos
autologin-user-timeout=0
session=xfce
EOF

# Enable XFCE session
mkdir -p "${ROOTFS_DIR}/usr/share/xsessions"
cat <<EOF > "${ROOTFS_DIR}/usr/share/xsessions/xfce.desktop"
[Desktop Entry]
Name=XFCE
Comment=ArxOS XFCE Desktop
Exec=startxfce4
TryExec=startxfce4
Type=Application
DesktopNames=XFCE
X-GDM-SessionRegisters=true
EOF

info "Applying security configurations..."
mkdir -p "${ROOTFS_DIR}/etc/sysctl.d"
if [ -f "${BASE_DIR}/config/sysctl-hardening.conf" ]; then
    cp "${BASE_DIR}/config/sysctl-hardening.conf" "${ROOTFS_DIR}/etc/sysctl.d/99-arxos.conf"
else
    warn "sysctl-hardening.conf not found. Creating a basic one..."
    cat <<EOF > "${ROOTFS_DIR}/etc/sysctl.d/99-hardening.conf"
kernel.kptr_restrict=2
kernel.dmesg_restrict=1
net.ipv4.conf.all.rp_filter=1
EOF
fi

mkdir -p "${ROOTFS_DIR}/etc/apparmor.d"
if [ -d "${BASE_DIR}/config/apparmor" ] && [ "$(ls -A "${BASE_DIR}/config/apparmor" 2>/dev/null)" ]; then
    cp -r "${BASE_DIR}/config/apparmor/"* "${ROOTFS_DIR}/etc/apparmor.d/"
fi

info "Configuring users and passwords..."
chroot "${ROOTFS_DIR}" /bin/sh -c "passwd -l root" || die "Failed to lock root password."
if ! chroot "${ROOTFS_DIR}" id -u arxos >/dev/null 2>&1; then
    chroot "${ROOTFS_DIR}" /bin/sh -c "adduser -D -s /bin/bash arxos" || die "Failed to create arxos user."
    echo "arxos:arxos" | chroot "${ROOTFS_DIR}" chpasswd || die "Failed to set arxos password."
    echo "arxos ALL=(ALL) NOPASSWD: ALL" > "${ROOTFS_DIR}/etc/sudoers.d/arxos"
    chmod 0440 "${ROOTFS_DIR}/etc/sudoers.d/arxos"
fi

# Step 5: Install AI layer
info "Installing AI layer..."
mkdir -p "${ROOTFS_DIR}/opt/arxos/ai"
if [ -d "${BASE_DIR}/ai" ] && [ "$(ls -A "${BASE_DIR}/ai" 2>/dev/null)" ]; then
    cp -r "${BASE_DIR}/ai/"* "${ROOTFS_DIR}/opt/arxos/ai/"
fi

# Install WiFi setup helper
if [ -f "${BASE_DIR}/scripts/setup_wifi.sh" ]; then
    cp "${BASE_DIR}/scripts/setup_wifi.sh" "${ROOTFS_DIR}/usr/local/bin/setup-wifi"
    chmod +x "${ROOTFS_DIR}/usr/local/bin/setup-wifi"
    info "Installed setup-wifi helper"
fi

# Create OpenRC init script for ai-daemon
mkdir -p "${ROOTFS_DIR}/etc/init.d"
cat <<'EOF' > "${ROOTFS_DIR}/etc/init.d/ai-daemon"
#!/sbin/openrc-run

name="ArxOS AI Daemon"
description="Local LLM inference daemon over Unix socket"
command="/usr/bin/python3"
command_args="/opt/arxos/ai/ai_daemon.py --foreground"
command_background="yes"
pidfile="/run/arxos/ai-daemon.pid"
start_stop_daemon_args="--user arxos"

depend() {
    need net
    after firewall
}
EOF
chmod +x "${ROOTFS_DIR}/etc/init.d/ai-daemon"

# Install the actual CLI assistant script
mkdir -p "${ROOTFS_DIR}/usr/local/bin"
if [ -f "${BASE_DIR}/ai/cli_assistant.sh" ]; then
    cp "${BASE_DIR}/ai/cli_assistant.sh" "${ROOTFS_DIR}/usr/local/bin/ai"
    chmod +x "${ROOTFS_DIR}/usr/local/bin/ai"
    info "Installed cli_assistant.sh as /usr/local/bin/ai"
else
    warn "ai/cli_assistant.sh not found — AI CLI will not be available."
fi

# Step 6: Install security components
info "Installing security components..."
mkdir -p "${ROOTFS_DIR}/opt/arxos/security"
if [ -d "${BASE_DIR}/security" ] && [ "$(ls -A "${BASE_DIR}/security" 2>/dev/null)" ]; then
    cp -r "${BASE_DIR}/security/"* "${ROOTFS_DIR}/opt/arxos/security/"
fi
chmod -R 700 "${ROOTFS_DIR}/opt/arxos/security"

# Step 7: Cleanup
info "Cleaning up..."
echo "nameserver 8.8.8.8" > "${ROOTFS_DIR}/etc/resolv.conf"
rm -rf "${ROOTFS_DIR}/var/cache/apk/"*

# Step 8: Print rootfs size summary
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
ROOTFS_SIZE=$(du -sh "${ROOTFS_DIR}" | cut -f1)

info "=========================================="
info "Rootfs Bootstrap Summary"
info "=========================================="
info "Alpine Version: ${ALPINE_VERSION}"
info "Rootfs Size:    ${ROOTFS_SIZE}"
info "Build Time:     ${ELAPSED} seconds"
info "Output Dir:     ${ROOTFS_DIR}"
info "=========================================="
info "Rootfs bootstrap completed successfully."
exit 0
