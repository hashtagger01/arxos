#!/usr/bin/env bash
# Interactive ArxOS disk installer. Every selected disk is fully erased.
set -euo pipefail

die() { echo "[ERROR] $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "Required command is missing: $1"; }

if [ "$(id -u)" -ne 0 ]; then
    exec sudo /usr/local/sbin/arxos-install "$@"
fi

for tool in lsblk awk sfdisk wipefs mkfs.ext4 mkfs.vfat mount umount rsync blkid chroot mkinitfs grub-install findmnt; do
    need "$tool"
done

echo "ArxOS installer — the selected disk will be erased completely."
echo
lsblk -d -o NAME,SIZE,MODEL,TYPE | awk 'NR == 1 || $NF == "disk"'
mapfile -t DISKS < <(lsblk -dnpo NAME,TYPE | awk '$2 == "disk" { print $1 }')
[ "${#DISKS[@]}" -gt 0 ] || die "No whole disks were found."
echo
read -r -p "Enter the whole disk path to install to (for example /dev/sda): " DISK
DISK="$(readlink -f "$DISK")"
[[ " ${DISKS[*]} " == *" ${DISK} "* ]] || die "Choose one of the whole disks listed above."

if lsblk -nrpo MOUNTPOINTS "$DISK" | grep -q '[^[:space:]]'; then
    die "The selected disk or one of its partitions is mounted. Unmount it first."
fi
while IFS= read -r swap_device; do
    [ -n "$swap_device" ] || continue
    backing_source="$swap_device"
    if [ -f "$swap_device" ]; then
        backing_source="$(findmnt -nro SOURCE -T "$swap_device" 2>/dev/null || true)"
    fi
    backing_devices="$(lsblk -srnpo NAME "$backing_source" 2>/dev/null || true)"
    if printf '%s\n' "$backing_devices" | grep -Fxq "$DISK"; then
        die "The selected disk has active swap. Disable it first."
    fi
done < <(swapon --show=NAME --noheadings 2>/dev/null || true)

DISK_BYTES="$(lsblk -bdno SIZE "$DISK")"
[ "$DISK_BYTES" -ge 2147483648 ] || die "The selected disk must be at least 2 GiB."
echo
echo "All partitions and data on ${DISK} will be destroyed."
read -r -p "Type ERASE ${DISK} to continue: " CONFIRM
[ "$CONFIRM" = "ERASE ${DISK}" ] || die "Confirmation did not match; no disk changes were made."

if [[ "$DISK" =~ [0-9]$ ]]; then
    ESP_PART="${DISK}p2"
    ROOT_PART="${DISK}p3"
else
    ESP_PART="${DISK}2"
    ROOT_PART="${DISK}3"
fi

cat <<'PARTITIONS' | sfdisk --wipe always --wipe-partitions always "$DISK"
label: gpt
unit: sectors
first-lba: 2048

start=2048, size=2048, type=21686148-6449-6E6F-744E-656564454649
start=4096, size=1048576, type=U
start=1052672, type=L
PARTITIONS
partprobe "$DISK" 2>/dev/null || blockdev --rereadpt "$DISK" 2>/dev/null || true
udevadm settle 2>/dev/null || sleep 2

mkfs.vfat -F 32 -n ARXOS_EFI "$ESP_PART"
mkfs.ext4 -F -L ARXOS_ROOT "$ROOT_PART"

TARGET="/mnt/arxos-installer"
mkdir -p "$TARGET"
cleanup() {
    for mount_path in "$TARGET/run" "$TARGET/dev" "$TARGET/proc" "$TARGET/sys" "$TARGET/boot/efi" "$TARGET"; do
        mountpoint -q "$mount_path" && umount "$mount_path" 2>/dev/null || true
    done
}
trap cleanup EXIT INT TERM

mount "$ROOT_PART" "$TARGET"
mkdir -p "$TARGET/boot/efi" "$TARGET/boot/grub"
mount "$ESP_PART" "$TARGET/boot/efi"

ISO_ROOT="/run/media/cdrom"
[ -f "${ISO_ROOT}/boot/vmlinuz" ] || die "Live ISO kernel not found at ${ISO_ROOT}/boot/vmlinuz."
KERNEL_VERSION=""
for module_dir in /lib/modules/*; do
    [ -d "$module_dir" ] || continue
    KERNEL_VERSION="${module_dir##*/}"
    break
