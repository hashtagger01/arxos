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
- **ArxOS Layer:** Adds custom kernel hardening configurations (`config/kernel.config`), runtime `sysctl` lockdown (`config/sysctl-hardening.conf`), boot-loaded AppArmor MAC profiles (`config/apparmor/*`), a compiled eBPF syscall monitor (`security/ebpf_monitor.c`), an integrated local AI stack (`ai/`), an XFCE desktop tuned with themes, generated wallpapers, Firefox ESR, Polkit networking rules, and an in-OS **About ArxOS** application (`ai/about_arxos.py`).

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
|  |          LightDM (password greeter) | PulseAudio | arxos-live-state      |  |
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
|   ISOLINUX 6.04 (BIOS) / GRUB (UEFI) -> vmlinuz + initramfs.img           |
+------------------------------------------------------------------------------+
```

```mermaid
flowchart TD
    Boot["ISOLINUX / GRUB Bootloader"] --> Kernel["Linux 6.12 Kernel + initramfs.img"]
    Kernel --> Drivers["Initialize built-in Storage & FS Drivers<br/>(USB storage, AHCI, ISO9660, loop, SquashFS, OverlayFS)"]
    Drivers --> Scan["Scan Block Devices (/dev/sr0, /dev/sda, ...)"]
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

1. **Bootloader:** BIOS systems boot through **ISOLINUX** (`isolinux/isolinux.cfg`); UEFI systems boot a standalone GRUB EFI image from the hybrid ISO. Both load `/boot/vmlinuz` and `/boot/initramfs.img`.
2. **Custom Initramfs (`wsl_build.sh`):** Because Alpine's `busybox` binary is dynamically linked against `musl`, the initramfs bundles `/bin/busybox` and `/lib/ld-musl-*.so.1`. The custom kernel builds USB storage, AHCI/SCSI, ISO9660, loop, SquashFS, and OverlayFS support in so the initramfs can locate the live medium from optical or USB boot.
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
  - `firefox`: Confines Alpine's Firefox and Firefox ESR executable paths to standard TCP/UDP browsing, user home profile/download directories, and Wayland/X11/DRI/PulseAudio sockets while blocking kernel memory and admin capabilities.
  - `nmap` & `zenmap`: Confines `/usr/bin/nmap` and `/usr/bin/zenmap` with raw/packet network access for scanning while denying mounting, kernel memory, and system administration capabilities.
- **eBPF Syscall Monitor (`security/ebpf_monitor.c` -> `/opt/arxos/security/`):**
  - `scripts/install_security.sh` compiles a BPF object and libbpf userspace loader inside the target Alpine rootfs, then removes temporary compiler packages.
  - The `arxos-ebpf-monitor` OpenRC service loads the object at boot and writes `execve`, `connect`, and sensitive-file `openat` events to `/var/log/arxos/ebpf-monitor.log`.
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
  - In the live session, `arxos-live-state` mounts isolated `tmpfs` filesystems on `/tmp`, `/home`, `/var/log`, NetworkManager runtime state, and network connection profiles. The installer sets persistent-install mode so `/home`, `/var/log`, and saved connection profiles remain on disk; `/tmp`, `/run`, and transient NetworkManager state stay in RAM. The service initializes `/home/arxos` from `/etc/skel`, replays udev, creates a stable machine ID for installed systems, and sets device permissions.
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

- **Display & Desktop:** LightDM with `lightdm-gtk-greeter` configured for an authenticated `arxos` login into **XFCE 4.18** (`xorg-server`, `xf86-video-vmware`, `mesa-dri-gallium`, `mesa-gl`), PulseAudio + `pavucontrol`, and `guvcview` camera viewer.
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
| **WSL2 Live Builder** *(most complete)* | `scripts/wsl_build.sh` | Compiles Linux `6.12.28` with `config/kernel.config` | Full XFCE 4.18, themes, 6 wallpapers, Firefox ESR, pinned `llama.cpp` `b13016` server + Qwen2.5 0.5B, installer, OverlayFS | Windows 10/11 via WSL2 (`AlpineBuilder`) |
| **Custom-Kernel Pipeline** | `Makefile` (`make all`) -> `build_kernel.sh` + `bootstrap_rootfs.sh` + `create_iso.sh` | Compiles Linux `6.12.28` with GPG verification & `config/kernel.config` | XFCE, `firefox`, `nmap`, `zenmap`, `ai-daemon` (`MockBackend` unless configured) | Native Linux host (`x86_64`) |
| **Quick / Container Builder** | `make quick-iso` / `make docker-iso` (`Dockerfile` + `scripts/quick_iso.sh`) | Pre-built Alpine `linux-lts` (`linux-firmware-none`) | XFCE, `firefox`, `nmap`, `zenmap`, `ai_daemon.py` | Docker / native Linux |

