# ArxOS
**A Zero-Bloat, AI-Integrated Custom Linux Distribution**

> **Built by Abhinav Kumar**  
> **Full Guide:** Read [`GUIDE.md`](GUIDE.md) for the complete deep-dive into ArxOS architecture, trade-offs, build pipelines, and usage instructions.

ArxOS is a lightweight, purpose-built Linux distribution designed for minimal attack surface, low latency, and offline integration with local AI models. Based on the Alpine Linux foundation, ArxOS strips away unnecessary background services and telemetry to provide a compact, auditable computing environment.

## Overview

ArxOS is built around three core design goals:
- **Zero-Bloat Architecture:** Boots with minimal required services, keeping boot times fast and memory overhead low.
- **Reduced Attack Surface:** Hardened by default using AppArmor, Kernel Self-Protection Project (KSPP) configurations, and eBPF-based syscall monitoring.
- **Offline AI Runtime:** Includes a local LLM runtime (`llama.cpp`/`ollama`) bound exclusively to a Unix domain socket rather than an exposed network port.

## Architecture

```mermaid
flowchart TB
    subgraph UserSpace["User Space (Alpine Linux / musl libc)"]
        Shell["ash / bash + XFCE 4.18"]
        GUI["GTK3 AI GUI (ai_gui.py) & About Viewer"]
        App["AppArmor-Confined Apps<br/>(Firefox, Nmap, Zenmap, Default)"]
    end

    subgraph IPC["Isolated IPC & Services (OpenRC)"]
        Sock["Unix Domain Socket<br/>(/run/arxos/ai-daemon.sock)"]
        Daemon["ai_daemon.py + llama-server (Offline GGUF)"]
        Audit["security_audit.sh + arxos-ebpf-monitor"]
    end

    subgraph Kernel["Hardened Linux 6.12 LTS Kernel"]
        Sec["KSPP Flags · sysctl Lockdown · AppArmor MAC"]
        EBPF["ebpf_monitor.c (execve, connect, sensitive openat)"]
    end

    GUI & Shell --> Sock --> Daemon
    App & Daemon --> Sec
    Kernel --> EBPF --> Audit
```

## Threat Model & Security Controls

| Threat Vector | Mitigation Implemented | Artifact |
| :--- | :--- | :--- |
| Remote exploitation of local LLM HTTP server | Binds local inference daemon behind Unix domain socket `/run/arxos/ai-daemon.sock` rather than a listening TCP port | [`ai/ai_daemon.py`](ai/ai_daemon.py), `scripts/init.d/arxos-llm` |
| Lateral movement from browser / network recon tools | Enforces Mandatory Access Control profiles restricting filesystem and capability scopes | [`config/apparmor/`](config/apparmor) (`firefox`, `nmap`, `zenmap`, `profile-default`) |
| Credential access (`/etc/shadow`) or `/tmp` payload execution | Streams kernel `execve`, `connect`, and sensitive `openat` syscalls to structured telemetry logs | [`security/ebpf_monitor.c`](security/ebpf_monitor.c) |
| Kernel information leaks & unprivileged BPF/ptrace abuse | Applies KSPP config flags (`KASLR`, module checks) and `kptr_restrict=2`, `yama.ptrace_scope=2`, `unprivileged_bpf_disabled=1` | [`config/kernel.config`](config/kernel.config), [`config/sysctl-hardening.conf`](config/sysctl-hardening.conf) |
| Configuration drift after build or install | Scores active hardening state in terminal or `--json` modes | [`tests/security_audit.sh`](tests/security_audit.sh) |

## Directory Structure

