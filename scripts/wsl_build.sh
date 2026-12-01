#!/bin/bash
# ==============================================================================
# ArxOS WSL ISO Builder
# Builds the ArxOS ISO from within WSL2 on a Windows host.
# Must be run as root inside WSL.
# Author: Abhinav Kumar
# ==============================================================================

set -euo pipefail

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
# Keep Linux ownership and setuid metadata on WSL's Linux filesystem; only output lives on /mnt/e.
BUILD="${ARXOS_BUILD_DIR:-/root/arxos-build}"
ROOTFS="${BUILD}/rootfs"
ISO_STAGE="${BUILD}/iso"
OUTPUT="${PROJ}/output"
ISO_NAME="arxos-0.1.0-x86_64.iso"
SRC="${BUILD}/sources"

ALPINE_VERSION="3.21"
ALPINE_MINOR="3.21.0"
ARCH="x86_64"
MIRROR="https://dl-cdn.alpinelinux.org/alpine"

START=$(date +%s)

info()  { echo -e "\e[32m[$(date +%H:%M:%S)] [INFO]\e[0m  $1"; }
warn()  { echo -e "\e[33m[$(date +%H:%M:%S)] [WARN]\e[0m  $1"; }
error() { echo -e "\e[31m[$(date +%H:%M:%S)] [ERROR]\e[0m $1" >&2; }
die()   { error "$1"; exit 1; }

cleanup() {
    local ec=$?
    for mp in dev/pts dev sys proc; do
        if mountpoint -q "${ROOTFS}/${mp}" 2>/dev/null; then
            umount -l "${ROOTFS}/${mp}" 2>/dev/null || true
        fi
    done
    if [ "$ec" -ne 0 ]; then
        error "Build FAILED (exit $ec)."
    fi
}
trap cleanup EXIT INT TERM

[ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash $0"

for cmd in wget mksquashfs xorriso cpio gzip chroot; do
    command -v "$cmd" >/dev/null 2>&1 || die "Missing: $cmd"
done

mkdir -p "$SRC" "$ROOTFS" "$ISO_STAGE" "$OUTPUT"

if [ "${1:-}" = "--repack-only" ]; then
    [ -x "${ROOTFS}/bin/busybox" ] || die "Existing rootfs not found; run a full build first."
    [ -d "${ROOTFS}/lib/modules" ] || die "Kernel modules not found in existing rootfs."
    [ -d "${ISO_STAGE}" ] || die "Existing ISO staging directory not found."
    info "Repacking existing rootfs without reinstalling Alpine packages."
else
# =====================================================================
info "===== PHASE 1: ROOT FILESYSTEM ====="
# =====================================================================

TARBALL="${SRC}/alpine-minirootfs-${ALPINE_MINOR}-${ARCH}.tar.gz"
if [ ! -f "$TARBALL" ]; then
    info "Downloading Alpine minirootfs..."
    wget -q --show-progress -O "$TARBALL" \
        "${MIRROR}/v${ALPINE_VERSION}/releases/${ARCH}/alpine-minirootfs-${ALPINE_MINOR}-${ARCH}.tar.gz"
fi

info "Extracting rootfs..."
rm -rf "${ROOTFS:?}/"*
tar -xzf "$TARBALL" -C "$ROOTFS"

cp /etc/resolv.conf "${ROOTFS}/etc/resolv.conf"

info "Mounting virtual filesystems..."
mkdir -p "${ROOTFS}"/{proc,sys,dev,dev/pts}
mount -t proc     proc     "${ROOTFS}/proc"
mount -t sysfs    sysfs    "${ROOTFS}/sys"
mount --bind      /dev     "${ROOTFS}/dev"
mount --bind      /dev/pts "${ROOTFS}/dev/pts"

cat <<EOF > "${ROOTFS}/etc/apk/repositories"
${MIRROR}/v${ALPINE_VERSION}/main
${MIRROR}/v${ALPINE_VERSION}/community
EOF

info "Installing packages (kernel + userland + security)..."
chroot "$ROOTFS" /bin/sh -c "
    apk update
    apk add --no-cache \
        linux-lts \
        alpine-baselayout busybox musl musl-utils \
        openrc eudev e2fsprogs util-linux \
        iptables iproute2 openssh sudo \
        bash grep sed findutils coreutils less nano \
        apparmor apparmor-utils \
        python3 \
        mkinitfs \
        xfce4 xfce4-skel xfce4-terminal xfce4-screenshooter mousepad \
        xorg-server xinit xf86-input-libinput xf86-video-vmware \
        mesa-dri-gallium mesa-gl \
        lightdm lightdm-openrc lightdm-gtk-greeter \
        dbus dbus-openrc elogind elogind-openrc polkit \
        alsa-utils pulseaudio pulseaudio-alsa pulseaudio-utils \
        pavucontrol xfce4-pulseaudio-plugin \
        v4l-utils guvcview py3-gobject3 evtest \
        networkmanager networkmanager-cli networkmanager-openrc network-manager-applet wpa_supplicant \
        firefox-esr \
        adw-gtk3 greybird-themes numix-themes numix-icon-theme \
        adwaita-icon-theme hicolor-icon-theme \
        ttf-dejavu font-noto-cjk
"

# Alpine 3.21 does not publish llama.cpp. Install its server from Alpine edge
# while keeping the installed system's normal repositories pinned to 3.21.
cat <<EOF > "${ROOTFS}/tmp/arxos-llama-repositories"
${MIRROR}/v${ALPINE_VERSION}/main
${MIRROR}/v${ALPINE_VERSION}/community
${MIRROR}/edge/main
${MIRROR}/edge/community
EOF
chroot "$ROOTFS" apk --repositories-file /tmp/arxos-llama-repositories update
chroot "$ROOTFS" apk --repositories-file /tmp/arxos-llama-repositories add --no-cache llama-server
rm -f "${ROOTFS}/tmp/arxos-llama-repositories"

info "Configuring system..."

echo "arxos" > "${ROOTFS}/etc/hostname"

cat <<EOF > "${ROOTFS}/etc/hosts"
127.0.0.1   localhost
::1         localhost ip6-localhost ip6-loopback
127.0.1.1   arxos.localdomain arxos
EOF

cat <<EOF > "${ROOTFS}/etc/fstab"
proc        /proc   proc     defaults          0 0
sysfs       /sys    sysfs    defaults          0 0
devtmpfs    /dev    devtmpfs defaults          0 0
tmpfs       /tmp    tmpfs    nosuid,noexec     0 0
tmpfs       /run    tmpfs    nosuid,nodev      0 0
EOF

# Sysctl hardening
mkdir -p "${ROOTFS}/etc/sysctl.d"
[ -f "${PROJ}/config/sysctl-hardening.conf" ] && \
    cp "${PROJ}/config/sysctl-hardening.conf" "${ROOTFS}/etc/sysctl.d/99-arxos.conf"

# AppArmor profiles
mkdir -p "${ROOTFS}/etc/apparmor.d"
if [ -d "${PROJ}/config/apparmor" ]; then
    cp -r "${PROJ}/config/apparmor/"* "${ROOTFS}/etc/apparmor.d/" 2>/dev/null || true
fi

# Users
chroot "$ROOTFS" /bin/sh -c "passwd -l root"
if ! chroot "$ROOTFS" id -u arxos >/dev/null 2>&1; then
    chroot "$ROOTFS" /bin/sh -c "adduser -D -s /bin/bash arxos"
    echo "arxos:arxos" | chroot "$ROOTFS" chpasswd
    echo "arxos ALL=(ALL) NOPASSWD: ALL" > "${ROOTFS}/etc/sudoers.d/arxos"
    chmod 0440 "${ROOTFS}/etc/sudoers.d/arxos"
fi

# Desktop users need access to ALSA, V4L2, evdev devices, and NetworkManager.
for group in audio video input plugdev netdev wheel; do
    if ! chroot "$ROOTFS" grep -q "^${group}:" /etc/group; then
        chroot "$ROOTFS" addgroup -S "$group"
    fi
    chroot "$ROOTFS" addgroup arxos "$group" 2>/dev/null || true
done

# Polkit rule: allow netdev/wheel users to manage NetworkManager
mkdir -p "${ROOTFS}/etc/polkit-1/rules.d"
cat <<'POLKIT_NM' > "${ROOTFS}/etc/polkit-1/rules.d/50-networkmanager.rules"
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.NetworkManager.") == 0 &&
        subject.isInGroup("netdev")) {
        return polkit.Result.YES;
    }
});
POLKIT_NM

