#!/usr/bin/env bash
# Create a live-ISO initramfs for kernels whose storage drivers are modules.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 ROOTFS ISO_STAGE" >&2
    exit 2
fi

ROOTFS="$(realpath "$1")"
ISO_STAGE="$(realpath "$2")"
INITDIR="${ROOTFS}/tmp/arxos-live-initramfs"
INITRAMFS="${ISO_STAGE}/boot/initramfs.img"
KERNEL_VERSION="$(cat "${ROOTFS}/etc/arxos-kernel-release" 2>/dev/null || true)"

if [ -z "$KERNEL_VERSION" ]; then
    for module_dir in "${ROOTFS}"/lib/modules/*; do
        [ -d "$module_dir" ] || continue
        KERNEL_VERSION="${module_dir##*/}"
        break
    done
fi
[ -n "$KERNEL_VERSION" ] || { echo "Kernel modules not found in ${ROOTFS}/lib/modules" >&2; exit 1; }
[ -x "${ROOTFS}/bin/busybox" ] || { echo "BusyBox is missing from rootfs" >&2; exit 1; }

for tool in cpio gzip xz; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Missing host tool: $tool" >&2; exit 1; }
done

rm -rf "$INITDIR"
mkdir -p "$INITDIR/bin" "$INITDIR/sbin" "$INITDIR/etc" "$INITDIR/proc" \
    "$INITDIR/sys" "$INITDIR/dev" "$INITDIR/newroot" \
    "$INITDIR/run/media/cdrom" "$INITDIR/lib/modules/${KERNEL_VERSION}"
install -m 0755 "${ROOTFS}/bin/busybox" "$INITDIR/bin/busybox"
cp "${ROOTFS}"/lib/ld-musl-*.so.1 "$INITDIR/lib/" 2>/dev/null || true
for loader in "$INITDIR"/lib/ld-musl-*.so.1; do
    [ -f "$loader" ] || continue
    ln -sf "$(basename "$loader")" "$INITDIR/lib/libc.musl-x86_64.so.1"
done

MODULES="usb_storage uas xhci_pci ehci_pci ohci_pci ahci ata_piix sd_mod sr_mod cdrom loop squashfs isofs overlay nvme nvme_core virtio_pci virtio_blk"
MODULE_PATHS=""
for module in $MODULES; do
    MODULE_PATHS+="$(chroot "$ROOTFS" modprobe -S "$KERNEL_VERSION" --show-depends "$module" 2>/dev/null || true)\n"
done

while IFS= read -r module_path; do
    [ -n "$module_path" ] || continue
    relative_path="${module_path#/}"
    source_path="${ROOTFS}/${relative_path}"
    target_path="${INITDIR}/${relative_path}"
    case "$module_path" in
        *.ko.gz)
            target_path="${target_path%.gz}"
            mkdir -p "$(dirname "$target_path")"
            gzip -dc "$source_path" > "$target_path"
            ;;
        *.ko.xz)
            target_path="${target_path%.xz}"
            mkdir -p "$(dirname "$target_path")"
            xz -dc "$source_path" > "$target_path"
            ;;
        *.ko)
            mkdir -p "$(dirname "$target_path")"
            cp -L "$source_path" "$target_path"
            ;;
        *) continue ;;
    esac
done < <(printf '%b' "$MODULE_PATHS" | awk '$1 == "insmod" { print $2 }' | sort -u)

chroot "$ROOTFS" depmod -b /tmp/arxos-live-initramfs "$KERNEL_VERSION"

cat > "$INITDIR/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox --install -s /bin
/bin/busybox --install -s /sbin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
mdev -s

for mod in usb_storage uas xhci_pci ehci_pci ohci_pci ahci ata_piix sd_mod sr_mod cdrom loop squashfs isofs overlay nvme virtio_pci virtio_blk; do
    modprobe "$mod" 2>/dev/null || true
done
mdev -s
sleep 2

mkdir -p /run/media/cdrom
FOUND=0
for dev in /dev/sr0 /dev/sr1 /dev/sda /dev/sdb /dev/sdc /dev/vda /dev/hda; do
    [ -b "$dev" ] || continue
    mount -r -t iso9660 "$dev" /run/media/cdrom 2>/dev/null || continue
    if [ -f /run/media/cdrom/live/filesystem.squashfs ]; then
        FOUND=1
        break
    fi
    umount /run/media/cdrom 2>/dev/null
done
if [ "$FOUND" -ne 1 ]; then
    echo "FATAL: Cannot find the ArxOS live filesystem."
    exec /bin/sh
fi

mkdir -p /lower /upper /work /newroot
if ! mount -t squashfs -o loop /run/media/cdrom/live/filesystem.squashfs /lower; then
    echo "FATAL: Cannot mount the live SquashFS image (check kernel compression support)."
    exec /bin/sh
fi
mount -t tmpfs tmpfs /upper
mkdir -p /upper/rw /upper/work
if ! mount -t overlay overlay -o lowerdir=/lower,upperdir=/upper/rw,workdir=/upper/work /newroot; then
    echo "FATAL: Cannot mount the writable OverlayFS root."
    exec /bin/sh
fi
mkdir -p /newroot/run/media/cdrom /newroot/lower
if ! mount --move /run/media/cdrom /newroot/run/media/cdrom; then
    echo "FATAL: Cannot move the live media mount into the new root."
    exec /bin/sh
fi
if ! mount --move /lower /newroot/lower; then
    echo "FATAL: Cannot move the SquashFS mount into the new root."
    exec /bin/sh
fi
mkdir -p /newroot/upper
if ! mount --move /upper /newroot/upper || \
   ! mount --move /sys /newroot/sys || \
   ! mount --move /proc /newroot/proc || \
   ! mount --move /dev /newroot/dev; then
    echo "FATAL: Cannot move the live system mounts into the new root."
    exec /bin/sh
fi
exec switch_root /newroot /sbin/init
echo "FATAL: switch_root could not start /sbin/init."
exec /bin/sh
INIT
chmod 0755 "$INITDIR/init"

(cd "$INITDIR" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9 > "$INITRAMFS")
rm -rf "$INITDIR"
echo "[INFO] Built live initramfs for kernel ${KERNEL_VERSION}: ${INITRAMFS}"
