#!/usr/bin/env bash
# ==============================================================================
# Script Name: build_kernel.sh
# Description: Automates the download, verification, configuration, and
#              compilation of the Linux kernel for ArxOS.
# Usage:       ./build_kernel.sh [KERNEL_VERSION] [ARCH] [BUILD_DIR]
# Author:      Abhinav Kumar — ArxOS Build Engineer
# ==============================================================================

set -euo pipefail

# Configuration variables
KERNEL_VERSION="${1:-6.12.28}"
TARGET_ARCH="${2:-x86_64}"
KERNEL_MAJOR="${KERNEL_VERSION%.*}"
BASE_DIR="$(realpath "$(dirname "$0")/..")"
BUILD_DIR="$(realpath -m "${3:-${BASE_DIR}/build}")"
SRC_DIR="${BUILD_DIR}/sources"
KERNEL_SRC="${SRC_DIR}/linux-${KERNEL_VERSION}"
KERNEL_OUT="${BUILD_DIR}/kernel"
PATCHES_DIR="${BASE_DIR}/patches"
CONFIG_FILE="${BASE_DIR}/config/kernel.config"
case "$TARGET_ARCH" in
    x86_64|amd64) KBUILD_ARCH=x86 ;;
    *) KBUILD_ARCH="$TARGET_ARCH" ;;
esac

START_TIME=$(date +%s)

# Logging functions
log() { echo -e "[$(date +'%Y-%m-%dT%H:%M:%S%z')] $1"; }
info() { log "\e[32m[INFO]\e[0m $1"; }
warn() { log "\e[33m[WARN]\e[0m $1"; }
error() { log "\e[31m[ERROR]\e[0m $1" >&2; }
die() { error "$1"; exit 1; }

# Trap for cleanup and error handling
cleanup() {
    local exit_code=$?
    if [ "$exit_code" -ne 0 ]; then
        error "Script failed with exit code ${exit_code}."
    fi
    info "Cleanup complete."
}
trap cleanup EXIT INT TERM

info "Starting ArxOS kernel build process (Kernel version: ${KERNEL_VERSION})"

# Step 1: Check build dependencies
info "Checking build dependencies..."
for cmd in gcc make flex bison bc xz openssl gpg nproc wget tar depmod gawk diff; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        die "Required command '$cmd' is missing."
    fi
done
DIFF_VERSION="$(diff --version 2>/dev/null | head -n 1 || true)"
case "$DIFF_VERSION" in
    *GNU*) ;;
    *) die "GNU diffutils is required; BusyBox diff does not support Linux Kbuild." ;;
esac

HOST_UAPI_TYPES="/usr/include/asm/types.h"
if [ ! -r "$HOST_UAPI_TYPES" ]; then
    HOST_UAPI_TYPES="/usr/include/${TARGET_ARCH}-linux-gnu/asm/types.h"
fi
[ -r "$HOST_UAPI_TYPES" ] || die "Missing host Linux UAPI headers (install linux-headers or linux-libc-dev)."

# Alpine's default awk is BusyBox awk, which cannot parse some Kbuild generators.
HOST_TOOLS_DIR="${BUILD_DIR}/host-tools"
mkdir -p "$HOST_TOOLS_DIR"
ln -sfn "$(command -v gawk)" "${HOST_TOOLS_DIR}/awk"
export PATH="${HOST_TOOLS_DIR}:${PATH}"

# libelf check
if ! pkg-config --exists libelf 2>/dev/null && [ ! -r /usr/include/libelf.h ]; then
    warn "libelf not found in ldconfig. Ensure libelf-dev / elfutils-libelf-devel is installed."
fi

mkdir -p "${SRC_DIR}"
mkdir -p "${KERNEL_OUT}"

# Step 2: Download kernel source
KERNEL_URL="https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_MAJOR%%.*}.x/linux-${KERNEL_VERSION}.tar.xz"
KERNEL_SIG_URL="https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_MAJOR%%.*}.x/linux-${KERNEL_VERSION}.tar.sign"
KERNEL_TARBALL="${SRC_DIR}/linux-${KERNEL_VERSION}.tar.xz"
KERNEL_SIG="${SRC_DIR}/linux-${KERNEL_VERSION}.tar.sign"

if [ -f "${KERNEL_TARBALL}" ]; then
    info "Kernel tarball already downloaded."
else
    info "Downloading kernel source..."
    wget -q --show-progress -O "${KERNEL_TARBALL}" "${KERNEL_URL}" || die "Failed to download kernel source."
    wget -q --show-progress -O "${KERNEL_SIG}" "${KERNEL_SIG_URL}" || die "Failed to download kernel signature."
fi