# Also allow via localauthority for older polkit
mkdir -p "${ROOTFS}/etc/polkit-1/localauthority/50-local.d"
cat <<'POLKIT_LA' > "${ROOTFS}/etc/polkit-1/localauthority/50-local.d/50-networkmanager.pkla"
[Allow NetworkManager for netdev users]
Identity=unix-group:netdev
Action=org.freedesktop.NetworkManager.*
ResultAny=yes
ResultInactive=yes
ResultActive=yes
POLKIT_LA

# OpenRC services
chroot "$ROOTFS" /bin/sh -c "
    rc-update add devfs sysinit   2>/dev/null || true
    rc-update add dmesg sysinit   2>/dev/null || true
    rc-update del mdev sysinit    2>/dev/null || true
    rc-update add udev sysinit    2>/dev/null || true
    rc-update add udev-trigger sysinit 2>/dev/null || true
    rc-update add udev-settle sysinit  2>/dev/null || true
    rc-update add hwclock boot    2>/dev/null || true
    rc-update add modules boot    2>/dev/null || true
    rc-update add sysctl boot     2>/dev/null || true
    rc-update add hostname boot   2>/dev/null || true
    rc-update add bootmisc boot   2>/dev/null || true
    rc-update del networking default 2>/dev/null || true
    rc-update add networkmanager default 2>/dev/null || true
    rc-update add local default   2>/dev/null || true
"

# Load VirtualBox and common desktop input, camera, and audio drivers before
# seating the Xfce session. The same modules support USB devices on bare metal.
mkdir -p "${ROOTFS}/etc/modules-load.d"
printf 'e1000\nvmwgfx\nvboxvideo\nehci_pci\nohci_pci\nxhci_pci\nusbhid\nhid_generic\nevdev\npsmouse\nsnd_hda_intel\nuvcvideo\n' > "${ROOTFS}/etc/modules-load.d/arxos.conf"

# Preserve sudo's required ownership and setuid mode in the SquashFS image.
chown root:root "${ROOTFS}/usr/bin/sudo" "${ROOTFS}/etc/sudo.conf"
chmod 4755 "${ROOTFS}/usr/bin/sudo"
chmod 0644 "${ROOTFS}/etc/sudo.conf"

# Keep a normal text login available as a fallback to the graphical desktop.
sed -i 's|^tty1::.*|tty1::respawn:/sbin/getty 38400 tty1|' "${ROOTFS}/etc/inittab" 2>/dev/null || true

# Networking: NetworkManager provides the desktop Wi-Fi menu and manages
# VirtualBox's NAT Ethernet adapter when no wireless card is passed through.
mkdir -p "${ROOTFS}/etc/network" "${ROOTFS}/etc/NetworkManager" \
    "${ROOTFS}/etc/NetworkManager/system-connections" "${ROOTFS}/usr/share/arxos/network"
cat <<EOF > "${ROOTFS}/etc/network/interfaces"
auto lo
iface lo inet loopback
EOF

cat <<'NM_CONFIG' > "${ROOTFS}/etc/NetworkManager/NetworkManager.conf"
[main]
plugins=keyfile
dhcp=internal

[device]
wifi.scan-rand-mac-address=no
NM_CONFIG

cat <<'NM_CONNECTION' > "${ROOTFS}/usr/share/arxos/network/arxos-wired.nmconnection"
[connection]
id=ArxOS Wired
type=ethernet
autoconnect=true
autoconnect-priority=100

[ethernet]

[ipv4]
method=auto
dns=8.8.8.8;8.8.4.4;1.1.1.1;

[ipv6]
method=auto
NM_CONNECTION
chmod 0600 "${ROOTFS}/usr/share/arxos/network/arxos-wired.nmconnection"

# Security components
mkdir -p "${ROOTFS}/opt/arxos/security"
[ -f "${PROJ}/security/ebpf_monitor.c" ] && cp "${PROJ}/security/ebpf_monitor.c" "${ROOTFS}/opt/arxos/security/"