> **WSL2 Build Optimization:** `scripts/wsl_build.sh` stages the rootfs on the WSL2 Linux filesystem (`/root/arxos-build`) instead of `/mnt/e` so Linux permissions, symlinks, and kernel modules process cleanly at ext4 speeds before writing the final ISO to Windows. It supports `--repack-only` when the existing rootfs was built with the current kernel configuration. The unique live password is saved inside the private WSL workspace at `/root/arxos-build/secrets/arxos-live-credentials.txt` (mode `0600`); read it inside WSL with `cat /root/arxos-build/secrets/arxos-live-credentials.txt`.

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
   - Unlike naive SquashFS live images that fail on read-only root errors during init, `wsl_build.sh` pairs read-only SquashFS (`/lower`) with a RAM-backed `tmpfs` (`/upper`) via OverlayFS, allowing package/config edits, logs, and browser sessions to work cleanly in live mode.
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

1. **Build Pipeline Differences:**
   - The WSL2 full builder and `make all` compile the custom kernel. `quick_iso.sh` and `make quick-iso` still use Alpine's prebuilt `linux-lts` for faster iteration.
   - Package sets differ: WSL2 bundles `NetworkManager`, Firefox ESR, themes, wallpapers, the local LLM server and model; the native bootstrap and quick builds include `nmap`, `zenmap`, and `dhcpcd`.
   - Service naming differs slightly (`arxos-ai` in `wsl_build.sh` vs `ai-daemon` in `bootstrap_rootfs.sh`).
2. **Security Services Depend on Kernel Support:**
   - The ISO builders now pass `apparmor=1` and an explicit LSM order, install the AppArmor OpenRC service and profiles, compile the eBPF monitor in the Alpine rootfs, and enable its OpenRC service. Repack-only builds reuse an unchanged monitor binary.
   - The monitor uses syscall tracepoints and a BPF ring buffer without requiring target-kernel BTF. It requires `CONFIG_BPF_SYSCALL`, `CONFIG_BPF_EVENTS`, and ring-buffer support; AppArmor requires `CONFIG_SECURITY_APPARMOR`. The custom kernel config enables these options. The quick builder's Alpine kernel must provide them for both services to operate.
3. **Ephemeral Live Sessions:**
   - Live changes remain in the RAM-backed `/upper` overlay and disappear on reboot. The desktop includes **Install ArxOS**, and `sudo /usr/local/sbin/arxos-install` starts the disk installer for a persistent installation.
4. **ISO Footprint Growth (~1.5 GB) vs. Minimalist Goal:**
   - Adding XFCE 4.18, LLVM/Mesa (`llvmpipe` software rendering), full `linux-firmware`, Firefox ESR, and the Qwen2.5 0.5B GGUF model increased the live ISO size to **~1.5 GB** (`1.4 GB` SquashFS) — noticeably larger than the original `< 900 MB` footprint target before the desktop and LLM model were bundled.
5. **CPU-Only Small LLM Constraints:**
   - `qwen2.5-0.5b-instruct-q4_0.gguf` is small enough to run without a GPU, which makes it widely portable, but 0.5B parameter models have limited reasoning depth and higher latency on low-core VMs (`--threads 2`).
6. **Pinned AI Runtime Source:**
   - The WSL2 builder compiles `llama-server` from upstream `b13016`, pinned by commit and archive checksum. This build needs network access and adds a C++ compilation step.
7. **VirtualBox Wi-Fi Visibility Limitation:**
   - VirtualBox exposes virtual wired Ethernet adapters (`Intel PRO/1000 MT` / `e1000`), not virtual 802.11 Wi-Fi hardware. Inside a VM without USB Wi-Fi passthrough, no wireless interfaces exist to scan local Wi-Fi SSIDs; internet works via Bridged Adapter or NAT Ethernet instead. Wi-Fi scanning requires bare-metal hardware (with supported drivers like `rtw89`) or USB Wi-Fi dongle passthrough.
8. **Live Credentials & `musl` Compatibility:**
   - Each image build creates a random `arxos` password and records it in a mode `0600` credentials file. LightDM requires a password and sudo is password-protected. The installer asks for a fresh password for the installed system.
   - Using `musl libc` instead of `glibc` improves simplicity and surface reduction, but prebuilt third-party `glibc` Linux binaries (proprietary apps, certain AppImages, CUDA toolchains) will not run out of the box without compatibility wrappers.

---

## 6. Building ArxOS from Source

### Option A: Windows 10/11 via WSL2 (Recommended for the Full Live Desktop ISO)

