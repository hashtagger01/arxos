# Network & Tools Features - ArxOS

## Summary of Changes

This document describes the network and security tool additions to ArxOS, including Mozilla Firefox web browser, Nmap network scanner with Zenmap GUI, and automatic internet connectivity.

## Added Packages

### Web Browser
- **Mozilla Firefox**: Modern, secure web browser with AppArmor profile confinement
  - Profile: `/etc/apparmor.d/firefox`
  - Permissions: Network access, graphics (Wayland/X11), home directory access for config/cache
  - Denied: Dangerous capabilities, kernel access, mounting operations

### Network Security Tools
- **Nmap**: Network scanning and reconnaissance tool (Kali Linux-style)
  - Profile: `/etc/apparmor.d/nmap`
  - Permissions: Network raw/udp/tcp sockets, file output
  - Denied: System administration capabilities, kernel access

- **Zenmap**: Graphical frontend for Nmap (GUI)
  - Profile: `/etc/apparmor.d/zenmap`
  - Permissions: Network access, Python/GTK libraries, user home directory
  - Denied: System administration capabilities, kernel access
  - Features: Visual network scanning, profile management, result visualization

### Network Services
- **dhcpcd**: DHCP client for automatic IP configuration
- **wpa_supplicant**: WPA/WPA2 wireless authentication
- **wireless-tools**: Basic wireless network tools
- **dnsmasq**: Lightweight DNS forwarder and DHCP server
- **dhclient**: Alternative DHCP client

## Configuration Changes

### Network Configuration Files
1. **`/etc/dhcpcd.conf`**: Automatic DHCP configuration
   - Hostname assignment
   - DNS servers
   - SLAAC privacy for IPv6

2. **`/etc/network/interfaces`**: Network interface definitions
   - Loopback interface
   - eth0 with DHCP (wired)

3. **`/etc/resolv.conf.head`**: DNS server configuration
   - Google DNS: 8.8.8.8, 8.8.4.4
   - Cloudflare DNS: 1.1.1.1

### OpenRC Services
Added `dhcpcd` to default runlevel for automatic network configuration on boot.

## New Scripts

### `setup_wifi.sh`
Interactive WiFi configuration helper:
- Location: `/usr/local/bin/setup-wifi`
- Usage: `sudo setup-wifi`
- Features:
  - Auto-detects wireless interface
  - Prompts for SSID and password
  - Generates wpa_supplicant configuration
  - Starts wpa_supplicant and requests DHCP

## Security Profiles

### Firefox AppArmor Profile
Located at: `config/apparmor/firefox`

**Allowances:**
- Network access (inet/inet6 stream/dgram)
- Firefox binary and library execution
- User home directory for config/cache
- Graphics subsystem access (Wayland/X11, DRI)
- Download directories

**Denials:**
- sys_admin, sys_rawio, sys_module, sys_ptrace capabilities
- Mount/umount operations
- Kernel memory access (/proc/kcore, /proc/kallsyms)
- Firmware access

### Nmap AppArmor Profile
Located at: `config/apparmor/nmap`

**Allowances:**
- All network socket types (raw, packet, stream, dgram)
- Nmap binary and script execution
- Output file creation
- Configuration file reading

**Denials:**
- System administration capabilities
- Kernel memory access
- Mount operations

### Zenmap AppArmor Profile
Located at: `config/apparmor/zenmap`

**Allowances:**
- All network socket types (raw, packet, stream, dgram)
- Zenmap and Nmap binary execution
- Python/GTK libraries access
- User home directory for config/cache
- Graphics subsystem access (Wayland/X11, DRI)
- Output file creation

**Denials:**
- System administration capabilities
- Kernel memory access
- Mount operations

## Build System Updates

### Modified Scripts
1. **`bootstrap_rootfs.sh`**
   - Added Firefox, Nmap, Zenmap, network packages to apk install
   - Added py3-gobject3 for Python GUI support
   - Added dhcpcd to OpenRC services
   - Added network configuration files
   - Added WiFi setup helper installation

2. **`quick_iso.sh`**
   - Added Firefox, Nmap, Zenmap, network packages to apk install
   - Added py3-gobject3 for Python GUI support
   - Added dhcpcd to OpenRC services
   - Added network configuration files
   - Added AI GUI copy
   - Added WiFi setup helper installation

## Usage Examples

### Starting Firefox
```bash
firefox
```

### Using Nmap (CLI)
```bash
# Scan a host
nmap -sS 192.168.1.1

# Scan a network range
nmap -sn 192.168.1.0/24

# Service version detection
nmap -sV 192.168.1.100
```

### Using Zenmap (GUI)
```bash
# Launch Zenmap graphical interface
zenmap
```

Zenmap provides:
- Visual network scanning interface
- Profile management (Intense scan, Quick scan, etc.)
- Result visualization with topology maps
- Saved scan profiles
- Comparison of scan results

### WiFi Setup
```bash
sudo setup-wifi
```

### Manual Network Configuration
```bash
# Request DHCP
sudo dhcpcd eth0

# Check connection
ip addr show
ping -c 3 8.8.8.8
```

## Updated Metrics

| Metric | Previous Target | New Target | Reason |
|--------|----------------|-------------|--------|
| RAM Usage | < 200 MB | < 350 MB | Firefox, Zenmap (Python/GTK) overhead |
| Disk Footprint | < 500 MB | < 900 MB | Firefox, Nmap, Zenmap, network tools |
| Background Processes | ~23 | ~25 | dhcpcd service |

## Security Considerations

1. **AppArmor Confinement**: Both Firefox and Nmap run under strict AppArmor profiles
2. **Network Exposure**: Network tools have necessary permissions but are confined
3. **Firefox Profile**: Allows web browsing but denies system-level access
4. **Nmap Profile**: Allows network scanning but denies privilege escalation
5. **DNS Servers**: Uses public DNS (Google, Cloudflare) for reliability

## Testing

After building the ISO, verify:
1. Boot the system
2. Check network auto-configuration: `ip addr show`
3. Test connectivity: `ping -c 3 google.com`
4. Launch Firefox: `firefox`
5. Run Nmap (CLI): `nmap -sS localhost`
6. Launch Zenmap (GUI): `zenmap`
7. Test WiFi setup (if wireless adapter present): `sudo setup-wifi`

## Notes

- Firefox is installed from Alpine's community repository
- Nmap provides network reconnaissance capabilities similar to Kali Linux
- All network tools respect the zero-bloat philosophy - only essential tools included
- AppArmor profiles ensure tools can perform their functions without compromising system security
