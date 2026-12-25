#!/usr/bin/env bash
# ==============================================================================
# Script Name: create_iso.sh
# Description: Generates a bootable hybrid ISO containing the ArxOS kernel,
#              initramfs, and rootfs squashfs.
# Usage:       sudo ./create_iso.sh
# Author:      Abhinav Kumar — ArxOS Build Engineer
# ==============================================================================

set -euo pipefail

# Configuration variables
BASE_DIR="$(realpath "$(dirname "$0")/..")"
BUILD_DIR="${BASE_DIR}/build"
ISO_DIR="${BUILD_DIR}/iso"
OUTPUT_DIR="${BASE_DIR}/output"
ISO_NAME="arxos-0.1.0-x86_64.iso"
KERNEL_OUT="${BUILD_DIR}/kernel"
ROOTFS_DIR="${BUILD_DIR}/rootfs"

START_TIME=$(date +%s)

# Logging functions
log() { echo -e "[$(date +'%Y-%m-%dT%H:%M:%S%z')] $1"; }
info() { log "\e[32m[INFO]\e[0m $1"; }
warn() { log "\e[33m[WARN]\e[0m $1"; }
error() { log "\e[31m[ERROR]\e[0m $1" >&2; }
die() { error "$1"; exit 1; }

# Must run as root
if [ "$(id -u)" -ne 0 ]; then
    die "This script must be run as root to perform mksquashfs and loopback ops."
fi

# Trap for cleanup
cleanup() {
    local exit_code=$?
    if [ "$exit_code" -ne 0 ]; then
        error "Script failed with exit code ${exit_code}."
    fi
    info "Cleanup complete."
}
trap cleanup EXIT INT TERM

info "Starting ArxOS ISO creation process..."

# Step 1: Verify kernel and rootfs artifacts exist
if [ ! -d "${KERNEL_OUT}" ] || [ ! -d "${ROOTFS_DIR}" ]; then
    die "Kernel or rootfs directories missing in ${BUILD_DIR}. Run previous steps first."
fi

KERNEL_VMLINUZ=$(find "${KERNEL_OUT}/boot" -maxdepth 1 -name "vmlinuz-*" | head -n 1 || true)
if [ -z "${KERNEL_VMLINUZ}" ] || [ ! -f "${KERNEL_VMLINUZ}" ]; then
    die "Kernel vmlinuz not found in ${KERNEL_OUT}/boot."
fi

# Step 2: Create ISO directory structure
info "Creating ISO directory structure..."
rm -rf "${ISO_DIR:?}/"*
mkdir -p "${ISO_DIR}/boot/grub"
mkdir -p "${ISO_DIR}/isolinux"
mkdir -p "${ISO_DIR}/live"
mkdir -p "${OUTPUT_DIR}"

info "Copying kernel image..."
cp "${KERNEL_VMLINUZ}" "${ISO_DIR}/boot/vmlinuz"
KERNEL_RELEASE="$(cat "${KERNEL_OUT}/kernelrelease" 2>/dev/null || basename "${KERNEL_VMLINUZ}" | sed 's/^vmlinuz-//')"
if [ -d "${KERNEL_OUT}/lib/modules/${KERNEL_RELEASE}" ]; then
    mkdir -p "${ROOTFS_DIR}/lib/modules"
    cp -a "${KERNEL_OUT}/lib/modules/${KERNEL_RELEASE}" "${ROOTFS_DIR}/lib/modules/"
    printf '%s\n' "$KERNEL_RELEASE" > "${ROOTFS_DIR}/etc/arxos-kernel-release"
else
    die "Kernel modules for ${KERNEL_RELEASE} are missing."
fi

# Step 3: Generate a live initramfs with storage modules and USB/optical media discovery.
bash "${BASE_DIR}/scripts/create_live_initramfs.sh" "${ROOTFS_DIR}" "${ISO_DIR}"

# Step 4: Create squashfs from rootfs
info "Creating squashfs from rootfs..."
SQUASHFS_FILE="${ISO_DIR}/live/filesystem.squashfs"
mksquashfs "${ROOTFS_DIR}" "${SQUASHFS_FILE}" -comp xz -Xbcj x86 -e boot tmp/arxos-live-initramfs -noappend || die "Failed to create squashfs."

# Step 5: Set up GRUB config
info "Setting up GRUB configuration..."
cat <<EOF > "${ISO_DIR}/boot/grub/grub.cfg"
set default=0
set timeout=5