# MOTD
cat <<'MOTD' > "${ROOTFS}/etc/motd"

     _                ___  ____
    / \   _ __ __  __/ _ \/ ___|
   / _ \ | '__|\\ \/ / | | \___ \\
  / ___ \| |    >  <| |_| |___) |
 /_/   \_\_|   /_/\_\___/|____/

  ArxOS v0.1.0 — Hardened Linux Distribution
  Built by Abhinav Kumar
  Login: arxos / arxos  |  Type 'ai --help' for AI assistant

MOTD

# /etc/issue — pre-login console banner
cat <<'ISSUE' > "${ROOTFS}/etc/issue"

     _                ___  ____
    / \   _ __ __  __/ _ \/ ___|
   / _ \ | '__|\\ \/ / | | \___ \\
  / ___ \| |    >  <| |_| |___) |
 /_/   \_\_|   /_/\_\___/|____/

  ArxOS v0.1.0 — Built by Abhinav Kumar
  \n \l

ISSUE

# /etc/os-release — system identity
cat <<'OSREL' > "${ROOTFS}/etc/os-release"
NAME="ArxOS"
VERSION="0.1.0"
ID=arxos
ID_LIKE=alpine
VERSION_ID=0.1.0
PRETTY_NAME="ArxOS v0.1.0 — Built by Abhinav Kumar"
HOME_URL="https://github.com/hashtagger01/arxos"
BUG_REPORT_URL="https://github.com/hashtagger01/arxos/issues"
OSREL

