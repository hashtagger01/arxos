#!/usr/bin/env bash
# ==============================================================================
# ArxOS Quick ISO Builder
# ==============================================================================
# Produces a bootable ArxOS ISO without compiling a kernel from source.
# Uses Alpine's pre-built linux-lts kernel + our hardening configs to generate
# a working live ISO in ~2 minutes instead of ~30 minutes.
#
# Usage (inside a Linux environment):
#   chmod +x scripts/quick_iso.sh
#   sudo ./scripts/quick_iso.sh
#
# Output: output/arxos-0.1.0-x86_64.iso
# ==============================================================================

set -euo pipefail

BASE_DIR="$(realpath "$(dirname "$0")/..")"
BUILD_DIR="${BASE_DIR}/build"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
ISO_DIR="${BUILD_DIR}/iso"
OUTPUT_DIR="${BASE_DIR}/output"
ISO_NAME="arxos-0.1.0-x86_64.iso"

ALPINE_VERSION="3.21"
ALPINE_MINOR="3.21.0"
ARCH="x86_64"
ALPINE_MIRROR="https://dl-cdn.alpinelinux.org/alpine"
SRC_DIR="${BUILD_DIR}/sources"

START_TIME=$(date +%s)

# --- Logging ---
log()   { echo -e "[$(date +'%H:%M:%S')] $1"; }
info()  { log "\e[32m[INFO]\e[0m  $1"; }
warn()  { log "\e[33m[WARN]\e[0m  $1"; }
error() { log "\e[31m[ERROR]\e[0m $1" >&2; }
die()   { error "$1"; exit 1; }

# --- Preflight ---
if [ "$(id -u)" -ne 0 ]; then
    die "This script must be run as root (try: sudo $0)"
fi

for cmd in wget mksquashfs xorriso cpio gzip chroot; do
    command -v "$cmd" >/dev/null 2>&1 || die "Missing required tool: $cmd"
done

# --- Cleanup trap ---
cleanup() {
    local ec=$?
    for mp in dev/pts dev sys proc; do
        if mountpoint -q "${ROOTFS_DIR}/${mp}" 2>/dev/null; then
            umount -l "${ROOTFS_DIR}/${mp}" 2>/dev/null || true
        fi
    done
    if [ "$ec" -ne 0 ]; then
        error "Build failed with exit code ${ec}."
    fi
}
trap cleanup EXIT INT TERM

# ==============================================================================
# PHASE 1: Bootstrap Root Filesystem
# ==============================================================================
info "========== PHASE 1: Root Filesystem =========="

mkdir -p "${SRC_DIR}" "${ROOTFS_DIR}" "${ISO_DIR}" "${OUTPUT_DIR}"

MINIROOTFS_TARBALL="${SRC_DIR}/alpine-minirootfs-${ALPINE_MINOR}-${ARCH}.tar.gz"
MINIROOTFS_URL="${ALPINE_MIRROR}/v${ALPINE_VERSION}/releases/${ARCH}/alpine-minirootfs-${ALPINE_MINOR}-${ARCH}.tar.gz"

if [ ! -f "${MINIROOTFS_TARBALL}" ]; then
    info "Downloading Alpine minirootfs..."
    wget -q --show-progress -O "${MINIROOTFS_TARBALL}" "${MINIROOTFS_URL}"
fi

info "Extracting minirootfs..."
rm -rf "${ROOTFS_DIR:?}/"*
tar -xzf "${MINIROOTFS_TARBALL}" -C "${ROOTFS_DIR}"

# DNS for chroot
cp /etc/resolv.conf "${ROOTFS_DIR}/etc/resolv.conf"

# Bind mounts
mkdir -p "${ROOTFS_DIR}"/{proc,sys,dev,dev/pts}
mount --bind /proc  "${ROOTFS_DIR}/proc"
mount --bind /sys   "${ROOTFS_DIR}/sys"
mount --bind /dev   "${ROOTFS_DIR}/dev"
mount --bind /dev/pts "${ROOTFS_DIR}/dev/pts"