Ensure the Alpine WSL2 environment (e.g., `AlpineBuilder`) has root access and kernel build tools (`gcc`, `make`, `binutils`, `flex`, `bison`, `bc`, `gawk`, `diffutils`, `linux-headers`, `xz`, `openssl`, `openssl-dev`, `gpg`, `perl`, `patch`, `kmod`, `elfutils-dev`), plus `bash`, `wget`, `squashfs-tools`, `xorriso`, `syslinux`, `cpio`, `gzip`, `python3`, and `tar`:

```powershell
# Full build (rootfs + packages + Qwen2.5 0.5B + themes + wallpapers + initramfs + ISO)
wsl -d AlpineBuilder -- bash scripts/wsl_build.sh

# Fast repack (updates scripts, AI files, groups, polkit, initramfs, and ISO without reinstalling apk packages)
wsl -d AlpineBuilder -- bash scripts/wsl_build.sh --repack-only
```

Output is written to:
- `output/arxos-0.1.0-x86_64.iso`
- `output/arxos-0.1.0-x86_64.iso.sha256`
- WSL credentials: `/root/arxos-build/secrets/arxos-live-credentials.txt` inside `AlpineBuilder` (mode `0600`)
- Native/quick build credentials: `output/arxos-live-credentials.txt` (mode `0600`; use `sudo cat` if the build ran as root)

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
4. **Boot Mode:** BIOS and EFI are supported by the hybrid ISO. Enable **EFI** to exercise UEFI boot.
5. **Storage:** Attach `output/arxos-0.1.0-x86_64.iso` to the Optical Drive (IDE or SATA).
6. **Network:**
   - **NAT (default):** Shares host internet automatically (`eth0` + VirtualBox DNS proxy hook `10.0.2.3`).
   - **Bridged Adapter:** Attach to your host's Wi-Fi or Ethernet card so the VM gets a direct router IP on your LAN.
   - *(Note: To see raw Wi-Fi SSIDs inside the VM, attach a physical USB Wi-Fi adapter via **Settings → USB**.)*

### Bare Metal (USB Boot)

1. Verify checksum: `sha256sum -c output/arxos-0.1.0-x86_64.iso.sha256`.
2. Flash `arxos-0.1.0-x86_64.iso` to a USB drive using Rufus (`DD` mode recommended), `dd`, or BalenaEtcher.
3. Boot in BIOS/CSM or UEFI mode.

---

## 8. Using ArxOS Day-to-Day

- **Live Login:** Use username `arxos` and the per-build password saved by the builder. WSL stores it in `/root/arxos-build/secrets/arxos-live-credentials.txt`; native and quick builds store it in `output/arxos-live-credentials.txt`. Root is locked, LightDM shows an authenticated greeter, and sudo asks for the account password.
- **Install to Disk:** Choose **Install ArxOS** in the XFCE applications menu or run `sudo /usr/local/sbin/arxos-install`. It creates a GPT layout and erases the selected disk after an explicit typed confirmation. The installer supports BIOS and UEFI boot and asks you to set a fresh installed-system password.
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
- **Rebuilding the eBPF Monitor in an Existing Alpine Rootfs:**
  ```bash
  # Run as root after the Alpine rootfs has been bootstrapped.
  sudo bash scripts/install_security.sh build/rootfs "$(pwd)"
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
│   ├── install_security.sh         # Compile monitor and enable AppArmor/eBPF OpenRC services in rootfs
│   ├── arxos-install.sh            # Interactive persistent disk installer
│   ├── build_llama_server.sh       # Build pinned upstream llama.cpp without Edge repositories
│   ├── create_efi_boot_image.sh    # Build the ISO's UEFI El Torito image
│   ├── create_live_initramfs.sh    # Build the live initramfs with storage modules
│   ├── configure_live_account.sh   # Generate a unique live password and remove autologin
│   ├── install_live_installer.sh   # Add the installer command and desktop entry
│   ├── init.d/arxos-ebpf-monitor   # OpenRC service for the eBPF monitor
│   ├── setup_wifi.sh               # Interactive CLI wpa_supplicant + DHCP Wi-Fi setup helper
│   └── generate_wallpapers.py      # Procedural 1920x1080 PIL/NumPy wallpaper generator
├── assets/
│   └── wallpapers/                 # 6 dark-themed 1080p wallpapers (midnight, aurora, circuit, mountain, gradient, nebula)
├── security/
│   └── ebpf_monitor.c              # eBPF execve/connect/openat tracepoints + libbpf loader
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
| **December 2026** | **Documentation, Timeline Fix & Final Build** | Completed full architecture documentation (`GUIDE.md`), synchronized `README.md` and `os-release` (`hashtagger01/arxos`), fixed Pango markup escaping in `about_arxos.py`, and built the `1.5G` v0.1.0 ISO. |
