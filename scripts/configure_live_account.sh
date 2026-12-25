#!/usr/bin/env bash
# Set a per-build live password and remove passwordless/autologin defaults.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 ROOTFS CREDENTIALS_FILE" >&2
    exit 2
fi

ROOTFS="$(realpath "$1")"
CREDENTIALS_DIR="$(dirname "$2")"
CREDENTIALS_NAME="$(basename "$2")"
umask 077
mkdir -p "$CREDENTIALS_DIR"
CREDENTIALS="$(cd "$CREDENTIALS_DIR" && pwd)/${CREDENTIALS_NAME}"
[ -x "${ROOTFS}/bin/busybox" ] || { echo "Invalid rootfs: ${ROOTFS}" >&2; exit 1; }

PASSWORD="$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"
[ "${#PASSWORD}" -eq 48 ] || { echo "Could not generate live password" >&2; exit 1; }

if ! chroot "$ROOTFS" id -u arxos >/dev/null 2>&1; then
    chroot "$ROOTFS" /bin/sh -c 'adduser -D -s /bin/bash arxos'
fi
printf 'arxos:%s\n' "$PASSWORD" | chroot "$ROOTFS" chpasswd
chroot "$ROOTFS" passwd -l root

mkdir -p "${ROOTFS}/etc/sudoers.d"
printf 'arxos ALL=(ALL) ALL\n' > "${ROOTFS}/etc/sudoers.d/arxos"
chmod 0440 "${ROOTFS}/etc/sudoers.d/arxos"

if [ -d "${ROOTFS}/etc/lightdm" ]; then
    while IFS= read -r lightdm_config; do
        sed -i -e '/^[[:space:]]*autologin-user[[:space:]]*=/d' \
            -e '/^[[:space:]]*autologin-user-timeout[[:space:]]*=/d' \
            "$lightdm_config"
    done < <(find "${ROOTFS}/etc/lightdm" -type f -name '*.conf' -print)
fi
if [ -f "${ROOTFS}/etc/inittab" ]; then
    sed -i 's|^tty1::.*login -f arxos.*|tty1::respawn:/sbin/getty 38400 tty1|' \
        "${ROOTFS}/etc/inittab"
fi

cat > "$CREDENTIALS" <<EOF
ArxOS live account credentials
Username: arxos
Password: ${PASSWORD}

The password is unique to this build. Change it after installation with: passwd
EOF
chmod 0600 "$CREDENTIALS"
if [ -n "${SUDO_UID:-}" ] && [ -n "${SUDO_GID:-}" ]; then
    chown "${SUDO_UID}:${SUDO_GID}" "$CREDENTIALS"
fi
unset PASSWORD
echo "[INFO] Live password generated; credentials saved to ${CREDENTIALS} (mode 0600)."