done
[ -n "$KERNEL_VERSION" ] || die "Live kernel modules were not found."

echo "Copying ArxOS to ${ROOT_PART}..."
rsync -aHAX --numeric-ids --one-file-system \
    --exclude='/dev/***' --exclude='/proc/***' --exclude='/sys/***' \
    --exclude='/run/***' --exclude='/tmp/***' --exclude='/mnt/***' \
    --exclude='/media/***' --exclude='/var/tmp/***' --exclude='/var/cache/apk/***' \
    --exclude='/lower/***' --exclude='/upper/***' --exclude='/work/***' \
    / "$TARGET/"
install -m 0644 "${ISO_ROOT}/boot/vmlinuz" "${TARGET}/boot/vmlinuz-arxos"
touch "${TARGET}/etc/arxos-persistent-install"
MACHINE_ID="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
rm -f "${TARGET}/etc/machine-id"
printf '%s\n' "$MACHINE_ID" > "${TARGET}/etc/machine-id"
mkdir -p "${TARGET}/var/lib/dbus"
ln -sfn /etc/machine-id "${TARGET}/var/lib/dbus/machine-id"

ROOT_UUID="$(blkid -s UUID -o value "$ROOT_PART")"
ESP_UUID="$(blkid -s UUID -o value "$ESP_PART")"
cat > "${TARGET}/etc/fstab" <<EOF
UUID=${ROOT_UUID} / ext4 rw,relatime 0 1
UUID=${ESP_UUID} /boot/efi vfat umask=0077 0 2
proc /proc proc nosuid,noexec,nodev 0 0
sysfs /sys sysfs nosuid,noexec,nodev 0 0
devtmpfs /dev devtmpfs nosuid 0 0
devpts /dev/pts devpts nosuid,noexec,gid=5,mode=620 0 0
tmpfs /tmp tmpfs nosuid,noexec,nodev 0 0
tmpfs /run tmpfs nosuid,nodev 0 0
EOF

mkdir -p "$TARGET/dev" "$TARGET/proc" "$TARGET/sys" "$TARGET/run"
mount --bind /dev "$TARGET/dev"
mount --bind /proc "$TARGET/proc"
mount --bind /sys "$TARGET/sys"
mount --bind /run "$TARGET/run"
mkdir -p "${TARGET}/etc/mkinitfs"
cat > "${TARGET}/etc/mkinitfs/mkinitfs.conf" <<'EOF'
features="ata base ide scsi usb virtio ext4"
EOF
chroot "$TARGET" mkinitfs -b / -o /boot/initramfs-arxos "$KERNEL_VERSION"

cat > "${TARGET}/boot/grub/grub.cfg" <<EOF
set default=0
set timeout=5
search --no-floppy --fs-uuid --set=root ${ROOT_UUID}
menuentry "ArxOS" {
    linux /boot/vmlinuz-arxos root=UUID=${ROOT_UUID} rootfstype=ext4 rw apparmor=1 lsm=landlock,lockdown,yama,integrity,apparmor quiet
    initrd /boot/initramfs-arxos
}
EOF

chroot "$TARGET" grub-install --target=x86_64-efi --efi-directory=/boot/efi \
    --bootloader-id=ArxOS --removable --no-nvram --recheck
chroot "$TARGET" grub-install --target=i386-pc --recheck "$DISK"

echo
echo "Set a new password for the installed ArxOS account:"
chroot "$TARGET" passwd arxos
echo
echo "ArxOS is installed on ${DISK}. Remove the live media and reboot."
