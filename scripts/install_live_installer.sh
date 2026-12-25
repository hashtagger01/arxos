#!/usr/bin/env bash
# Copy the disk installer into an ArxOS live root filesystem.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 ROOTFS PROJECT_DIR" >&2
    exit 2
fi

ROOTFS="$(realpath "$1")"
PROJECT_DIR="$(realpath "$2")"
INSTALLER="${PROJECT_DIR}/scripts/arxos-install.sh"
[ -f "$INSTALLER" ] || { echo "Missing installer: ${INSTALLER}" >&2; exit 1; }

install -D -m 0755 "$INSTALLER" "${ROOTFS}/usr/local/sbin/arxos-install"
mkdir -p "${ROOTFS}/usr/share/applications"
cat > "${ROOTFS}/usr/share/applications/arxos-installer.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Install ArxOS
Comment=Install ArxOS to a disk
Exec=xfce4-terminal --command="sudo /usr/local/sbin/arxos-install"
Icon=drive-harddisk
Terminal=false
Categories=System;
EOF
chmod 0644 "${ROOTFS}/usr/share/applications/arxos-installer.desktop"