```
custom-linux-distribution/
├── Makefile
├── README.md
├── GUIDE.md
├── NETWORK_FEATURES.md
├── LICENSE
├── Dockerfile
├── .gitattributes
├── .gitignore
├── assets/
│   └── wallpapers/
│       ├── arxos-aurora.png
│       ├── arxos-circuit.png
│       ├── arxos-gradient.png
│       ├── arxos-midnight.png
│       ├── arxos-mountain.png
│       └── arxos-nebula.png
├── config/
│   ├── kernel.config
│   ├── sysctl-hardening.conf
│   └── apparmor/
│       ├── profile-default
│       ├── firefox
│       ├── nmap
│       └── zenmap
├── scripts/
│   ├── build_kernel.sh
│   ├── bootstrap_rootfs.sh
│   ├── create_iso.sh
│   ├── quick_iso.sh
│   ├── wsl_build.sh
│   ├── install_security.sh
│   ├── arxos-install.sh
│   ├── build_llama_server.sh
│   ├── create_efi_boot_image.sh
│   ├── create_live_initramfs.sh
│   ├── configure_live_account.sh
│   ├── install_live_installer.sh
│   ├── init.d/
│   │   └── arxos-ebpf-monitor
│   ├── setup_wifi.sh
│   └── generate_wallpapers.py
├── security/
│   └── ebpf_monitor.c
├── ai/
│   ├── ai_daemon.py
│   ├── ai_gui.py
│   ├── about_arxos.py
│   └── cli_assistant.sh
└── tests/
    └── security_audit.sh
```

## Prerequisites

To build ArxOS from source, the build host must have the following dependencies installed:

- **Compiler & Build Tools:** `gcc`, `g++`, `make`, `binutils`, `flex`, `bison`, `bc`, `gawk`, `diffutils`, `perl`, `patch`
- **Kernel Build:** `libelf-dev` (or `elfutils-libelf-devel`), `linux-libc-dev` (or Alpine `linux-headers`), `openssl`, `libssl-dev`
- **ISO & Filesystem Utilities:** `xorriso`, `squashfs-tools` (provides `mksquashfs`), `dosfstools`, `mtools`, `cpio`, `kmod`
- **Bootloader Components:** `syslinux`, `grub` (for hybrid EFI/BIOS boot)
- **Scripting & Automation:** `python3`, `bash`
- **Other Utilities:** `curl`, `wget`, `tar`, `gzip`, `xz-utils`, `gpg`, `python3`

On an Alpine or Ubuntu build host, these can typically be installed via the system package manager.

## Build Instructions

ArxOS uses a top-level Makefile to orchestrate the build process.

1. **Clone the repository:**
   ```bash
   git clone https://github.com/hashtagger01/arxos.git
   cd arxos
   ```

2. **Build the complete system (Kernel, Rootfs, and ISO):**
   ```bash
   make all
   ```

3. **Individual Build Targets:**
   - Compile the Linux kernel:
     ```bash
     make kernel
     ```
   - Bootstrap the base root filesystem:
     ```bash
     make rootfs
     ```
   - Generate the hybrid bootable ISO image (requires kernel and rootfs):
     ```bash
     make iso
     ```

4. **Run Security Audits:**
   ```bash
   make test
   ```

5. **Clean Build Artifacts:**
   ```bash
   make clean
   ```

## Network Usage

### Wired Connection
The system automatically configures wired connections via DHCP on boot. If using a virtual machine, ensure the network adapter is set to "Bridged" or "NAT" mode.

### Wireless Connection
To connect to WiFi networks after boot:
```bash
sudo setup-wifi
```
Follow the prompts to enter your SSID and password.

### Testing Connectivity
```bash
# Check IP address
ip addr show

# Test DNS resolution
ping -c 3 google.com

# Use Nmap for network scanning (CLI)
nmap -sS <target_ip>

# Use Zenmap for network scanning (GUI)
zenmap

# Launch Firefox
firefox
```

## Security Hardening Summary

ArxOS incorporates several security enhancements to protect against modern threats:
- **AppArmor MAC:** Mandatory Access Control profiles strictly define what resources applications can access.
- **KSPP Configuration:** The Linux kernel is compiled with hardening options recommended by the Kernel Self-Protection Project, mitigating various classes of kernel vulnerabilities.
- **eBPF Syscall Monitoring:** The build compiles a monitor into each Alpine rootfs and enables its OpenRC service to log `execve`, `connect`, and sensitive-file `openat` events at boot.
- **musl libc:** Utilizes the lightweight and secure musl C library, avoiding complexities found in glibc.