# Repositories
cat <<EOF > "${ROOTFS_DIR}/etc/apk/repositories"
${ALPINE_MIRROR}/v${ALPINE_VERSION}/main
${ALPINE_MIRROR}/v${ALPINE_VERSION}/community
EOF

info "Installing packages (kernel + base system + security + AI deps + network tools + desktop)..."
chroot "${ROOTFS_DIR}" /bin/sh -c "
    apk update && apk add --no-cache \
        linux-lts linux-firmware-none \
        alpine-baselayout busybox musl musl-utils \
        openrc eudev e2fsprogs util-linux \
        iptables iproute2 openssh sudo \
        bash grep sed findutils coreutils less nano \
        apparmor apparmor-utils \
        python3 py3-gobject3 \
        firefox nmap zenmap \
        dnsmasq dhclient wpa_supplicant wireless-tools dhcpcd \
        xfce4 xfce4-terminal xfce4-panel xfce4-session \
        lightdm lightdm-gtk-greeter \
        dbus-x11 polkit \
        fontconfig terminus-font ttf-dejavu \
        mkinitfs
" || die "Package installation failed."

# --- System Configuration ---
info "Configuring system..."

echo "arxos" > "${ROOTFS_DIR}/etc/hostname"

cat <<EOF > "${ROOTFS_DIR}/etc/hosts"
127.0.0.1   localhost
::1         localhost ip6-localhost ip6-loopback
127.0.1.1   arxos.localdomain arxos
EOF

cat <<EOF > "${ROOTFS_DIR}/etc/fstab"
# <fs>      <mountpoint> <type>   <opts>              <dump> <pass>
proc        /proc        proc     defaults            0      0
sysfs       /sys         sysfs    defaults            0      0
devtmpfs    /dev         devtmpfs defaults            0      0
tmpfs       /tmp         tmpfs    nosuid,noexec,nodev 0      0
tmpfs       /run         tmpfs    nosuid,nodev        0      0
EOF

# Network configuration for internet connectivity
info "Configuring network..."
cat <<EOF > "${ROOTFS_DIR}/etc/dhcpcd.conf"
# ArxOS Network Configuration
hostname
option domain_name_servers, domain_name, domain_search, host_name
option classless_static_routes
option interface_mtu
require dhcp_server_identifier
slaac private
nohook lookup-hostname
EOF

mkdir -p "${ROOTFS_DIR}/etc/network"
cat <<EOF > "${ROOTFS_DIR}/etc/network/interfaces"
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF

mkdir -p "${ROOTFS_DIR}/etc/resolv.conf.head"
cat <<EOF > "${ROOTFS_DIR}/etc/resolv.conf.head"
nameserver 8.8.8.8
nameserver 8.8.4.4
nameserver 1.1.1.1
EOF

# Sysctl hardening
mkdir -p "${ROOTFS_DIR}/etc/sysctl.d"
if [ -f "${BASE_DIR}/config/sysctl-hardening.conf" ]; then
    cp "${BASE_DIR}/config/sysctl-hardening.conf" "${ROOTFS_DIR}/etc/sysctl.d/99-arxos.conf"
    info "Copied sysctl hardening config."
fi

# AppArmor profiles
mkdir -p "${ROOTFS_DIR}/etc/apparmor.d"
if [ -d "${BASE_DIR}/config/apparmor" ]; then
    cp -r "${BASE_DIR}/config/apparmor/"* "${ROOTFS_DIR}/etc/apparmor.d/" 2>/dev/null || true
    info "Copied AppArmor profiles."
fi

# User setup
chroot "${ROOTFS_DIR}" /bin/sh -c "passwd -l root"
if ! chroot "${ROOTFS_DIR}" id -u arxos >/dev/null 2>&1; then
    chroot "${ROOTFS_DIR}" /bin/sh -c "adduser -D -s /bin/bash arxos"
    echo "arxos:arxos" | chroot "${ROOTFS_DIR}" chpasswd
    echo "arxos ALL=(ALL) NOPASSWD: ALL" > "${ROOTFS_DIR}/etc/sudoers.d/arxos"
    chmod 0440 "${ROOTFS_DIR}/etc/sudoers.d/arxos"
    info "Created user 'arxos' (password: arxos)."
fi

