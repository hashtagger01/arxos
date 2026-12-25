#!/usr/bin/env bash
# Install and enable ArxOS AppArmor and eBPF security components in a rootfs.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 ROOTFS PROJECT_DIR" >&2
    exit 2
fi

ROOTFS="$(realpath "$1")"
PROJECT_DIR="$(realpath "$2")"

die() {
    echo "[ERROR] $*" >&2
    exit 1
}

[ -x "${ROOTFS}/bin/busybox" ] || die "Root filesystem is not bootstrapped: ${ROOTFS}"
[ -f "${PROJECT_DIR}/security/ebpf_monitor.c" ] || die "Missing security/ebpf_monitor.c"

SECURITY_DIR="${ROOTFS}/opt/arxos/security"
mkdir -p "${SECURITY_DIR}" "${ROOTFS}/etc/init.d"
if cmp -s "${PROJECT_DIR}/security/ebpf_monitor.c" "${SECURITY_DIR}/ebpf_monitor.c"; then
    SOURCE_CHANGED=0
else
    install -m 0644 "${PROJECT_DIR}/security/ebpf_monitor.c" "${SECURITY_DIR}/ebpf_monitor.c"
    SOURCE_CHANGED=1
fi
install -m 0755 "${PROJECT_DIR}/scripts/init.d/arxos-ebpf-monitor" \
    "${ROOTFS}/etc/init.d/arxos-ebpf-monitor"

echo "[INFO] Preparing the ArxOS eBPF monitor in the Alpine rootfs..."
chroot "${ROOTFS}" /bin/sh -c '
    set -eu
    if [ ! -x /etc/init.d/apparmor ] || \
       [ ! -r /etc/apparmor.d/abstractions/user-download ]; then
        apk add --no-cache apparmor apparmor-utils apparmor-openrc apparmor-profiles
    fi
    [ -x /etc/init.d/apparmor ] || {
        echo "AppArmor OpenRC service was not installed" >&2
        exit 1
    }
    if [ "$1" -eq 1 ] || [ ! -s /opt/arxos/security/ebpf_monitor.bpf.o ] || \
       [ ! -x /usr/local/sbin/arxos-ebpf-monitor ]; then
        echo "[INFO] Compiling the eBPF monitor..."
        mkdir -p /usr/local/sbin
        apk add --no-cache libbpf libelf zlib
        apk add --no-cache --virtual .arxos-ebpf-build-deps \
            clang18 binutils libbpf-dev linux-headers

        cd /opt/arxos/security
        clang-18 -O2 -g -target bpf -D__TARGET_ARCH_x86 \
            -c ebpf_monitor.c -o ebpf_monitor.bpf.o
        clang-18 -O2 -Wall -Wextra -DUSERSPACE_LOADER \
            ebpf_monitor.c -o /usr/local/sbin/arxos-ebpf-monitor \
            -lbpf -lelf -lz

        apk del .arxos-ebpf-build-deps
        chmod 0644 /opt/arxos/security/ebpf_monitor.bpf.o
        chmod 0755 /usr/local/sbin/arxos-ebpf-monitor
    else
        echo "[INFO] Reusing the compiled eBPF monitor."
    fi
    rc-update add apparmor boot
    rc-update add arxos-ebpf-monitor default
' sh "${SOURCE_CHANGED}"

echo "[INFO] AppArmor and the eBPF monitor are enabled for boot."