# Step 3: Extract and verify
info "Verifying kernel signature..."
KERNEL_TAR="${KERNEL_TARBALL%.xz}"
if [ ! -f "${KERNEL_TAR}" ]; then
    info "Decompressing kernel tarball for verification..."
    xz -d -k "${KERNEL_TARBALL}" || die "Failed to decompress tarball."
fi

KERNEL_SIGNER_FINGERPRINT="647F28654894E3BD457199BE38DBBDC86092693E"
if ! gpg --list-keys "$KERNEL_SIGNER_FINGERPRINT" >/dev/null 2>&1; then
    info "Fetching Greg Kroah-Hartman's kernel signing key..."
    gpg --auto-key-locate wkd --locate-keys gregkh@kernel.org || \
        die "Could not fetch the Linux stable kernel signing key."
fi
gpg --list-keys "$KERNEL_SIGNER_FINGERPRINT" >/dev/null 2>&1 || \
    die "The imported kernel signing key does not match the expected fingerprint."

# Fail closed: do not build or install a kernel from an unverified archive.
gpg --verify "${KERNEL_SIG}" "${KERNEL_TAR}" || \
    die "Kernel source signature verification failed."
info "GPG signature verified successfully."

if [ ! -d "${KERNEL_SRC}" ]; then
    info "Extracting kernel source..."
    tar -xf "${KERNEL_TAR}" -C "${SRC_DIR}" || die "Failed to extract kernel source."
fi

# Step 4: Apply patches
if [ -d "${PATCHES_DIR}" ] && [ "$(ls -A "${PATCHES_DIR}" 2>/dev/null)" ]; then
    info "Applying patches from ${PATCHES_DIR}..."
    for patch in "${PATCHES_DIR}"/*.patch; do
        if [ -f "$patch" ]; then
            info "Applying $patch..."
            patch -d "${KERNEL_SRC}" -p1 < "$patch" || die "Failed to apply patch: $patch"
        fi
    done
else
    info "No patches found in ${PATCHES_DIR}."
fi

# Step 5: Configure kernel
info "Configuring kernel..."
cd "${KERNEL_SRC}"
if [ -f "${CONFIG_FILE}" ]; then
    info "Using custom config from ${CONFIG_FILE}..."
    cp "${CONFIG_FILE}" .config
else
    warn "Custom config ${CONFIG_FILE} not found. Generating default defconfig..."
    make ARCH="${KBUILD_ARCH}" defconfig
fi
make ARCH="${KBUILD_ARCH}" olddefconfig || die "Failed to configure kernel."
KERNEL_RELEASE="$(make ARCH="${KBUILD_ARCH}" -s kernelrelease)"

# Step 6: Compile
info "Compiling kernel..."
JOBS=$(nproc)
info "Using ${JOBS} concurrent jobs."
make ARCH="${KBUILD_ARCH}" -j"${JOBS}" || die "Failed to compile kernel."
info "Compiling modules..."
make ARCH="${KBUILD_ARCH}" modules -j"${JOBS}" || die "Failed to compile kernel modules."

# Step 7: Install kernel and modules
info "Installing kernel and modules to ${KERNEL_OUT}..."
rm -rf "${KERNEL_OUT:?}/"*
if [ -f "${KERNEL_SRC}/arch/${KBUILD_ARCH}/boot/bzImage" ]; then
    mkdir -p "${KERNEL_OUT}/boot"
    install -m 0644 "${KERNEL_SRC}/arch/${KBUILD_ARCH}/boot/bzImage" \
        "${KERNEL_OUT}/boot/vmlinuz-${KERNEL_RELEASE}"
else
    make ARCH="${KBUILD_ARCH}" INSTALL_PATH="${KERNEL_OUT}/boot" install || \
        die "Failed to install kernel."
fi
make ARCH="${KBUILD_ARCH}" INSTALL_MOD_PATH="${KERNEL_OUT}" modules_install || die "Failed to install modules."
printf '%s\n' "$KERNEL_RELEASE" > "${KERNEL_OUT}/kernelrelease"

# Step 8: Print summary
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
KERNEL_SIZE=$(du -sh "${KERNEL_OUT}/boot/vmlinuz-${KERNEL_RELEASE}" | cut -f1)
MODULE_COUNT=$(find "${KERNEL_OUT}/lib/modules/${KERNEL_RELEASE}" -type f -name "*.ko*" | wc -l)

info "=========================================="
info "Kernel Build Summary"
info "=========================================="
info "Version:      ${KERNEL_RELEASE} (${TARGET_ARCH})"
info "Image Size:   ${KERNEL_SIZE}"
info "Module Count: ${MODULE_COUNT}"
info "Build Time:   ${ELAPSED} seconds"
info "Output Dir:   ${KERNEL_OUT}"
info "=========================================="
info "Kernel build completed successfully."
exit 0