# Install custom ArxOS wallpapers
WALLPAPER_DIR="${ROOTFS}/usr/share/backgrounds/arxos"
mkdir -p "$WALLPAPER_DIR"
if [ -d "${PROJ}/assets/wallpapers" ] && [ "$(ls -A "${PROJ}/assets/wallpapers" 2>/dev/null)" ]; then
    cp "${PROJ}"/assets/wallpapers/*.png "$WALLPAPER_DIR/" 2>/dev/null || true
    cp "${PROJ}"/assets/wallpapers/*.jpg "$WALLPAPER_DIR/" 2>/dev/null || true
    info "Installed $(ls "$WALLPAPER_DIR" | wc -l) ArxOS wallpapers"
else
    warn "No wallpapers found in assets/wallpapers/ — generating placeholders"
    # Generate a dark gradient placeholder wallpaper using Python
    chroot "$ROOTFS" python3 -c "
import struct, zlib
W,H=1920,1080
raw=b''
for y in range(H):
    raw+=b'\x00'
    for x in range(W):
        r=int(15+25*(y/H));g=int(20+35*(y/H));b_=int(40+60*(y/H))
        raw+=struct.pack('BBB',r,g,b_)
def chunk(t,d):return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
hdr=b'\x89PNG\r\n\x1a\n'
ihdr=chunk(b'IHDR',struct.pack('>IIBBBBB',W,H,8,2,0,0,0))
idat=chunk(b'IDAT',zlib.compress(raw,9))
iend=chunk(b'IEND',b'')
open('/usr/share/backgrounds/arxos/arxos-default.png','wb').write(hdr+ihdr+idat+iend)
" 2>/dev/null || warn "Could not generate placeholder wallpaper"
fi

# Set Firefox as default web browser for XFCE
mkdir -p "${ROOTFS}/etc/skel/.config/xfce4"
cat <<'XFCE_HELPERS' > "${ROOTFS}/etc/skel/.config/xfce4/helpers.rc"
WebBrowser=firefox-esr
TerminalEmulator=xfce4-terminal
FileManager=thunar
MailReader=
XFCE_HELPERS

# Firefox .desktop file for the preferred applications dialog
mkdir -p "${ROOTFS}/usr/share/applications"
if [ ! -f "${ROOTFS}/usr/share/applications/firefox-esr.desktop" ]; then
    cat <<'FIREFOX_DESKTOP' > "${ROOTFS}/usr/share/applications/firefox-esr.desktop"
[Desktop Entry]
Version=1.0
Type=Application
Name=Firefox ESR
GenericName=Web Browser
Comment=Browse the World Wide Web
Exec=firefox-esr %u
Icon=firefox-esr
Terminal=false
Categories=Network;WebBrowser;
MimeType=text/html;text/xml;application/xhtml+xml;x-scheme-handler/http;x-scheme-handler/https;
StartupNotify=true
FIREFOX_DESKTOP
fi

# Set XFCE default theme, icons, and wallpaper
mkdir -p "${ROOTFS}/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml"

# GTK theme + icon theme
cat <<'XSETTINGS' > "${ROOTFS}/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml"
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="ThemeName" type="string" value="Greybird-dark"/>
    <property name="IconThemeName" type="string" value="Adwaita"/>
    <property name="CursorThemeName" type="string" value="Adwaita"/>
  </property>
  <property name="Gtk" type="empty">
    <property name="FontName" type="string" value="DejaVu Sans 10"/>
    <property name="MonospaceFontName" type="string" value="DejaVu Sans Mono 10"/>
  </property>
</channel>
XSETTINGS

# Window manager theme
cat <<'XFWM_SETTINGS' > "${ROOTFS}/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml"
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="theme" type="string" value="Greybird-dark"/>
    <property name="title_font" type="string" value="DejaVu Sans Bold 9"/>
  </property>
</channel>
XFWM_SETTINGS

# Desktop wallpaper — pick the first available ArxOS wallpaper
DEFAULT_WP="/usr/share/backgrounds/arxos/arxos-midnight.png"
if [ ! -f "${ROOTFS}${DEFAULT_WP}" ]; then
    # Fall back to whatever first wallpaper exists
    DEFAULT_WP=$(find "${ROOTFS}/usr/share/backgrounds/arxos/" -maxdepth 1 -name "*.png" -o -name "*.jpg" 2>/dev/null | head -1 | sed "s|^${ROOTFS}||")
    [ -z "$DEFAULT_WP" ] && DEFAULT_WP="/usr/share/backgrounds/xfce/xfce-shapes.svg"
fi

cat <<DESKTOP_SETTINGS > "${ROOTFS}/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml"
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-desktop" version="1.0">
  <property name="backdrop" type="empty">
    <property name="screen0" type="empty">
      <property name="monitorVirtual1" type="empty">
        <property name="workspace0" type="empty">
          <property name="last-image" type="string" value="${DEFAULT_WP}"/>
          <property name="image-style" type="int" value="5"/>
        </property>
      </property>
      <property name="monitorVirtual-1" type="empty">
        <property name="workspace0" type="empty">
          <property name="last-image" type="string" value="${DEFAULT_WP}"/>
          <property name="image-style" type="int" value="5"/>
        </property>
      </property>
    </property>
  </property>
</channel>
DESKTOP_SETTINGS

# Add /etc/lsb-release for system info dialogs
cat <<'LSB' > "${ROOTFS}/etc/lsb-release"
DISTRIB_ID=ArxOS
DISTRIB_RELEASE=0.1.0
DISTRIB_CODENAME=genesis
DISTRIB_DESCRIPTION="ArxOS v0.1.0 — Built by Abhinav Kumar"
LSB

# Cleanup
rm -rf "${ROOTFS}/var/cache/apk/"*

info "Rootfs size: $(du -sh "$ROOTFS" | cut -f1)"

# Unmount before squashfs
for mp in dev/pts dev sys proc; do
    if mountpoint -q "${ROOTFS}/${mp}" 2>/dev/null; then
        umount -l "${ROOTFS}/${mp}" 2>/dev/null || true
    fi
done
sleep 1
fi

# Refresh device groups and live hardware setup in both full and repack-only
# builds. This also lets the fast repack path carry fixes into the next ISO.
for group in audio video input plugdev netdev wheel; do
    if ! chroot "$ROOTFS" grep -q "^${group}:" /etc/group; then
        chroot "$ROOTFS" addgroup -S "$group"
    fi
    chroot "$ROOTFS" addgroup arxos "$group" 2>/dev/null || true
done

# Polkit rule: allow netdev/wheel users to manage NetworkManager
mkdir -p "${ROOTFS}/etc/polkit-1/rules.d"
cat <<'POLKIT_NM' > "${ROOTFS}/etc/polkit-1/rules.d/50-networkmanager.rules"
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.NetworkManager.") == 0 &&
        subject.isInGroup("netdev")) {
        return polkit.Result.YES;
    }
});
POLKIT_NM

# Also allow via localauthority for older polkit
mkdir -p "${ROOTFS}/etc/polkit-1/localauthority/50-local.d"
cat <<'POLKIT_LA' > "${ROOTFS}/etc/polkit-1/localauthority/50-local.d/50-networkmanager.pkla"
[Allow NetworkManager for netdev users]
Identity=unix-group:netdev
Action=org.freedesktop.NetworkManager.*
ResultAny=yes
ResultInactive=yes
ResultActive=yes
POLKIT_LA
mkdir -p "${ROOTFS}/etc/modules-load.d"
printf 'e1000\nvmwgfx\nvboxvideo\nehci_pci\nohci_pci\nxhci_pci\nusbhid\nhid_generic\nevdev\npsmouse\nsnd_hda_intel\nuvcvideo\n' \
    > "${ROOTFS}/etc/modules-load.d/arxos.conf"

mkdir -p "${ROOTFS}/etc/network" "${ROOTFS}/etc/NetworkManager" \
    "${ROOTFS}/etc/NetworkManager/system-connections" "${ROOTFS}/usr/share/arxos/network" \
    "${ROOTFS}/var/lib/NetworkManager"
cat <<'NETWORK_INTERFACES' > "${ROOTFS}/etc/network/interfaces"
auto lo
iface lo inet loopback
NETWORK_INTERFACES
cat <<'NM_CONFIG' > "${ROOTFS}/etc/NetworkManager/NetworkManager.conf"
[main]
plugins=keyfile
dhcp=internal

[device]
wifi.scan-rand-mac-address=no
NM_CONFIG
cat <<'NM_CONNECTION' > "${ROOTFS}/usr/share/arxos/network/arxos-wired.nmconnection"
[connection]
id=ArxOS Wired
type=ethernet
autoconnect=true
autoconnect-priority=100

[ethernet]

[ipv4]
method=auto
dns=8.8.8.8;8.8.4.4;1.1.1.1;

[ipv6]
method=auto
NM_CONNECTION
chmod 0600 "${ROOTFS}/usr/share/arxos/network/arxos-wired.nmconnection"

# Ship one small, locally runnable instruction model so the AI desktop entry
# produces real inference responses without an API key or Internet service.
MODEL_NAME="qwen2.5-0.5b-instruct-q4_0.gguf"
MODEL_REVISION="9217f5db79a29953eb74d5343926648285ec7e67"
MODEL_SHA256="7671c0c304e6ce5a7fc577bcb12aba01e2c155cc2efd29b2213c95b18edaf6ed"
MODEL_SOURCE="${SRC}/${MODEL_NAME}"
MODEL_URL="https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/${MODEL_REVISION}/${MODEL_NAME}?download=true"
if [ ! -s "$MODEL_SOURCE" ]; then
    info "Downloading the local Qwen 0.5B model..."
    wget -c --show-progress -O "${MODEL_SOURCE}.part" "$MODEL_URL"
    printf '%s  %s\n' "$MODEL_SHA256" "${MODEL_SOURCE}.part" | sha256sum -c - || die "Qwen model checksum mismatch."
    mv -f "${MODEL_SOURCE}.part" "$MODEL_SOURCE"
fi
printf '%s  %s\n' "$MODEL_SHA256" "$MODEL_SOURCE" | sha256sum -c - || die "Qwen model checksum mismatch."
MODEL_LICENSE_SOURCE="${SRC}/qwen2.5-0.5b-instruct-LICENSE"
if [ ! -s "$MODEL_LICENSE_SOURCE" ]; then
    wget -q -O "$MODEL_LICENSE_SOURCE" \
        "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/${MODEL_REVISION}/LICENSE"
fi
mkdir -p "${ROOTFS}/opt/arxos/models"
install -m 0644 "$MODEL_SOURCE" "${ROOTFS}/opt/arxos/models/${MODEL_NAME}"
mkdir -p "${ROOTFS}/usr/share/licenses/arxos-qwen"
install -m 0644 "$MODEL_LICENSE_SOURCE" "${ROOTFS}/usr/share/licenses/arxos-qwen/LICENSE"

# Refresh AI files in full and repack-only builds.
mkdir -p "${ROOTFS}/opt/arxos/ai" "${ROOTFS}/usr/local/bin"
[ -f "${PROJ}/ai/ai_daemon.py" ] && cp "${PROJ}/ai/ai_daemon.py" "${ROOTFS}/opt/arxos/ai/"
[ -f "${PROJ}/ai/cli_assistant.sh" ] && cp "${PROJ}/ai/cli_assistant.sh" "${ROOTFS}/usr/local/bin/ai" && chmod +x "${ROOTFS}/usr/local/bin/ai"
[ -f "${PROJ}/ai/ai_gui.py" ] && install -m 0755 "${PROJ}/ai/ai_gui.py" "${ROOTFS}/usr/local/bin/arxos-ai-gui"

# Keep DHCP DNS updates writable on the read-only SquashFS live root.
mkdir -p "${ROOTFS}/etc/udhcpc" "${ROOTFS}/run"
printf 'RESOLV_CONF="/run/resolv.conf"\n' > "${ROOTFS}/etc/udhcpc/udhcpc.conf"
printf 'nameserver 8.8.8.8\n' > "${ROOTFS}/run/resolv.conf"
rm -f "${ROOTFS}/etc/resolv.conf"
ln -s /run/resolv.conf "${ROOTFS}/etc/resolv.conf"

# VirtualBox NAT can advertise a host DNS address that is unreachable from the
# guest. Use VirtualBox's DNS proxy only when DMI and the NAT gateway identify
# that environment; leave DHCP DNS untouched on other systems.
mkdir -p "${ROOTFS}/etc/udhcpc/post-bound" "${ROOTFS}/etc/udhcpc/post-renew"
cat <<'DNS_HOOK' > "${ROOTFS}/etc/udhcpc/arxos-vbox-dns"
#!/bin/sh

[ -r /sys/class/dmi/id/product_name ] || exit 0
grep -qi 'VirtualBox' /sys/class/dmi/id/product_name || exit 0
case " $router " in
    *" 10.0.2.2 "*) ;;
    *) exit 0 ;;
esac

resolv_conf=/run/resolv.conf
[ -f "$resolv_conf" ] || exit 0
tmp_conf="${resolv_conf}.arxos"
grep -v '^nameserver ' "$resolv_conf" > "$tmp_conf"
printf 'nameserver 10.0.2.3\n' >> "$tmp_conf"
chmod 0644 "$tmp_conf"
mv -f "$tmp_conf" "$resolv_conf"
DNS_HOOK
chmod 0755 "${ROOTFS}/etc/udhcpc/arxos-vbox-dns"
ln -sf ../arxos-vbox-dns "${ROOTFS}/etc/udhcpc/post-bound/10-arxos-vbox-dns"
ln -sf ../arxos-vbox-dns "${ROOTFS}/etc/udhcpc/post-renew/10-arxos-vbox-dns"

# Prepare writable state for Xfce, D-Bus, and LightDM on the live SquashFS root.
mkdir -p "${ROOTFS}/etc/lightdm" "${ROOTFS}/etc/init.d" \
    "${ROOTFS}/etc/skel/Desktop" "${ROOTFS}/usr/share/applications" \
    "${ROOTFS}/usr/local/bin" "${ROOTFS}/var/lib/dbus"
cat <<'LIGHTDM' > "${ROOTFS}/etc/lightdm/lightdm.conf"
[LightDM]
run-directory=/run/lightdm
log-directory=/run/lightdm/log
cache-directory=/run/lightdm/cache

[Seat:*]
greeter-session=lightdm-gtk-greeter
user-session=xfce
autologin-user=arxos
autologin-user-timeout=0
LIGHTDM

rm -f "${ROOTFS}/etc/machine-id" "${ROOTFS}/var/lib/dbus/machine-id"
ln -s /run/machine-id "${ROOTFS}/etc/machine-id"
ln -s /etc/machine-id "${ROOTFS}/var/lib/dbus/machine-id"
rm -rf "${ROOTFS}/var/lib/lightdm"
ln -s /run/lightdm/home "${ROOTFS}/var/lib/lightdm"
rm -rf "${ROOTFS}/var/lib/lightdm-data"
ln -s /run/lightdm-data "${ROOTFS}/var/lib/lightdm-data"

cat <<'LIVE_STATE' > "${ROOTFS}/etc/init.d/arxos-live-state"
#!/sbin/openrc-run

description="Prepare writable runtime state for the ArxOS live desktop"

depend() {
    need modules
    before dbus elogind lightdm networkmanager arxos-llm
}

start() {
    ebegin "Preparing writable live desktop state"

    if ! mountpoint -q /tmp; then
        mount -t tmpfs -o mode=1777,nosuid,nodev,size=256m tmpfs /tmp || {
            eend 1
            return 1
        }
    fi
    chmod 1777 /tmp

    if ! mountpoint -q /home; then
        mount -t tmpfs -o mode=0755,nosuid,nodev,size=512m tmpfs /home || {
            eend 1
            return 1
        }
    fi

    if ! mountpoint -q /var/log; then
        mount -t tmpfs -o mode=0755,nosuid,nodev,size=64m tmpfs /var/log || {
            eend 1
            return 1
        }
    fi

    if ! mountpoint -q /var/lib/NetworkManager; then
        mount -t tmpfs -o mode=0755,nosuid,nodev,size=16m tmpfs /var/lib/NetworkManager || {
            eend 1
            return 1
        }
    fi

    if ! mountpoint -q /etc/NetworkManager/system-connections; then
        mount -t tmpfs -o mode=0700,nosuid,nodev,size=4m tmpfs /etc/NetworkManager/system-connections || {
            eend 1
            return 1
        }
    fi
    cp /usr/share/arxos/network/arxos-wired.nmconnection \
        /etc/NetworkManager/system-connections/arxos-wired.nmconnection
    chmod 0600 /etc/NetworkManager/system-connections/arxos-wired.nmconnection

    mkdir -p /home/arxos /run/lightdm/log /run/lightdm/cache /run/lightdm/home \
        /run/lightdm-data \
        /var/log/lightdm /var/log/arxos
    cp -a /etc/skel/. /home/arxos/
    chown -R arxos:arxos /home/arxos
    chown -R lightdm:lightdm /run/lightdm/cache /run/lightdm/home /run/lightdm-data

    # Replay udev after loading desktop and USB drivers so logind sees the
    # keyboard, tablet, camera, sound card, and DRM device before LightDM starts.
    udevadm trigger || {
        eerror "Could not replay udev events for the live desktop"
        eend 1
        return 1
    }
    udevadm settle --timeout=20 || {
        eerror "Timed out waiting for desktop devices"
        eend 1
        return 1
    }
    chmod 0666 /dev/ptmx /dev/pts/ptmx /dev/null /dev/zero /dev/full \
        /dev/random /dev/urandom 2>/dev/null || true

    dbus-uuidgen --ensure=/run/machine-id || {
        eend 1
        return 1
    }

    eend 0
}
LIVE_STATE
chmod 0755 "${ROOTFS}/etc/init.d/arxos-live-state"

cat <<'AI_CHAT' > "${ROOTFS}/usr/local/bin/arxos-ai-chat"
#!/bin/sh

printf 'ArxOS AI Assistant — type /quit to close.\n'
while :; do
    printf '\nYou> '
    IFS= read -r prompt || exit 0
    case "$prompt" in
        /quit|/exit) exit 0 ;;
        '') continue ;;
    esac
    ai "$prompt"
done
AI_CHAT
chmod 0755 "${ROOTFS}/usr/local/bin/arxos-ai-chat"

cat <<'AI_DESKTOP' > "${ROOTFS}/etc/skel/Desktop/ArxOS AI Assistant.desktop"
[Desktop Entry]
Version=1.0
Type=Application
Name=ArxOS AI Assistant
Comment=Chat with the local ArxOS AI model
Exec=/usr/local/bin/arxos-ai-gui
Icon=help-browser
Terminal=false
Categories=Utility;
StartupNotify=true
AI_DESKTOP
chmod 0755 "${ROOTFS}/etc/skel/Desktop/ArxOS AI Assistant.desktop"

cat <<'CAMERA_DESKTOP' > "${ROOTFS}/etc/skel/Desktop/Camera.desktop"
[Desktop Entry]
Version=1.0
Type=Application
Name=Camera
Comment=View and capture from a connected camera
Exec=guvcview
Icon=camera-photo
Terminal=false
Categories=AudioVideo;Video;
StartupNotify=true
CAMERA_DESKTOP
chmod 0755 "${ROOTFS}/etc/skel/Desktop/Camera.desktop"

cat <<'SOUND_DESKTOP' > "${ROOTFS}/etc/skel/Desktop/Volume Control.desktop"
[Desktop Entry]
Version=1.0
Type=Application
Name=Volume Control
Comment=Choose audio output and microphone levels
Exec=pavucontrol
Icon=multimedia-volume-control
Terminal=false
Categories=AudioVideo;Audio;
StartupNotify=true
SOUND_DESKTOP
chmod 0755 "${ROOTFS}/etc/skel/Desktop/Volume Control.desktop"

# Install About ArxOS application
if [ -f "${PROJ}/ai/about_arxos.py" ]; then
    install -m 0755 "${PROJ}/ai/about_arxos.py" "${ROOTFS}/usr/local/bin/about-arxos"
    info "Installed About ArxOS application"
fi

cat <<'ABOUT_DESKTOP' > "${ROOTFS}/usr/share/applications/about-arxos.desktop"
[Desktop Entry]
Version=1.0
Type=Application
Name=About ArxOS
Comment=Information about ArxOS, its developer, and development timeline
Exec=/usr/local/bin/about-arxos
Icon=help-about
Terminal=false
Categories=System;
StartupNotify=true
ABOUT_DESKTOP

# Also put it on the desktop
cp "${ROOTFS}/usr/share/applications/about-arxos.desktop" \
    "${ROOTFS}/etc/skel/Desktop/About ArxOS.desktop"
chmod 0755 "${ROOTFS}/etc/skel/Desktop/About ArxOS.desktop"

chroot "$ROOTFS" /bin/sh -c '
    rc-update del mdev sysinit 2>/dev/null || true
    rc-update add udev sysinit 2>/dev/null || true
    rc-update add udev-trigger sysinit 2>/dev/null || true
    rc-update add udev-settle sysinit 2>/dev/null || true
    rc-update add arxos-live-state boot 2>/dev/null || true
    rc-update add dbus default 2>/dev/null || true
    rc-update add elogind default 2>/dev/null || true
    rc-update del networking default 2>/dev/null || true
    rc-update add networkmanager default 2>/dev/null || true
    rc-update add lightdm default 2>/dev/null || true
'

# Start the local model before the daemon that exposes it to the desktop.
mkdir -p "${ROOTFS}/etc/arxos" "${ROOTFS}/etc/init.d" "${ROOTFS}/etc/runlevels/default"
cat <<'AI_CONFIG' > "${ROOTFS}/etc/arxos/ai-daemon.conf"
[daemon]
backend = llamacpp
socket_path = /run/arxos/ai-daemon.sock
pid_file = /run/arxos/ai-daemon.pid
log_file = /var/log/arxos/ai-daemon.log
max_connections = 4
nice_level = 0
oom_score_adj = 0

[ollama]
host = 127.0.0.1
port = 11434
model = llama2
timeout = 180

[llamacpp]
host = 127.0.0.1
port = 8080
timeout = 180
AI_CONFIG

cat <<'LLM_SERVICE' > "${ROOTFS}/etc/init.d/arxos-llm"
#!/sbin/openrc-run

description="Local Qwen language model"
command="/usr/bin/llama-server"
command_args="--model /opt/arxos/models/qwen2.5-0.5b-instruct-q4_0.gguf --host 127.0.0.1 --port 8080 --ctx-size 2048 --threads 2 --threads-batch 2 --parallel 1"
command_background="yes"
pidfile="/run/arxos/llama-server.pid"
output_log="/var/log/arxos/llama-server.log"
error_log="/var/log/arxos/llama-server.log"

depend() {
    need arxos-live-state
    after dbus
}

start_pre() {
    checkpath --directory --mode 0755 /run/arxos /var/log/arxos
    [ -r /opt/arxos/models/qwen2.5-0.5b-instruct-q4_0.gguf ] || {
        eerror "The local Qwen model file is missing"
        return 1
    }
}
LLM_SERVICE
chmod 0755 "${ROOTFS}/etc/init.d/arxos-llm"
ln -sf /etc/init.d/arxos-llm "${ROOTFS}/etc/runlevels/default/arxos-llm"

# Start the AI daemon during normal boot. The service and runlevel are also
# installed here so --repack-only images receive the same integration.
mkdir -p "${ROOTFS}/etc/init.d" "${ROOTFS}/etc/runlevels/default"
cat <<'SERVICE' > "${ROOTFS}/etc/init.d/arxos-ai"
#!/sbin/openrc-run

description="ArxOS AI daemon"
command="/usr/bin/python3"
command_args="/opt/arxos/ai/ai_daemon.py --foreground"
command_background="yes"
pidfile="/run/arxos/ai-daemon.pid"

depend() {
    need networkmanager arxos-llm
}

start_pre() {
    checkpath --directory --mode 0755 /run/arxos
}
SERVICE
chmod 0755 "${ROOTFS}/etc/init.d/arxos-ai"
ln -sf /etc/init.d/arxos-ai "${ROOTFS}/etc/runlevels/default/arxos-ai"

# =====================================================================
info "===== PHASE 2: BOOT COMPONENTS ====="
# =====================================================================

rm -rf "${ISO_STAGE:?}/"*
mkdir -p "${ISO_STAGE}/boot/grub" "${ISO_STAGE}/isolinux" "${ISO_STAGE}/live"

VMLINUZ=$(find "${ROOTFS}/boot" -maxdepth 1 -name "vmlinuz-*" | sort -V | tail -n 1)
if [ -z "$VMLINUZ" ]; then
    die "No kernel found in rootfs! ls ${ROOTFS}/boot: $(ls "${ROOTFS}/boot/")"
fi

info "Kernel: $(basename "$VMLINUZ")"
cp "$VMLINUZ" "${ISO_STAGE}/boot/vmlinuz"

# Build initramfs
info "Building initramfs..."
INITDIR="${ROOTFS}/tmp/initramfs_build"
rm -rf "$INITDIR"
mkdir -p "$INITDIR"/{bin,sbin,etc,proc,sys,dev,newroot,run/media/cdrom,lib/modules}

cp "${ROOTFS}/bin/busybox" "${INITDIR}/bin/" 2>/dev/null || die "busybox not found"

# Copy musl dynamic linker — Alpine's busybox is dynamically linked
mkdir -p "${INITDIR}/lib"
cp "${ROOTFS}"/lib/ld-musl-*.so.1 "${INITDIR}/lib/" 2>/dev/null || true
# Also link libc.musl (some systems reference this name)
for f in "${INITDIR}"/lib/ld-musl-*.so.1; do
    if [ -f "$f" ]; then
        ln -sf "$(basename "$f")" "${INITDIR}/lib/libc.musl-x86_64.so.1" 2>/dev/null || true
    fi
done
info "Initramfs libs: $(find "${INITDIR}/lib/" -mindepth 1 -maxdepth 1 -type f -exec basename {} \; 2>/dev/null | tr '\n' ' ')"

# Copy essential kernel modules for mounting squashfs from CD-ROM
KVER=""
for module_dir in "${ROOTFS}/lib/modules/"*; do
    [ -d "$module_dir" ] || continue
    KVER="${module_dir##*/}"
    break
