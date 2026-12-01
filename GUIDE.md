# ArxOS Complete Engineering & User Guide

> **Distribution:** ArxOS v0.1.0 (*Genesis*)  
> **Author:** Abhinav Kumar ([github.com/hashtagger01](https://github.com/hashtagger01))  
> **License:** GNU General Public License v3.0 (GPLv3)  
> **Base:** Alpine Linux 3.21 (`x86_64`, `musl libc`, `BusyBox`, `OpenRC`)

ArxOS is a custom `x86_64` Linux distribution built to combine a minimal, security-hardened Alpine foundation with an offline-first local Large Language Model (LLM) runtime, a customized XFCE 4.18 desktop environment, and reproducible multi-platform ISO build pipelines.

This guide documents the complete system architecture, strengths and unique design choices, honest technical disadvantages and current gaps, build pipelines, runtime usage, and development history.

---

## Table of Contents

1. [What ArxOS Is](#1-what-arxos-is)
2. [System Architecture](#2-system-architecture)
   - [High-Level Stack](#high-level-stack)
   - [Boot Flow, Initramfs & OverlayFS](#boot-flow-initramfs--overlayfs)
   - [Kernel & Runtime Security Hardening](#kernel--runtime-security-hardening)
   - [Mandatory Access Control & eBPF Syscall Telemetry](#mandatory-access-control--ebpf-syscall-telemetry)
   - [Init System & Live State (OpenRC)](#init-system--live-state-openrc)
   - [Local AI Runtime & IPC Architecture](#local-ai-runtime--ipc-architecture)
   - [Desktop Environment, Themes, Wallpapers & Networking](#desktop-environment-themes-wallpapers--networking)
   - [Build System Pipelines](#build-system-pipelines)
3. [Advantages](#3-advantages)
4. [What Makes ArxOS Unique](#4-what-makes-arxos-unique)
5. [Disadvantages & Current Limitations](#5-disadvantages--current-limitations)
6. [Building ArxOS from Source](#6-building-arxos-from-source)
7. [Running ArxOS (VirtualBox & Bare Metal)](#7-running-arxos-virtualbox--bare-metal)
8. [Using ArxOS Day-to-Day](#8-using-arxos-day-to-day)
9. [Project Structure Reference](#9-project-structure-reference)
10. [Development Timeline](#10-development-timeline)

---

## 1. What ArxOS Is

ArxOS stands on top of **Alpine Linux 3.21** in the same architectural relationship that Ubuntu has to Debian or Linux Mint has to Ubuntu:

- **Upstream Foundation (Alpine Linux):** Provides `apk` package management, `musl libc`, `BusyBox`, `OpenRC`, and (in quick/WSL builds) the `linux-lts` 6.12 kernel.
- **ArxOS Layer:** Adds custom kernel hardening configurations (`config/kernel.config`), runtime `sysctl` lockdown (`config/sysctl-hardening.conf`), AppArmor MAC profiles (`config/apparmor/*`), an eBPF CO-RE syscall monitor (`security/ebpf_monitor.c`), an integrated local AI stack (`ai/`), an XFCE desktop tuned with themes, generated wallpapers, Firefox ESR, Polkit networking rules, and an in-OS **About ArxOS** application (`ai/about_arxos.py`).

Every login banner (`/etc/motd`, `/etc/issue`), OS identity file (`/etc/os-release`, `/etc/lsb-release`), and system credits dialog identifies the distribution as **ArxOS v0.1.0 — Built by Abhinav Kumar**.

---

## 2. System Architecture

### High-Level Stack

```text
+------------------------------------------------------------------------------+
|                              USER SPACE (XFCE 4.18)                          |
|  +------------------+  +------------------+  +-------------+  +-----------+  |
|  |   Firefox ESR    |  | ArxOS AI GUI     |  | About ArxOS |  | `ai` CLI  |  |
|  |  (AppArmor prof) |  | (GTK3, Qwen2.5)  |  | (5-tab GTK) |  |  (Bash)   |  |
|  +------------------+  +------------------+  +-------------+  +-----------+  |
|                                   |                                |         |
|                                   +---------------+----------------+         |
|                                                   v                          |
|                               Unix Domain Socket (/run/arxos/ai-daemon.sock) |
|                                                   |                          |
|  +------------------------------------------------v-----------------------+  |
|  |  ArxOS AI Daemon (`ai/ai_daemon.py` asyncio server, port 8080 client)  |  |
|  |  -> `arxos-llm` OpenRC service (`llama-server` + Qwen2.5 0.5B GGUF)    |  |
|  +------------------------------------------------------------------------+  |
|  |  Core Daemons: OpenRC | udev | dbus | elogind | Polkit | NetworkManager|  |
|  |                LightDM (autologin) | PulseAudio | arxos-live-state      |  |
|  +------------------------------------------------------------------------+  |
|  |  C Standard Library & Tools: musl libc + BusyBox + Coreutils/Bash      |  |
|  +------------------------------------------------------------------------+  |
|                                                                              |
|                         ROOT FILESYSTEM (OverlayFS)                          |
|     Upper RW (tmpfs in RAM)  +  Lower RO (/live/filesystem.squashfs)         |
+------------------------------------------------------------------------------+
|                                 KERNEL SPACE                                 |
|  +------------------------------------------------------------------------+  |
|  |  Security Controls: KSPP Config | Sysctl Hardening | AppArmor | eBPF   |  |
|  +------------------------------------------------------------------------+  |
|  |  Linux Kernel 6.12 LTS (`x86_64`)                                      |  |
|  |  Drivers: ata_piix, ahci, sr_mod, e1000, vboxvideo, vmwgfx, rtw89, uvc |  |
|  +------------------------------------------------------------------------+  |
+------------------------------------------------------------------------------+
|                            BOOT & INITRAMFS LAYER                            |
|     ISOLINUX 6.04 (BIOS) / GRUB -> vmlinuz + initramfs.img (BusyBox + musl)  |
+------------------------------------------------------------------------------+
```

```mermaid
flowchart TD
    Boot["ISOLINUX / GRUB Bootloader"] --> Kernel["Linux 6.12 Kernel + initramfs.img"]
    Kernel --> Modules["Load Storage & FS Modules<br/>(ata_piix, ahci, sr_mod, loop, squashfs, isofs)"]
    Modules --> Scan["Scan Block Devices (/dev/sr0, /dev/sda, ...)"]
    Scan --> Lower["Mount filesystem.squashfs -> /lower (RO)"]
    Lower --> Overlay["Mount tmpfs -> /upper<br/>OverlayFS -> /newroot (RW)"]
    Overlay --> SwitchRoot["exec switch_root /newroot /sbin/init"]
    SwitchRoot --> OpenRC["OpenRC Init (sysinit -> boot -> default)"]
    OpenRC --> LiveState["arxos-live-state<br/>(/tmp, /home, /var/log, NM tmpfs + udev settle)"]
    LiveState --> Core["dbus + elogind + NetworkManager + sysctl"]
    Core --> Desktop["LightDM -> XFCE 4.18 (user: arxos)"]
    Core --> LLM["arxos-llm (llama-server :8080)"]
    LLM --> Daemon["arxos-ai (ai_daemon.py UNIX socket)"]
```

---

### Boot Flow, Initramfs & OverlayFS

ArxOS ships as a bootable live ISO (`arxos-0.1.0-x86_64.iso`):

1. **Bootloader:** BIOS systems boot through **ISOLINUX** (`isolinux/isolinux.cfg` with `isolinux.bin` and `isohdpfx.bin`), passing `init=/init net.ifnames=0` to `/boot/vmlinuz` and loading `/boot/initramfs.img`.
2. **Custom Initramfs (`wsl_build.sh`):** Because Alpine's `busybox` binary is dynamically linked against `musl`, the initramfs explicitly bundles `/bin/busybox`, `/lib/ld-musl-*.so.1`, `/lib/libc.musl-x86_64.so.1`, and decompressed `.ko` kernel modules (`ata_piix`, `ahci`, `libahci`, `libata`, `scsi_common`, `scsi_mod`, `sd_mod`, `sr_mod`, `cdrom`, `loop`, `squashfs`, `isofs`, `overlay`) with `depmod` metadata.
3. **Media Discovery & OverlayFS Root:** The `/init` script (generated strictly with LF line endings via `printf` + `sed -i 's/\r$//'`) mounts `/proc`, `/sys`, and `/dev`, loads storage modules, runs `mdev -s`, scans `/dev/sr0`, `/dev/sr1`, `/dev/sda`–`/dev/sdc`, `/dev/vda`, `/dev/hda`, and `/dev/loop0` for `/live/filesystem.squashfs`, mounts the XZ-compressed SquashFS image read-only at `/lower`, mounts a writable `tmpfs` at `/upper`, merges them via **OverlayFS** at `/newroot`, moves `/run/media/cdrom`, `/lower`, `/sys`, `/proc`, and `/dev` into `/newroot`, and hands execution off via `exec switch_root /newroot /sbin/init`.

> **Why OverlayFS matters:** Raw SquashFS is immutable (`mount /: cannot remount /dev/loop0 read-write`). Merging SquashFS + `tmpfs` via OverlayFS makes the entire root filesystem writable at runtime for OpenRC, X11, Firefox, and user files while leaving the compressed ISO untouched.

---

### Kernel & Runtime Security Hardening

ArxOS maintains two complementary hardening specifications:

1. **Compile-Time Kernel Fragment (`config/kernel.config`):** Targeting Linux 6.12 LTS (`x86_64`), incorporating Kernel Self-Protection Project (KSPP) recommendations:
   - **Memory & Stack Safety:** `CONFIG_STACKPROTECTOR_STRONG=y`, `CONFIG_FORTIFY_SOURCE=y`, `CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y`, `CONFIG_INIT_ON_FREE_DEFAULT_ON=y`, `CONFIG_HARDENED_USERCOPY=y`, `CONFIG_SLAB_FREELIST_HARDENED=y`, `CONFIG_SLAB_FREELIST_RANDOM=y`, `CONFIG_SHUFFLE_PAGE_ALLOCATOR=y`, `CONFIG_KFENCE=y`, `CONFIG_UBSAN=y`.
   - **ASLR & KASLR:** `CONFIG_RANDOMIZE_BASE=y`, `CONFIG_RANDOMIZE_MEMORY=y`.
   - **Signed Kernel Modules:** `CONFIG_MODULE_SIG=y`, `CONFIG_MODULE_SIG_FORCE=y`, `CONFIG_MODULE_SIG_SHA512=y`.
   - **Legacy Surface Removal:** Disables `COMPAT_BRK`, `LEGACY_PTYS`, `X86_IOPL_IOPERM`, `MODIFY_LDT_SYSCALL`, `USB_PRINTER`, and `HAMRADIO`.
   - **Security Subsystems & eBPF:** `CONFIG_SECURITY_APPARMOR=y`, `CONFIG_DEFAULT_SECURITY_APPARMOR=y`, `CONFIG_BPF_SYSCALL=y`, `CONFIG_BPF_JIT_ALWAYS_ON=y`.
   - **Hardware Enablement:** `E1000`, `DRM_VMWGFX`, `DRM_VBOXVIDEO`, `CFG80211`/`MAC80211`/`RTW89` Wi-Fi drivers, USB UVC camera (`USB_VIDEO_CLASS`), `SND_HDA_INTEL` audio, `SQUASHFS`, `OVERLAY_FS`, `VFIO`, `NAMESPACES`, and `CGROUPS`.

2. **Runtime Sysctl Hardening (`config/sysctl-hardening.conf` -> `/etc/sysctl.d/99-arxos.conf`):**
   - **Kernel:** Full ASLR (`kernel.randomize_va_space = 2`), hidden kernel pointers (`kptr_restrict = 2`), restricted `dmesg` (`dmesg_restrict = 1`), `perf_event_paranoid = 3`, strict Yama ptrace (`yama.ptrace_scope = 2`), disabled unprivileged eBPF (`unprivileged_bpf_disabled = 1`), disabled runtime kernel replacement (`kexec_load_disabled = 1`).
   - **Network:** SYN flood cookies (`tcp_syncookies = 1`), strict Reverse Path Filtering (`rp_filter = 1`), martian packet logging (`log_martians = 1`), disabled IPv4/IPv6 ICMP redirects and source routing.
   - **Filesystem & Memory:** `fs.protected_symlinks = 1`, `fs.protected_hardlinks = 1`, `fs.protected_fifos = 2`, `fs.protected_regular = 2`, `fs.suid_dumpable = 0`, `vm.mmap_min_addr = 65536`, maximum mmap ASLR entropy (`vm.mmap_rnd_bits = 32`, `vm.mmap_rnd_compat_bits = 16`).

---

### Mandatory Access Control & eBPF Syscall Telemetry

- **AppArmor Profiles (`config/apparmor/` -> `/etc/apparmor.d/`):**
  - `profile-default` (`arxos-daemon-default`): Baseline daemon policy denying `sys_admin`, `sys_rawio`, `sys_module`, `sys_ptrace`, `net_raw`, raw/packet sockets, `mount`/`umount`/`pivot_root`/`ptrace`, and `/proc/kcore`, `/proc/kallsyms`, `/sys/firmware/**`, while permitting read access to `/etc`, `/usr/lib`, `/usr/share` and read-write access to `/var/log/arxos/**` and `/run/arxos/**`.
  - `firefox`: Confines `/usr/lib/firefox/firefox` to standard TCP/UDP browsing, user home profile/download directories, and Wayland/X11/DRI/PulseAudio sockets while blocking kernel memory and admin capabilities.
  - `nmap` & `zenmap`: Confines `/usr/bin/nmap` and `/usr/bin/zenmap` with raw/packet network access for scanning while denying mounting, kernel memory, and system administration capabilities.
- **eBPF CO-RE Syscall Monitor (`security/ebpf_monitor.c` -> `/opt/arxos/security/ebpf_monitor.c`):**
  - Single-source dual-target C file containing both kernel-side BPF tracepoints and a `libbpf` userspace ring-buffer consumer (`-DUSERSPACE_LOADER`).
  - Hooks `tracepoint/syscalls/sys_enter_execve` (process execution), `tracepoint/syscalls/sys_enter_connect` (outbound connections), and `tracepoint/syscalls/sys_enter_openat` (filtered specifically to alert on access to `/etc/shadow`, `/etc/passwd`, and `/proc/kcore`) via a 256 KB `BPF_MAP_TYPE_RINGBUF`.
- **Automated Post-Boot Security Audit (`tests/security_audit.sh`):**
  - Evaluates sysctl parameters, `/tmp` mount flags (`nosuid`, `noexec`), `/etc/` world-writable files, `/etc/shadow` & `/etc/passwd` permissions, AppArmor status, `ebpf_monitor` process presence, listening ports, SUID binaries, world-readable `.key` files, KASLR, kernel lockdown, and Secure Boot.
  - Outputs human-readable colored results or structured JSON (`--json`) with PASS/FAIL/WARN counts and a percentage security score.

---

### Init System & Live State (OpenRC)

ArxOS uses **OpenRC** rather than `systemd`:
- **`sysinit` runlevel:** `devfs`, `dmesg`, `udev`, `udev-trigger`, `udev-settle` (replaces `mdev` once switched into the full rootfs in `wsl_build.sh`).
- **`boot` runlevel:** `modules`, `sysctl`, `hostname`, `bootmisc`, plus **`arxos-live-state`** (`/etc/init.d/arxos-live-state`).
  - `arxos-live-state` mounts isolated `tmpfs` filesystems on `/tmp` (`nosuid,nodev,mode=1777,size=256m`), `/home` (`512m`), `/var/log` (`64m`), `/var/lib/NetworkManager` (`16m`), and `/etc/NetworkManager/system-connections` (`4m,mode=0700`), copies the default wired NetworkManager profile and `/etc/skel` into `/home/arxos`, replays `udevadm trigger` + `udevadm settle`, ensures `/run/machine-id` via `dbus-uuidgen`, and sets device permissions.
- **`default` runlevel:** `dbus`, `elogind`, `networkmanager`, `lightdm`, `local`, **`arxos-llm`**, and **`arxos-ai`**.

---

### Local AI Runtime & IPC Architecture

ArxOS treats local AI inference as a first-class system service isolated from external networks:

1. **Inference Server (`arxos-llm`):**
   - Runs `/usr/bin/llama-server` bound exclusively to `127.0.0.1:8080`.
   - Loads `/opt/arxos/models/qwen2.5-0.5b-instruct-q4_0.gguf` (SHA-256 verified during build from HuggingFace) with `--ctx-size 2048 --threads 2 --threads-batch 2 --parallel 1`.
2. **AI Daemon (`ai/ai_daemon.py` via `arxos-ai`):**
   - Python 3 `asyncio` server listening on a Unix domain socket (`/run/arxos/ai-daemon.sock`, permissions `0o666`), configured via `/etc/arxos/ai-daemon.conf`.
   - Implements a **Strategy Pattern** (`BaseBackend`) supporting:
     - `LlamaCppBackend` (default — calls `http://127.0.0.1:8080/v1/chat/completions`)
     - `OllamaBackend` (optional — calls `http://127.0.0.1:11434/api/generate`)
     - `MockBackend` (for testing/offline fallback without a model server)
   - Enforces concurrency limits via `asyncio.Semaphore` (`max_connections`), supports `SIGHUP` hot config reload, `nice_level` / `oom_score_adj` tuning, and handles `health`, `stats`, and `query` JSON-line RPC calls.
3. **Client Interfaces:**
   - **CLI (`ai/cli_assistant.sh` -> `/usr/local/bin/ai`):** Bash + Python stdlib Unix socket client supporting piped stdin, `-c/--context`, `-m/--max-tokens`, `--health`, `--stats`, `--raw`, and `--json`.
   - **Interactive Shell Wrapper (`/usr/local/bin/arxos-ai-chat`):** Simple REPL loop calling `ai`.
   - **Desktop GUI (`ai/ai_gui.py` -> `/usr/local/bin/arxos-ai-gui`):** Threaded GTK3 chat window displaying health status, scrollable conversation history, and `Ctrl+Enter` prompt submission.

---

### Desktop Environment, Themes, Wallpapers & Networking

- **Display & Desktop:** LightDM with `lightdm-gtk-greeter` configured for `arxos` autologin into **XFCE 4.18** (`xorg-server`, `xf86-video-vmware`, `mesa-dri-gallium`, `mesa-gl`), PulseAudio + `pavucontrol`, and `guvcview` camera viewer.
- **GTK & Icon Themes:** Bundles `greybird-themes` (`Greybird-dark` set as default GTK and Xfwm4 window manager theme), `numix-themes`, `adw-gtk3`, `adwaita-icon-theme`, `numix-icon-theme`, and `hicolor-icon-theme`.
- **Custom Wallpapers:** 6 procedural 1920×1080 dark wallpapers generated by `scripts/generate_wallpapers.py` into `assets/wallpapers/` and installed to `/usr/share/backgrounds/arxos/`:
  - `arxos-midnight.png` (default — geometric hexagonal grid)
  - `arxos-aurora.png` (northern lights over starry sky)
  - `arxos-circuit.png` (cyberpunk teal circuit traces)
  - `arxos-mountain.png` (minimalist dark layered mountains)
  - `arxos-gradient.png` (deep navy-to-teal subtle noise gradient)
  - `arxos-nebula.png` (purple/blue cosmic nebula)
- **Web Browser:** `firefox-esr` pre-installed and configured in `/etc/skel/.config/xfce4/helpers.rc` as XFCE's default `WebBrowser`.
- **Networking & Permissions:**
  - `arxos` is added to `audio`, `video`, `input`, `plugdev`, `netdev`, and `wheel`.
  - Polkit rules (`/etc/polkit-1/rules.d/50-networkmanager.rules` and `50-local.d/50-networkmanager.pkla`) authorize `netdev` group members to control `org.freedesktop.NetworkManager.*` without privilege errors.
  - Interface-agnostic wired profile (`arxos-wired.nmconnection`) with automatic DHCP and fallback DNS (`8.8.8.8;8.8.4.4;1.1.1.1`), plus a VirtualBox NAT DNS hook (`/etc/udhcpc/arxos-vbox-dns`) rewriting DNS to `10.0.2.3` when running behind VirtualBox NAT (`10.0.2.2`).
  - CLI Wi-Fi interactive helper `scripts/setup_wifi.sh` (`/usr/local/bin/setup-wifi`).
- **About ArxOS App (`ai/about_arxos.py` -> `/usr/local/bin/about-arxos`):**
  - 5-tab GTK3 utility (**System**, **About**, **Credits**, **Timeline**, **License**) launched from the desktop or Applications menu.

---

### Build System Pipelines

The repository provides three ways to produce an ArxOS ISO:

| Pipeline | Entrypoint | Kernel Source | Desktop & AI Model | Primary Host Target |
| :--- | :--- | :--- | :--- | :--- |
| **WSL2 Live Builder** *(most complete)* | `scripts/wsl_build.sh` | Pre-built Alpine `linux-lts` | Full XFCE 4.18, themes, 6 wallpapers, Firefox ESR, `llama-server` + Qwen2.5 0.5B, `about-arxos`, OverlayFS | Windows 10/11 via WSL2 (`AlpineBuilder`) |
| **Custom-Kernel Pipeline** | `Makefile` (`make all`) -> `build_kernel.sh` + `bootstrap_rootfs.sh` + `create_iso.sh` | Compiles Linux `6.12.28` with GPG verification & `config/kernel.config` | XFCE, `firefox`, `nmap`, `zenmap`, `ai-daemon` (`MockBackend` unless configured) | Native Linux host (`x86_64`) |
| **Quick / Container Builder** | `make quick-iso` / `make docker-iso` (`Dockerfile` + `scripts/quick_iso.sh`) | Pre-built Alpine `linux-lts` (`linux-firmware-none`) | XFCE, `firefox`, `nmap`, `zenmap`, `ai_daemon.py` | Docker / native Linux |

> **WSL2 Build Optimization:** `scripts/wsl_build.sh` stages the rootfs on the WSL2 Linux filesystem (`/root/arxos-build`) instead of `/mnt/e` so Linux permissions (`chmod 4755 /usr/bin/sudo`), symlinks, and thousands of kernel modules process cleanly at ext4 speeds before writing the final ISO to Windows (`output/arxos-0.1.0-x86_64.iso`). It also supports `--repack-only` to regenerate initramfs/SquashFS/ISO without re-downloading Alpine packages.

---

## 3. Advantages

1. **True Offline-First AI Integration:**
   - The AI assistant (`qwen2.5-0.5b-instruct-q4_0.gguf` served via `llama-server` and wrapped by `ai_daemon.py`) runs 100% locally with zero API keys, zero cloud telemetry, and zero external internet required.
   - Exposing the daemon over a local Unix domain socket (`/run/arxos/ai-daemon.sock`) avoids exposing an unauthenticated HTTP AI endpoint to the LAN.
2. **Minimal Base & Clean Service Supervision:**
   - Grounded on Alpine Linux 3.21 + `musl libc` + `OpenRC`, avoiding systemd complexity and reducing background noise compared to typical desktop distributions.
3. **Strong Security Engineering Blueprint:**
   - Provides concrete, version-controlled hardening artifacts (`config/kernel.config`, `config/sysctl-hardening.conf`, 4 AppArmor profiles, `ebpf_monitor.c`, and `tests/security_audit.sh` with scored JSON/text reporting).
4. **Writable Live Desktop via OverlayFS:**
   - Unlike naive SquashFS live images that fail on read-only root errors during init, `wsl_build.sh` pairs read-only SquashFS (`/lower`) with a RAM-backed `tmpfs` (`/upper`) via OverlayFS, allowing package/config edits, logs, and browser sessions to work seamlessly live.
5. **Multi-Environment Reproducibility:**
   - Supports building from Windows (WSL2), containers (Docker), or native Linux (`Makefile`), complete with SHA-256 verification on both downloaded model weights and generated ISO artifacts.
6. **Practical Developer Tooling:**
   - Supports piping logs directly into the AI (`dmesg | tail -n 50 | ai "What caused the error?"`), built-in system identity/timeline UI (`about-arxos`), and instant `--repack-only` iteration in WSL2.

---

## 4. What Makes ArxOS Unique

- **Kernel-to-Desktop AI Architecture:** Most "AI Linux" projects either install an Electron chat wrapper talking to OpenAI or bolt on Ollama manually post-install. ArxOS models AI as an OS subsystem: OpenRC manages `arxos-llm` -> `arxos-ai` -> Unix socket `/run/arxos/ai-daemon.sock` -> both CLI (`ai`) and native GTK3 GUI (`arxos-ai-gui`) clients share the same backend abstraction (`LlamaCppBackend` / `OllamaBackend` / `MockBackend`).
- **Alpine + XFCE Security/Recon Workstation Hybrid:** Pairing Alpine's `musl`/OpenRC foundation with a themed XFCE 4.18 desktop, custom procedural 1080p wallpapers, AppArmor confinement profiles, eBPF syscall tracing source, and security audit automation is uncommon in mainstream distros.
- **Self-Documenting In-OS Provenance:** Every ArxOS desktop includes **About ArxOS** (`ai/about_arxos.py`), embedding live hardware telemetry, author credits, upstream attributions, GPLv3 license details, and a maintained chronological engineering timeline directly inside the operating system.
- **Purpose-Built WSL2 Cross-Host Pipeline:** `wsl_build.sh` specifically solves Windows NTFS performance and POSIX permission pitfalls by keeping rootfs assembly on WSL ext4 while delivering the finished hybrid ISO directly to the Windows `output/` folder.

---

## 5. Disadvantages & Current Limitations

An honest engineering overview requires documenting current trade-offs and unfinished areas observed in the codebase:

1. **Divergence Between Build Pipelines (`wsl_build.sh` vs. `Makefile`):**
   - `wsl_build.sh` (the actively tested live desktop builder) uses Alpine's pre-built `linux-lts` kernel package instead of compiling `config/kernel.config` via `scripts/build_kernel.sh`. As a result, compile-time KSPP flags like `CONFIG_MODULE_SIG_FORCE=y`, `CONFIG_KFENCE=y`, and `CONFIG_UBSAN=y` only apply if you run the custom-kernel `make all` build path.
   - Package lists also differ: `wsl_build.sh` bundles `NetworkManager`, `firefox-esr`, GTK themes, wallpapers, `llama-server`, and Qwen2.5 0.5B, whereas `bootstrap_rootfs.sh` and `quick_iso.sh` bundle `nmap`, `zenmap`, and `dhcpcd` instead of `NetworkManager`/`llama-server`.
   - Service naming differs slightly (`arxos-ai` in `wsl_build.sh` vs `ai-daemon` in `bootstrap_rootfs.sh`).
2. **AppArmor Boot Parameters & eBPF Monitor Are Not Yet Auto-Enabled in the WSL ISO:**
   - Although `apparmor`, `apparmor-utils`, and the profiles in `config/apparmor/` are copied to `/etc/apparmor.d/`, `wsl_build.sh`'s bootloader configs (`isolinux.cfg`, `grub.cfg`) do not yet pass `lsm=landlock,lockdown,yama,integrity,apparmor` / `apparmor=1 security=apparmor` on the kernel command line, nor register the `apparmor` OpenRC service.
   - Similarly, `security/ebpf_monitor.c` is copied to `/opt/arxos/security/ebpf_monitor.c` as source code, rather than being pre-compiled (`clang` + `libbpf`) and launched as a daemon on boot. Running `tests/security_audit.sh` inside a live VM will accurately flag these as warnings/failures until enabled.
3. **Ephemeral Live Sessions (No Disk Installer Yet):**
   - All runtime writes go into RAM (`tmpfs` overlay `/upper`). Any files saved, packages installed, or settings modified vanish on reboot. There is currently no guided disk installer or persistent partition overlay.
4. **ISO Footprint Growth (~1.5 GB) vs. Minimalist Goal:**
   - Adding XFCE 4.18, LLVM/Mesa (`llvmpipe` software rendering), full `linux-firmware`, Firefox ESR, and the Qwen2.5 0.5B GGUF model increased the live ISO size to **~1.5 GB** (`1.4 GB` SquashFS) — noticeably larger than the original `< 900 MB` footprint target before the desktop and LLM model were bundled.
5. **CPU-Only Small LLM Constraints:**
   - `qwen2.5-0.5b-instruct-q4_0.gguf` is small enough to run without a GPU, which makes it widely portable, but 0.5B parameter models have limited reasoning depth and higher latency on low-core VMs (`--threads 2`).
6. **BIOS-Focused ISO in `wsl_build.sh` & Mixed Alpine Release/Edge Repositories:**
   - `wsl_build.sh` builds a BIOS-bootable ISOLINUX hybrid ISO (`grub.cfg` is placed in `/boot/grub/grub.cfg`, but `xorriso` in `wsl_build.sh` does not attach an El Torito UEFI `efi.img` partition — UEFI-only machines without CSM/Legacy Boot may not boot that ISO directly).
   - `wsl_build.sh` temporarily enables Alpine `edge/main` and `edge/community` solely to install `llama-server` onto an Alpine `3.21` rootfs, which can introduce ABI/shared-library drift if `edge` packages evolve independently of `3.21`.
7. **VirtualBox Wi-Fi Visibility Limitation:**
   - VirtualBox exposes virtual wired Ethernet adapters (`Intel PRO/1000 MT` / `e1000`), not virtual 802.11 Wi-Fi hardware. Inside a VM without USB Wi-Fi passthrough, no wireless interfaces exist to scan local Wi-Fi SSIDs; internet works via Bridged Adapter or NAT Ethernet instead. Wi-Fi scanning requires bare-metal hardware (with supported drivers like `rtw89`) or USB Wi-Fi dongle passthrough.
8. **Permissive Live Default Credentials & `musl` Compatibility:**
   - LightDM autologin + default `arxos`/`arxos` credentials with `NOPASSWD: ALL` sudo is convenient for live evaluation, but must be locked down (`passwd`, removing `NOPASSWD`) before any real-world or network-exposed use.
   - Using `musl libc` instead of `glibc` improves simplicity and surface reduction, but prebuilt third-party `glibc` Linux binaries (proprietary apps, certain AppImages, CUDA toolchains) will not run out of the box without compatibility wrappers.

---

## 6. Building ArxOS from Source

### Option A: Windows 10/11 via WSL2 (Recommended for the Full Live Desktop ISO)

Ensure you have an Alpine WSL2 environment (e.g., `AlpineBuilder`) with `bash`, `wget`, `squashfs-tools`, `xorriso`, `syslinux`, `cpio`, `gzip`, `python3`, and root access:

```powershell
# Full build (rootfs + packages + Qwen2.5 0.5B + themes + wallpapers + initramfs + ISO)
wsl -d AlpineBuilder -- bash /mnt/e/custom-linux-distribution/scripts/wsl_build.sh

# Fast repack (updates scripts, AI files, groups, polkit, initramfs, and ISO without reinstalling apk packages)
wsl -d AlpineBuilder -- bash /mnt/e/custom-linux-distribution/scripts/wsl_build.sh --repack-only
```

Output is written to:
- `output/arxos-0.1.0-x86_64.iso`
- `output/arxos-0.1.0-x86_64.iso.sha256`

To regenerate the 6 procedural 1920×1080 wallpapers (requires Python `Pillow` and `numpy`):

```bash
python3 scripts/generate_wallpapers.py
```

### Option B: Docker Container Build (Cross-Platform)

```bash
make docker-iso
```

This builds the Alpine 3.21 container from `Dockerfile` and runs `scripts/quick_iso.sh`, outputting the ISO to `./output/`.

### Option C: Native Linux Custom-Kernel Build

```bash
git clone https://github.com/hashtagger01/arxos.git
cd arxos
make all      # Runs kernel -> rootfs -> iso
make clean    # Removes build/ and output/
```

---

## 7. Running ArxOS (VirtualBox & Bare Metal)

### VirtualBox Setup

1. Create a new VM: **Type:** `Linux`, **Version:** `Other Linux (64-bit)`.
2. **Memory:** Minimum `2048 MB` (`4096 MB` recommended for smooth XFCE + Firefox + Qwen2.5 inference).
3. **CPU:** `2+` vCPUs.
4. **Boot Mode:** Keep **BIOS** (default in VirtualBox; keep *"Enable EFI"* unchecked for ISOs built by `wsl_build.sh`).
5. **Storage:** Attach `output/arxos-0.1.0-x86_64.iso` to the Optical Drive (IDE or SATA).
6. **Network:**
   - **NAT (default):** Shares host internet automatically (`eth0` + VirtualBox DNS proxy hook `10.0.2.3`).
   - **Bridged Adapter:** Attach to your host's Wi-Fi or Ethernet card so the VM gets a direct router IP on your LAN.
   - *(Note: To see raw Wi-Fi SSIDs inside the VM, attach a physical USB Wi-Fi adapter via **Settings → USB**.)*

### Bare Metal (USB Boot)

1. Verify checksum: `sha256sum -c output/arxos-0.1.0-x86_64.iso.sha256`.
2. Flash `arxos-0.1.0-x86_64.iso` to a USB drive using Rufus (`DD` mode recommended), `dd`, or BalenaEtcher.
3. Boot in **Legacy BIOS / CSM** mode (for `wsl_build.sh` ISOs).

---

## 8. Using ArxOS Day-to-Day

- **Default Login:** `arxos` / `arxos` (`root` is locked; use `sudo`). LightDM auto-logs into XFCE on graphical boot.
- **AI Assistant (GUI):** Double-click **ArxOS AI Assistant** on the desktop (`/usr/local/bin/arxos-ai-gui`). Press `Ctrl+Enter` to send prompts.
- **AI Assistant (CLI):**
  ```bash
  ai --health
  ai --stats
  ai "Explain how OverlayFS works in ArxOS"
  dmesg | tail -n 30 | ai "Check for hardware warnings"
  ai -c /etc/sysctl.d/99-arxos.conf "Summarize these hardening rules"
  ```
- **About ArxOS:** Double-click **About ArxOS** on the desktop or run `/usr/local/bin/about-arxos` to inspect hardware specs, author credits, development timeline, and GPLv3 license.
- **Themes & Wallpapers:**
  - Themes: **Applications → Settings → Appearance** (`Greybird-dark`, `Numix`, `Adwaita-dark` / `adw-gtk3`, `Adwaita` & `Numix` icons).
  - Wallpapers: Right-click desktop → **Desktop Settings** and choose from `/usr/share/backgrounds/arxos/` (6 included wallpapers).
- **Networking & Wi-Fi:**
  - Wired connections connect automatically via **NetworkManager** (`ArxOS Wired`).
  - On hardware with a wireless card, use the panel applet or run `sudo setup-wifi` in terminal.
- **Security Audit:**
  ```bash
  sudo bash /path/to/tests/security_audit.sh --verbose
  # Or structured JSON output:
  sudo bash /path/to/tests/security_audit.sh --json
  ```
- **Compiling & Running the eBPF Monitor (on Linux headers/libbpf host):**
  ```bash
  clang -g -O2 -target bpf -D__TARGET_ARCH_x86 -I/usr/include/bpf -c security/ebpf_monitor.c -o ebpf_monitor.bpf.o
  clang -g -O2 -Wall -I/usr/include/bpf -DUSERSPACE_LOADER security/ebpf_monitor.c -o ebpf_monitor -lbpf -lelf -lz
  sudo ./ebpf_monitor
  ```

---

## 9. Project Structure Reference

```text
custom-linux-distribution/
├── Makefile                        # Build orchestration (all, kernel, rootfs, iso, quick-iso, docker-iso, test, clean)
├── Dockerfile                      # Alpine 3.21 containerized quick-iso build environment
├── LICENSE                         # GNU General Public License v3.0 (Copyright Abhinav Kumar)
├── README.md                       # Repository overview and quick start
├── GUIDE.md                        # Comprehensive architecture, advantages, disadvantages, and usage guide
├── NETWORK_FEATURES.md             # Network, browser, and Nmap/Zenmap feature documentation
├── .gitattributes                  # Enforces LF line endings for shell/Python/config files
├── .gitignore                      # Excludes build/, output/, caches, and compiled eBPF binaries
├── config/
│   ├── kernel.config               # Linux 6.12 KSPP kernel hardening config fragment
│   ├── sysctl-hardening.conf       # Runtime kernel/network/filesystem/memory sysctl hardening
│   └── apparmor/
│       ├── profile-default         # Generic strict daemon AppArmor profile
│       ├── firefox                 # Mozilla Firefox AppArmor profile
│       ├── nmap                    # Nmap AppArmor profile
│       └── zenmap                  # Zenmap GUI AppArmor profile
├── scripts/
│   ├── wsl_build.sh                # Full WSL2 live desktop ISO builder (XFCE, OverlayFS, Qwen2.5, themes, branding)
│   ├── build_kernel.sh             # Linux 6.12.28 tarball download, GPG verification, and kernel build
│   ├── bootstrap_rootfs.sh         # Native Linux Alpine 3.21 rootfs bootstrap script
│   ├── create_iso.sh               # Native hybrid ISO generator
│   ├── quick_iso.sh                # Prebuilt-kernel quick ISO builder (used by Docker / Linux)
│   ├── setup_wifi.sh               # Interactive CLI wpa_supplicant + DHCP Wi-Fi setup helper
│   └── generate_wallpapers.py      # Procedural 1920x1080 PIL/NumPy wallpaper generator
├── assets/
│   └── wallpapers/                 # 6 dark-themed 1080p wallpapers (midnight, aurora, circuit, mountain, gradient, nebula)
├── security/
│   └── ebpf_monitor.c              # eBPF CO-RE execve/connect/openat syscall monitor + libbpf loader
├── ai/
│   ├── ai_daemon.py                # Asyncio Unix socket LLM daemon (llama.cpp / Ollama / Mock backends)
│   ├── ai_gui.py                   # Native GTK3 local AI chat client
│   ├── cli_assistant.sh            # `ai` CLI client wrapper
│   └── about_arxos.py              # 5-tab GTK3 "About ArxOS" system info, credits, timeline, and license app
└── tests/
    └── security_audit.sh           # Scored post-boot security verification script
```

---

## 10. Development Timeline

| Period | Milestone | Key Changes |
| :--- | :--- | :--- |
| **September 2026** | **Project Genesis** | Initial architecture, `kernel.config`, AppArmor profiles, `ebpf_monitor.c`, `ai_daemon.py`, `cli_assistant.sh`, `Makefile`, `Dockerfile`, and first 664 MB ISO. |
| **Early October 2026** | **Debugging & Hardening** | 28 bug fixes across scripts/code, ShellCheck & Python checks, CRLF fixes, `dinit` → OpenRC alignment, expanded `security_audit.sh`. |
| **Mid October 2026** | **First Boot Debugging** | Fixed VirtualBox boot panics (`CRLF` in `/init`, missing `ld-musl-x86_64.so.1`, missing storage/CD drivers in initramfs). |
| **Late October 2026** | **Desktop, AI & Branding (`v0.1.0`)** | Integrated XFCE 4.18, LightDM, NetworkManager, Polkit permissions, bundled Qwen2.5 0.5B + `llama-server`, OverlayFS writable root, Firefox ESR, GTK themes, 6 custom wallpapers, Abhinav Kumar branding, and `About ArxOS` app. |
| **November 2026** | **Networking & Timeline Policy** | Interface-agnostic NetworkManager profile, fallback DNS (`8.8.8.8`, `1.1.1.1`), and mandatory OS timeline updates on every change. |
| **December 2026** | **Documentation, Timeline Fix & Final Build** | Authored complete OS guide (`GUIDE.md`), synchronized `README.md` and `os-release` (`hashtagger01/arxos`), fixed Pango markup escaping in `about_arxos.py`, prepared Git release commit, and built the final `1.5G` v0.1.0 ISO. |