# OpenRC default services
chroot "${ROOTFS_DIR}" /bin/sh -c "
    rc-update add devfs sysinit  2>/dev/null || true
    rc-update add dmesg sysinit  2>/dev/null || true
    rc-update add mdev sysinit   2>/dev/null || true
    rc-update add hwclock boot   2>/dev/null || true
    rc-update add modules boot   2>/dev/null || true
    rc-update add sysctl boot    2>/dev/null || true
    rc-update add hostname boot  2>/dev/null || true
    rc-update add bootmisc boot  2>/dev/null || true
    rc-update add networking default 2>/dev/null || true
    rc-update add dhcpcd default  2>/dev/null || true
    rc-update add dbus default    2>/dev/null || true
    rc-update add lightdm default 2>/dev/null || true
    rc-update add sshd default   2>/dev/null || true
    rc-update add local default  2>/dev/null || true
"

# Auto-login on tty1 for live environment
mkdir -p "${ROOTFS_DIR}/etc/inittab.d"
sed -i 's|^tty1::.*|tty1::respawn:/bin/login -f arxos|' "${ROOTFS_DIR}/etc/inittab" 2>/dev/null || true

# Networking (DHCP on eth0)
mkdir -p "${ROOTFS_DIR}/etc/network"
cat <<EOF > "${ROOTFS_DIR}/etc/network/interfaces"
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF

# --- Install AI layer ---
info "Installing AI layer..."
mkdir -p "${ROOTFS_DIR}/opt/arxos/ai"
if [ -f "${BASE_DIR}/ai/ai_daemon.py" ]; then
    cp "${BASE_DIR}/ai/ai_daemon.py" "${ROOTFS_DIR}/opt/arxos/ai/"
fi
if [ -f "${BASE_DIR}/ai/ai_gui.py" ]; then
    cp "${BASE_DIR}/ai/ai_gui.py" "${ROOTFS_DIR}/opt/arxos/ai/"
fi
if [ -f "${BASE_DIR}/ai/cli_assistant.sh" ]; then
    cp "${BASE_DIR}/ai/cli_assistant.sh" "${ROOTFS_DIR}/usr/local/bin/ai"
    chmod +x "${ROOTFS_DIR}/usr/local/bin/ai"
fi

# --- Install WiFi setup helper ---
info "Installing WiFi setup helper..."
if [ -f "${BASE_DIR}/scripts/setup_wifi.sh" ]; then
    cp "${BASE_DIR}/scripts/setup_wifi.sh" "${ROOTFS_DIR}/usr/local/bin/setup-wifi"
    chmod +x "${ROOTFS_DIR}/usr/local/bin/setup-wifi"
fi

# --- Install security components ---
info "Installing security monitor..."
mkdir -p "${ROOTFS_DIR}/opt/arxos/security"
if [ -f "${BASE_DIR}/security/ebpf_monitor.c" ]; then
    cp "${BASE_DIR}/security/ebpf_monitor.c" "${ROOTFS_DIR}/opt/arxos/security/"
fi

# MOTD
cat <<'EOF' > "${ROOTFS_DIR}/etc/motd"

    _                ___  ____
   / \   _ __ __  __/ _ \/ ___|
  / _ \ | '__|\\ \/ / | | \___ \
 / ___ \| |    >  <| |_| |___) |
/_/   \_\_|   /_/\_\\___/|____/

  ArxOS v0.1.0 — Hardened Linux Distribution
  Login: arxos / arxos
  Type 'ai --help' for AI assistant.

EOF

# Cleanup
rm -f "${ROOTFS_DIR}/etc/resolv.conf"
echo "nameserver 8.8.8.8" > "${ROOTFS_DIR}/etc/resolv.conf"
rm -rf "${ROOTFS_DIR}/var/cache/apk/"*

ROOTFS_SIZE=$(du -sh "${ROOTFS_DIR}" | cut -f1)
info "Rootfs complete: ${ROOTFS_SIZE}"

# Unmount bind mounts before squashfs
for mp in dev/pts dev sys proc; do
    if mountpoint -q "${ROOTFS_DIR}/${mp}" 2>/dev/null; then
        umount -l "${ROOTFS_DIR}/${mp}" 2>/dev/null || true
    fi