done
if [ -n "$KVER" ] && [ -d "${ROOTFS}/lib/modules/${KVER}" ]; then
    info "Including kernel modules for ${KVER}..."
    mkdir -p "${INITDIR}/lib/modules/${KVER}"
    for mod in ata_piix ahci libahci libata scsi_common scsi_mod sd_mod sr_mod cdrom loop squashfs isofs overlay; do
        find "${ROOTFS}/lib/modules/${KVER}" -name "${mod}.ko*" -exec cp {} "${INITDIR}/lib/modules/${KVER}/" \; 2>/dev/null
    done
    # The kernel has CONFIG_MODULE_DECOMPRESS disabled, so unpack gzip-compressed modules.
    for modfile in "${INITDIR}/lib/modules/${KVER}/"*.ko.gz; do
        [ -f "$modfile" ] || continue
        gzip -d "$modfile"
    done
    # Generate modules.dep in the initramfs tree so modprobe can resolve dependencies.
    INITDIR_REL="${INITDIR#"${ROOTFS}/"}"
    chroot "${ROOTFS}" depmod -b "/${INITDIR_REL}" "${KVER}" 2>/dev/null || true
fi

# Write init script — use printf to guarantee LF line endings (no CRLF)
# These variables must remain literal until the initramfs runs.
# shellcheck disable=SC2016
printf '#!/bin/busybox sh\n\
/bin/busybox --install -s /bin\n\
/bin/busybox --install -s /sbin\n\
mount -t proc     proc     /proc\n\
mount -t sysfs    sysfs    /sys\n\
mount -t devtmpfs devtmpfs /dev\n\
mdev -s\n\
echo ""\n\
echo "  ArxOS initramfs — locating live filesystem..."\n\
\n\
# Load required modules\n\
for mod in scsi_common scsi_mod libata libahci ahci ata_piix sd_mod cdrom sr_mod loop squashfs isofs; do\n\
    insmod /lib/modules/*/${mod}.ko 2>/dev/null || modprobe "$mod" 2>/dev/null || true\n\
done\n\
mdev -s\n\
sleep 2\n\
\n\
# Scan for the ISO medium\n\
FOUND=0\n\
for dev in /dev/sr0 /dev/sr1 /dev/sda /dev/sdb /dev/sdc /dev/vda /dev/hda /dev/loop0; do\n\
    [ -b "$dev" ] || continue\n\
    mount -r "$dev" /run/media/cdrom 2>/dev/null || continue\n\
    if [ -f /run/media/cdrom/live/filesystem.squashfs ]; then\n\
        FOUND=1\n\
        break\n\
    fi\n\
    umount /run/media/cdrom 2>/dev/null\n\
done\n\
\n\
if [ "$FOUND" -ne 1 ]; then\n\
    echo "FATAL: Cannot find filesystem.squashfs"\n\
    echo "Available block devices:"\n\
    ls -la /dev/sr* /dev/sd* /dev/vd* /dev/hd* 2>/dev/null || echo "  (none)"\n\
    echo "Dropping to emergency shell..."\n\
    exec /bin/sh\n\
fi\n\
\n\
# Mount squashfs as read-only lower layer\n\
mkdir -p /lower /upper /work /newroot\n\
mount -t squashfs -o loop /run/media/cdrom/live/filesystem.squashfs /lower\n\
\n\
# Create writable overlay (tmpfs upper + squashfs lower = writable root)\n\
mount -t tmpfs tmpfs /upper\n\
mkdir -p /upper/rw /upper/work\n\
mount -t overlay overlay -o lowerdir=/lower,upperdir=/upper/rw,workdir=/upper/work /newroot\n\
\n\
# Bind-mount the CD-ROM media into the new root so squashfs stays accessible\n\
mkdir -p /newroot/run/media/cdrom\n\
mount --move /run/media/cdrom /newroot/run/media/cdrom 2>/dev/null || true\n\
mkdir -p /newroot/lower\n\
mount --move /lower /newroot/lower 2>/dev/null || true\n\
\n\
mount --move /sys  /newroot/sys\n\
mount --move /proc /newroot/proc\n\
mount --move /dev  /newroot/dev\n\
exec switch_root /newroot /sbin/init\n' > "${INITDIR}/init"