## AI Integration Overview

The distribution includes a native AI runtime designed for offline, secure inference without relying on external cloud services.
- **Engine:** Powered by `llama.cpp` or `ollama`.
- **Interface:** Exposed locally via a Unix domain socket, ensuring that inter-process communication remains secure and inaccessible from the external network by default.
- **Use Cases:** Log analysis, intelligent shell assistance, and embedded automation, all executing within strict AppArmor profiles.

## Network & Tools

ArxOS includes essential networking and security tools while maintaining a lightweight footprint:
- **Mozilla Firefox:** Modern web browser with AppArmor-constrained profile for secure browsing
- **Nmap:** Network scanning and reconnaissance tool (similar to Kali Linux) with restricted permissions
- **Zenmap:** GUI frontend for Nmap with graphical network scanning interface
- **Internet Connectivity:** Automatic DHCP configuration via dhcpcd with DNS resolution support
- **Network Services:** Configured for both wired (eth0) and wireless (wpa_supplicant) connections
- **WiFi Setup:** Use `sudo setup-wifi` command to configure wireless networks interactively
- **Security:** All network tools run under strict AppArmor profiles to prevent unauthorized access

## Key Metrics

| Metric | Observed / Target | Notes |
| :--- | :--- | :--- |
| **Boot Time** | < 3 seconds (target) | Fast OpenRC + BusyBox initramfs boot |
| **RAM Usage** | < 350 MB idle (base desktop) | Increases when `llama-server` serves inference queries |
| **ISO Footprint** | ~1.5 GB (WSL full AI ISO) / < 900 MB (slim) | Full live build includes XFCE 4.18, Firefox ESR, `linux-firmware`, and Qwen2.5 0.5B GGUF (`1.4 GB` SquashFS) |
| **Background Processes** | ~25 | Lean OpenRC service tree |
| **Telemetry** | Zero | Offline-first local AI over `/run/arxos/ai-daemon.sock` |

## Advantages, Uniqueness & Trade-offs

- **Advantages:** 100% offline local AI inference via Unix domain socket, Alpine/musl/OpenRC minimalism, writable OverlayFS live environment, KSPP/sysctl/AppArmor/eBPF hardening artifacts, and reproducible WSL2/Docker/Linux builds.
- **Uniqueness:** Treats local LLM inference as an OpenRC-managed OS service (`arxos-llm` + `arxos-ai`) integrated with both CLI (`ai`) and GTK3 GUI (`arxos-ai-gui`), paired with a built-in **About ArxOS** provenance/timeline viewer (`about-arxos`).
- **Known Limitations:** Live sessions remain ephemeral in RAM; use **Install ArxOS** or `sudo /usr/local/sbin/arxos-install` for a persistent disk installation. The installer erases the selected whole disk after typed confirmation. VirtualBox needs USB passthrough or bare-metal hardware for raw Wi-Fi scanning. `quick_iso.sh` still uses Alpine's prebuilt `linux-lts`; the WSL full build and `make all` compile `config/kernel.config`. AppArmor and eBPF still depend on the selected kernel providing their required support.

See [`GUIDE.md`](GUIDE.md) for the complete architectural breakdown and honest engineering analysis.

## Contributing

We welcome contributions to ArxOS. Please review the following guidelines before submitting a pull request:
1. Ensure all new scripts are POSIX compliant where possible, or explicitly require bash.
2. Maintain the zero-bloat philosophy; justify any new dependencies.
3. Run `make test` to verify security profiles and system integrity before submitting changes.
4. Update documentation for any architectural modifications.

## Author

**Abhinav Kumar** — B.Tech CSE (Cybersecurity), Quantum University
- GitHub: [github.com/hashtagger01](https://github.com/hashtagger01)
- Portfolio: [abhinav-cyber-portfolio.vercel.app](https://abhinav-cyber-portfolio.vercel.app)

## License

ArxOS is licensed under the GNU General Public License v3.0 (GPLv3). See the [LICENSE](LICENSE) file for complete details.

Copyright © 2026 Abhinav Kumar. All rights reserved.