done

# ==============================================================================
# PHASE 2: Prepare Boot Components
# ==============================================================================
info "========== PHASE 2: Boot Components =========="

rm -rf "${ISO_DIR:?}/"*
mkdir -p "${ISO_DIR}/boot/grub" "${ISO_DIR}/isolinux" "${ISO_DIR}/live"

# Locate kernel + initramfs from Alpine's linux-lts package
VMLINUZ=$(find "${ROOTFS_DIR}/boot" -maxdepth 1 -name "vmlinuz-*" | head -n 1)
INITRAMFS=$(find "${ROOTFS_DIR}/boot" -maxdepth 1 -name "initramfs-*" | head -n 1)

if [ -z "${VMLINUZ}" ] || [ ! -f "${VMLINUZ}" ]; then
    die "Kernel vmlinuz not found in rootfs /boot/. Listing: $(ls "${ROOTFS_DIR}/boot/")"
fi

info "Kernel:    $(basename "${VMLINUZ}")"
cp "${VMLINUZ}" "${ISO_DIR}/boot/vmlinuz"

if [ -n "${INITRAMFS}" ] && [ -f "${INITRAMFS}" ]; then
    info "Initramfs: $(basename "${INITRAMFS}")"
    cp "${INITRAMFS}" "${ISO_DIR}/boot/initramfs.img"
else
    # Generate a minimal initramfs
    info "Generating minimal initramfs..."
    INITRAMFS_BUILD="${BUILD_DIR}/initramfs_build"
    rm -rf "${INITRAMFS_BUILD}"
    mkdir -p "${INITRAMFS_BUILD}"/{bin,sbin,etc,proc,sys,dev,newroot,run/media/cdrom,lib/modules}

    cp "${ROOTFS_DIR}/bin/busybox" "${INITRAMFS_BUILD}/bin/" 2>/dev/null || true

    cat <<'INITEOF' > "${INITRAMFS_BUILD}/init"
#!/bin/busybox sh
/bin/busybox --install -s /bin
/bin/busybox --install -s /sbin

mount -t proc     proc     /proc
mount -t sysfs    sysfs    /sys
mount -t devtmpfs devtmpfs /dev

echo ""
echo "ArxOS initramfs: locating live filesystem..."
sleep 1

# Try common block devices for the ISO
for dev in /dev/sr0 /dev/sda /dev/sdb /dev/vda /dev/loop0; do
    [ -b "$dev" ] || continue
    mount "$dev" /run/media/cdrom 2>/dev/null || continue
    if [ -f /run/media/cdrom/live/filesystem.squashfs ]; then
        echo "Found live filesystem on $dev"
        break
    fi
    umount /run/media/cdrom 2>/dev/null
done

if [ ! -f /run/media/cdrom/live/filesystem.squashfs ]; then
    echo "FATAL: Cannot find filesystem.squashfs"
    exec /bin/sh
fi

mount -t squashfs -o loop /run/media/cdrom/live/filesystem.squashfs /newroot

mount --move /sys  /newroot/sys
mount --move /proc /newroot/proc
mount --move /dev  /newroot/dev

exec switch_root /newroot /sbin/init
INITEOF
    chmod +x "${INITRAMFS_BUILD}/init"

    (cd "${INITRAMFS_BUILD}" && find . -print0 | cpio --null -ov --format=newc 2>/dev/null | gzip -9 > "${ISO_DIR}/boot/initramfs.img")
    info "Custom initramfs generated."
fi

# ==============================================================================
# PHASE 3: Create SquashFS + ISO
# ==============================================================================
info "========== PHASE 3: ISO Generation =========="

info "Creating squashfs (xz compression)..."
mksquashfs "${ROOTFS_DIR}" "${ISO_DIR}/live/filesystem.squashfs" \
    -comp xz -Xbcj x86 -e boot -noappend -quiet

SQFS_SIZE=$(du -sh "${ISO_DIR}/live/filesystem.squashfs" | cut -f1)
info "SquashFS size: ${SQFS_SIZE}"

# GRUB config (EFI boot)
cat <<EOF > "${ISO_DIR}/boot/grub/grub.cfg"
set default=0
set timeout=5