chmod +x "${INITDIR}/init"

# Verify no CRLF contamination
sed -i 's/\r$//' "${INITDIR}/init"

(cd "$INITDIR" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9 > "${ISO_STAGE}/boot/initramfs.img")
info "Initramfs: $(du -sh "${ISO_STAGE}/boot/initramfs.img" | cut -f1)"
rm -rf "$INITDIR"

# =====================================================================
info "===== PHASE 3: SQUASHFS + ISO ====="
# =====================================================================

info "Creating squashfs..."
mksquashfs "$ROOTFS" "${ISO_STAGE}/live/filesystem.squashfs" \
    -comp xz -Xbcj x86 -e boot -noappend -quiet
info "SquashFS: $(du -sh "${ISO_STAGE}/live/filesystem.squashfs" | cut -f1)"

# GRUB (EFI)
cat <<EOF > "${ISO_STAGE}/boot/grub/grub.cfg"
set default=0
set timeout=5
insmod all_video

menuentry "ArxOS Live (x86_64)" {
    linux /boot/vmlinuz init=/init net.ifnames=0 quiet
    initrd /boot/initramfs.img
}
menuentry "ArxOS Live (verbose)" {
    linux /boot/vmlinuz init=/init net.ifnames=0
    initrd /boot/initramfs.img
}
EOF