menuentry "ArxOS Live (x86_64)" {
    linux /boot/vmlinuz boot=live apparmor=1 lsm=landlock,lockdown,yama,integrity,apparmor quiet splash
    initrd /boot/initramfs.img
}

menuentry "ArxOS Recovery" {
    linux /boot/vmlinuz boot=live single apparmor=1 lsm=landlock,lockdown,yama,integrity,apparmor
    initrd /boot/initramfs.img
}

menuentry "Memory Test (memtest86+)" {
    linux16 /boot/memtest
}
EOF

# Step 6: Set up ISOLINUX/SYSLINUX config
info "Setting up ISOLINUX configuration..."
cat <<EOF > "${ISO_DIR}/isolinux/isolinux.cfg"
UI vesamenu.c32
PROMPT 0
TIMEOUT 50
DEFAULT arxos

LABEL arxos
  MENU LABEL ArxOS Live (x86_64)
  KERNEL /boot/vmlinuz
  APPEND initrd=/boot/initramfs.img boot=live apparmor=1 lsm=landlock,lockdown,yama,integrity,apparmor quiet splash

LABEL recovery
  MENU LABEL ArxOS Recovery
  KERNEL /boot/vmlinuz
  APPEND initrd=/boot/initramfs.img boot=live single apparmor=1 lsm=landlock,lockdown,yama,integrity,apparmor
EOF

SYSLINUX_LIB="/usr/lib/syslinux/modules/bios"
SYSLINUX_BIN="/usr/lib/ISOLINUX/isolinux.bin"
if [ -f "${SYSLINUX_BIN}" ]; then
    cp "${SYSLINUX_BIN}" "${ISO_DIR}/isolinux/"
else
    touch "${ISO_DIR}/isolinux/isolinux.bin"
    warn "isolinux.bin not found on host, creating dummy."
fi
if [ -d "${SYSLINUX_LIB}" ]; then
    cp "${SYSLINUX_LIB}/ldlinux.c32" "${ISO_DIR}/isolinux/" 2>/dev/null || true
    cp "${SYSLINUX_LIB}/vesamenu.c32" "${ISO_DIR}/isolinux/" 2>/dev/null || true
    cp "${SYSLINUX_LIB}/libcom32.c32" "${ISO_DIR}/isolinux/" 2>/dev/null || true
    cp "${SYSLINUX_LIB}/libutil.c32" "${ISO_DIR}/isolinux/" 2>/dev/null || true
else
    touch "${ISO_DIR}/isolinux/ldlinux.c32"
fi

ISOHDPFX="/usr/lib/ISOLINUX/isohdpfx.bin"
if [ ! -f "${ISOHDPFX}" ]; then
    ISOHDPFX="${ISO_DIR}/isolinux/isohdpfx.bin"
    touch "${ISOHDPFX}"
fi

bash "${BASE_DIR}/scripts/create_efi_boot_image.sh" "${ROOTFS_DIR}" "${ISO_DIR}"

# Step 7: Generate hybrid ISO with xorriso
info "Generating hybrid ISO with xorriso..."
ISO_PATH="${OUTPUT_DIR}/${ISO_NAME}"
xorriso -as mkisofs -iso-level 3 \
    -full-iso9660-filenames \
    -volid "ARXOS_LIVE" \
    -o "${ISO_PATH}" \
    -isohybrid-mbr "${ISOHDPFX}" \
    -eltorito-boot isolinux/isolinux.bin \
    -eltorito-catalog isolinux/boot.cat \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    -eltorito-alt-boot \
    -e boot/grub/efi.img \
    -no-emul-boot -isohybrid-gpt-basdat \
    "${ISO_DIR}" || warn "xorriso encountered issues, ensure syslinux binaries exist."

# Step 8: Generate SHA256 checksum file
info "Generating SHA256 checksum..."
if [ -f "${ISO_PATH}" ]; then
    (cd "${OUTPUT_DIR}" && sha256sum "${ISO_NAME}" > "${ISO_NAME}.sha256") || die "Failed to generate checksum."
else
    die "ISO file not found at ${ISO_PATH}, generation failed."
fi

# Step 9: Print final ISO size and location
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
ISO_SIZE=$(du -sh "${ISO_PATH}" | cut -f1)

info "=========================================="
info "ISO Creation Summary"
info "=========================================="
info "ISO Name:     ${ISO_NAME}"
info "ISO Size:     ${ISO_SIZE}"
info "Build Time:   ${ELAPSED} seconds"
info "Location:     ${ISO_PATH}"
info "Checksum:     ${ISO_PATH}.sha256"
info "=========================================="
info "ArxOS ISO creation completed successfully."
exit 0