insmod all_video
insmod gzio

menuentry "ArxOS Live (x86_64)" {
    linux /boot/vmlinuz quiet
    initrd /boot/initramfs.img
}

menuentry "ArxOS Live (verbose boot)" {
    linux /boot/vmlinuz
    initrd /boot/initramfs.img
}
EOF

# ISOLINUX config (BIOS boot)
cat <<EOF > "${ISO_DIR}/isolinux/isolinux.cfg"
DEFAULT arxos
PROMPT 0
TIMEOUT 50

LABEL arxos
  MENU LABEL ArxOS Live (x86_64)
  KERNEL /boot/vmlinuz
  APPEND initrd=/boot/initramfs.img quiet

LABEL verbose
  MENU LABEL ArxOS Live (verbose)
  KERNEL /boot/vmlinuz
  APPEND initrd=/boot/initramfs.img
EOF

# Copy ISOLINUX binaries from host
ISOLINUX_BIN=""
for path in /usr/lib/ISOLINUX/isolinux.bin /usr/share/syslinux/isolinux.bin /usr/lib/syslinux/bios/isolinux.bin; do
    [ -f "$path" ] && ISOLINUX_BIN="$path" && break
done

LDLINUX_C32=""
for path in /usr/lib/syslinux/modules/bios/ldlinux.c32 /usr/share/syslinux/ldlinux.c32 /usr/lib/syslinux/bios/ldlinux.c32; do
    [ -f "$path" ] && LDLINUX_C32="$path" && break
done

ISOHDPFX=""
for path in /usr/lib/ISOLINUX/isohdpfx.bin /usr/share/syslinux/isohdpfx.bin /usr/lib/syslinux/bios/isohdpfx.bin; do
    [ -f "$path" ] && ISOHDPFX="$path" && break
done

if [ -n "${ISOLINUX_BIN}" ]; then
    cp "${ISOLINUX_BIN}" "${ISO_DIR}/isolinux/"
    info "ISOLINUX: ${ISOLINUX_BIN}"
else
    warn "isolinux.bin not found — BIOS boot may not work. Install syslinux/isolinux."
    touch "${ISO_DIR}/isolinux/isolinux.bin"
fi

[ -n "${LDLINUX_C32}" ] && cp "${LDLINUX_C32}" "${ISO_DIR}/isolinux/" || true

# EFI image placeholder
mkdir -p "${ISO_DIR}/boot/grub/efi"
touch "${ISO_DIR}/boot/grub/efi.img"

[ -z "${ISOHDPFX}" ] && ISOHDPFX="${ISO_DIR}/isolinux/isolinux.bin"

# Generate hybrid ISO
info "Running xorriso..."
ISO_PATH="${OUTPUT_DIR}/${ISO_NAME}"

xorriso -as mkisofs -iso-level 3 \
    -full-iso9660-filenames \
    -volid "ARXOS_LIVE" \
    -o "${ISO_PATH}" \
    -isohybrid-mbr "${ISOHDPFX}" \
    -eltorito-boot isolinux/isolinux.bin \
    -eltorito-catalog isolinux/boot.cat \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    "${ISO_DIR}" 2>&1 || warn "xorriso reported issues (see above)."

if [ ! -f "${ISO_PATH}" ]; then
    die "ISO generation failed — output file not found."
fi

# Checksum
(cd "${OUTPUT_DIR}" && sha256sum "${ISO_NAME}" > "${ISO_NAME}.sha256")

# ==============================================================================
# Summary
# ==============================================================================
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
ISO_SIZE=$(du -sh "${ISO_PATH}" | cut -f1)

echo ""
info "╔════════════════════════════════════════════╗"
info "║        ArxOS ISO Build Complete            ║"
info "╠════════════════════════════════════════════╣"
info "║  ISO:      ${ISO_PATH}"
info "║  Size:     ${ISO_SIZE}"
info "║  Checksum: ${ISO_PATH}.sha256"
info "║  Time:     ${ELAPSED} seconds"
info "║  Login:    arxos / arxos"
info "╚════════════════════════════════════════════╝"
echo ""
exit 0