# ISOLINUX (BIOS)
cat <<EOF > "${ISO_STAGE}/isolinux/isolinux.cfg"
DEFAULT arxos
PROMPT 0
TIMEOUT 50

LABEL arxos
  MENU LABEL ArxOS Live (x86_64)
  KERNEL /boot/vmlinuz
  APPEND initrd=/boot/initramfs.img init=/init net.ifnames=0 quiet

LABEL verbose
  MENU LABEL ArxOS Live (verbose)
  KERNEL /boot/vmlinuz
  APPEND initrd=/boot/initramfs.img init=/init net.ifnames=0
EOF

# Syslinux binaries
SYSLINUX_DIR="/usr/share/syslinux"
cp "${SYSLINUX_DIR}/isolinux.bin"  "${ISO_STAGE}/isolinux/" 2>/dev/null || warn "isolinux.bin missing"
cp "${SYSLINUX_DIR}/ldlinux.c32"   "${ISO_STAGE}/isolinux/" 2>/dev/null || true
cp "${SYSLINUX_DIR}/vesamenu.c32"  "${ISO_STAGE}/isolinux/" 2>/dev/null || true
cp "${SYSLINUX_DIR}/libcom32.c32"  "${ISO_STAGE}/isolinux/" 2>/dev/null || true
cp "${SYSLINUX_DIR}/libutil.c32"   "${ISO_STAGE}/isolinux/" 2>/dev/null || true
cp "${SYSLINUX_DIR}/isohdpfx.bin"  "${ISO_STAGE}/isolinux/" 2>/dev/null || true

