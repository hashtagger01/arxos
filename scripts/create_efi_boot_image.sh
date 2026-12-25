#!/usr/bin/env bash
# Build a real FAT EFI El Torito image containing standalone GRUB.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 ROOTFS ISO_STAGE" >&2
    exit 2
fi

ROOTFS="$(realpath "$1")"
ISO_STAGE="$(realpath "$2")"
EFI_IMAGE="${ISO_STAGE}/boot/grub/efi.img"
EFI_CONFIG="${ROOTFS}/tmp/arxos-efi-grub.cfg"

for tool in truncate cp chroot; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Missing host tool: $tool" >&2; exit 1; }
done
[ -x "${ROOTFS}/usr/bin/grub-mkstandalone" ] || { echo "grub-mkstandalone is missing from rootfs" >&2; exit 1; }
[ -x "${ROOTFS}/sbin/mkfs.vfat" ] || { echo "dosfstools is missing from rootfs" >&2; exit 1; }

mkdir -p "$(dirname "$EFI_IMAGE")"
cat > "$EFI_CONFIG" <<'EOF'
search --no-floppy --label ARXOS_LIVE --set=root
set prefix=($root)/boot/grub
configfile $prefix/grub.cfg
EOF

chroot "$ROOTFS" /usr/bin/grub-mkstandalone \
    --format=x86_64-efi \
    --output=/tmp/BOOTX64.EFI \
    --modules="part_gpt fat iso9660 normal linux search search_label configfile all_video" \
    "boot/grub/grub.cfg=/tmp/arxos-efi-grub.cfg"

truncate -s 16M "$EFI_IMAGE"
cp "$EFI_IMAGE" "${ROOTFS}/tmp/arxos-efi.img"
chroot "$ROOTFS" /sbin/mkfs.vfat -F 16 -n ARXOS_EFI /tmp/arxos-efi.img >/dev/null
chroot "$ROOTFS" /usr/bin/mmd -i /tmp/arxos-efi.img ::/EFI ::/EFI/BOOT
chroot "$ROOTFS" /usr/bin/mcopy -i /tmp/arxos-efi.img \
    /tmp/BOOTX64.EFI ::/EFI/BOOT/BOOTX64.EFI
mkdir -p "${ISO_STAGE}/EFI/BOOT"
cp "${ROOTFS}/tmp/BOOTX64.EFI" "${ISO_STAGE}/EFI/BOOT/BOOTX64.EFI"
cp "${ROOTFS}/tmp/arxos-efi.img" "$EFI_IMAGE"
rm -f "$EFI_CONFIG" "${ROOTFS}/tmp/arxos-efi.img" "${ROOTFS}/tmp/BOOTX64.EFI"
echo "[INFO] Created UEFI boot image: ${EFI_IMAGE}"