ISOHDPFX="${SYSLINUX_DIR}/isohdpfx.bin"
[ ! -f "$ISOHDPFX" ] && ISOHDPFX="${ISO_STAGE}/isolinux/isolinux.bin"

# Generate ISO
info "Generating ISO with xorriso..."
ISO_OUT="${OUTPUT}/${ISO_NAME}"

xorriso -as mkisofs \
    -iso-level 3 \
    -full-iso9660-filenames \
    -volid "ARXOS_LIVE" \
    -o "$ISO_OUT" \
    -isohybrid-mbr "$ISOHDPFX" \
    -eltorito-boot isolinux/isolinux.bin \
    -eltorito-catalog isolinux/boot.cat \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    "$ISO_STAGE"

[ ! -f "$ISO_OUT" ] && die "ISO not created!"

# Checksum
(cd "$OUTPUT" && sha256sum "$ISO_NAME" > "${ISO_NAME}.sha256")

# =====================================================================
END=$(date +%s)
ELAPSED=$((END - START))
ISO_SIZE=$(du -sh "$ISO_OUT" | cut -f1)

echo ""
info "╔════════════════════════════════════════════════════════════╗"
info "║              ArxOS ISO BUILD COMPLETE                     ║"
info "╠════════════════════════════════════════════════════════════╣"
info "║  Built by:  Abhinav Kumar"
info "║  ISO:       ${ISO_OUT}"
info "║  Size:      ${ISO_SIZE}"
info "║  Checksum:  ${ISO_OUT}.sha256"
info "║  Built in:  ${ELAPSED} seconds"
info "║  Login:     arxos / arxos"
info "╚════════════════════════════════════════════════════════════╝"
echo ""
echo "  The ISO is on your Windows filesystem at:"
echo "  E:\\custom-linux-distribution\\output\\${ISO_NAME}"
echo ""
