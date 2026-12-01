#!/usr/bin/env python3
"""
About ArxOS — System information and project credits dialog.
Author: Abhinav Kumar
License: GPLv3
"""

import html
import os
import subprocess
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk, GdkPixbuf, Pango  # noqa: E402


def cmd(args):
    """Run a command and return stripped stdout, or fallback."""
    try:
        return subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=5).decode().strip()
    except Exception:
        return "Unknown"


def get_system_info():
    """Gather live system information."""
    info = {}
    info['kernel'] = cmd(['uname', '-r'])
    info['arch'] = cmd(['uname', '-m'])
    info['hostname'] = cmd(['hostname'])
    info['uptime'] = cmd(['uptime', '-p'])

    # CPU
    try:
        with open('/proc/cpuinfo') as f:
            for line in f:
                if line.startswith('model name'):
                    info['cpu'] = line.split(':', 1)[1].strip()
                    break
    except Exception:
        info['cpu'] = 'Unknown'

    # CPU count
    info['cpu_count'] = str(os.cpu_count() or 'Unknown')

    # Memory
    try:
        with open('/proc/meminfo') as f:
            for line in f:
                if line.startswith('MemTotal'):
                    kb = int(line.split()[1])
                    info['memory'] = f"{kb / 1024 / 1024:.1f} GiB"
                    break
    except Exception:
        info['memory'] = 'Unknown'

    # os-release
    info['pretty_name'] = 'ArxOS v0.1.0'
    try:
        with open('/etc/os-release') as f:
            for line in f:
                if line.startswith('PRETTY_NAME='):
                    info['pretty_name'] = line.split('=', 1)[1].strip().strip('"')
                    break
    except Exception:
        pass

    return info


class AboutArxOS(Gtk.Window):
    """Main About ArxOS window with tabs."""

    def __init__(self):
        super().__init__(title="About ArxOS")
        self.set_default_size(580, 520)
        self.set_position(Gtk.WindowPosition.CENTER)
        self.set_border_width(10)

        notebook = Gtk.Notebook()
        self.add(notebook)

        notebook.append_page(self._build_system_tab(), Gtk.Label(label="System"))
        notebook.append_page(self._build_about_tab(), Gtk.Label(label="About"))
        notebook.append_page(self._build_credits_tab(), Gtk.Label(label="Credits"))
        notebook.append_page(self._build_timeline_tab(), Gtk.Label(label="Timeline"))
        notebook.append_page(self._build_license_tab(), Gtk.Label(label="License"))

    def _build_system_tab(self):
        """System information tab — mirrors XFCE's System tab."""
        info = get_system_info()
        grid = Gtk.Grid(column_spacing=16, row_spacing=8)
        grid.set_margin_top(20)
        grid.set_margin_start(20)
        grid.set_margin_end(20)

        # ArxOS logo area (text-based)
        logo_label = Gtk.Label()
        logo_label.set_markup(
            '<span size="xx-large" weight="bold" foreground="#3498db">ArxOS</span>\n'
            '<span size="large">v0.1.0</span>'
        )
        logo_label.set_justify(Gtk.Justification.CENTER)
        grid.attach(logo_label, 0, 0, 2, 1)

        row = 2
        fields = [
            ("Device", info.get('hostname', 'arxos')),
            ("OS Name", info.get('pretty_name', 'ArxOS v0.1.0')),
            ("OS Type", "64-bit" if '64' in info.get('arch', '') else "32-bit"),
            ("Distributor", "ArxOS (Built on Alpine Linux)"),
            ("", ""),
            ("Kernel Version", info.get('kernel', 'Unknown')),
            ("Architecture", info.get('arch', 'Unknown')),
            ("CPU", info.get('cpu', 'Unknown')),
            ("CPU Cores", info.get('cpu_count', 'Unknown')),
            ("Memory", info.get('memory', 'Unknown')),
            ("Uptime", info.get('uptime', 'Unknown')),
        ]
        for label_text, value_text in fields:
            if not label_text:
                row += 1
                continue
            label = Gtk.Label(label=label_text)
            label.set_halign(Gtk.Align.END)
            label.set_markup(f'<b>{label_text}</b>')
            value = Gtk.Label(label=value_text)
            value.set_halign(Gtk.Align.START)
            value.set_selectable(True)
            grid.attach(label, 0, row, 1, 1)
            grid.attach(value, 1, row, 1, 1)
            row += 1

        scrolled = Gtk.ScrolledWindow()
        scrolled.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scrolled.add(grid)
        return scrolled

    def _build_about_tab(self):
        """About tab — project description."""
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        box.set_margin_top(20)
        box.set_margin_start(20)
        box.set_margin_end(20)
        box.set_margin_bottom(20)

        title = Gtk.Label()
        title.set_markup(
            '<span size="xx-large" weight="bold">ArxOS</span>\n'
            '<span size="large" foreground="#888888">A Zero-Bloat, AI-Integrated Linux Distribution</span>'
        )
        title.set_justify(Gtk.Justification.CENTER)
        box.pack_start(title, False, False, 0)

        sep = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
        box.pack_start(sep, False, False, 5)

        desc = Gtk.Label()
        desc.set_markup(
            "ArxOS is a lightweight, purpose-built Linux distribution designed for "
            "minimal attack surface, ultra-low latency, and seamless integration "
            "with local AI models.\n\n"
            "Built on the Alpine Linux foundation, ArxOS strips away unnecessary "
            "background services, telemetry, and bloated components to deliver a "
            "pure, high-performance computing environment.\n\n"
            "<b>Key Features:</b>\n"
            "  • Zero-Bloat Architecture — boots with minimal services\n"
            "  • KSPP Kernel Hardening — reduced attack surface\n"
            "  • AppArmor MAC Profiles — mandatory access control\n"
            "  • eBPF Syscall Monitoring — real-time anomaly detection\n"
            "  • Built-in AI Runtime — local LLM inference via llama.cpp\n"
            "  • musl libc — lightweight, secure C library\n"
            "  • Zero Telemetry — absolutely no tracking"
        )
        desc.set_line_wrap(True)
        desc.set_max_width_chars(60)
        desc.set_xalign(0)
        box.pack_start(desc, True, True, 0)

        url = Gtk.LinkButton.new_with_label(
            "https://github.com/hashtagger01/arxos",
            "ArxOS on GitHub"
        )
        box.pack_start(url, False, False, 0)

        scrolled = Gtk.ScrolledWindow()
        scrolled.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scrolled.add(box)
        return scrolled

    def _build_credits_tab(self):
        """Credits tab — who built ArxOS."""
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.set_margin_top(20)
        box.set_margin_start(20)
        box.set_margin_end(20)
        box.set_margin_bottom(20)

        # Creator section
        creator_header = Gtk.Label()
        creator_header.set_markup('<b>Created by</b>')
        creator_header.set_halign(Gtk.Align.START)
        box.pack_start(creator_header, False, False, 0)

        creator = Gtk.Label()
        creator.set_markup(
            '    <b>Abhinav Kumar</b> — Principal Systems Engineer\n'
            '    Creator, Lead Developer, and Systems Architect\n'
            '    <a href="https://github.com/hashtagger01">github.com/hashtagger01</a>'
        )
        creator.set_halign(Gtk.Align.START)
        creator.set_line_wrap(True)
        box.pack_start(creator, False, False, 0)

        sep1 = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
        box.pack_start(sep1, False, False, 8)

        # Roles section
        roles_header = Gtk.Label()
        roles_header.set_markup('<b>Roles &amp; Contributions</b>')
        roles_header.set_halign(Gtk.Align.START)
        box.pack_start(roles_header, False, False, 0)

        roles = Gtk.Label()
        roles.set_markup(
            '    <b>Abhinav Kumar</b>\n'
            '      • Kernel configuration &amp; KSPP hardening\n'
            '      • Security architecture (AppArmor, eBPF, sysctl)\n'
            '      • AI integration layer (daemon, CLI, GUI)\n'
            '      • Build system &amp; ISO toolchain\n'
            '      • Desktop environment customization\n'
            '      • Network stack &amp; WiFi configuration\n'
            '      • Documentation &amp; project management'
        )
        roles.set_halign(Gtk.Align.START)
        roles.set_line_wrap(True)
        box.pack_start(roles, False, False, 0)

        sep2 = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
        box.pack_start(sep2, False, False, 8)

        # Upstream acknowledgments
        upstream_header = Gtk.Label()
        upstream_header.set_markup('<b>Built with open-source components from</b>')
        upstream_header.set_halign(Gtk.Align.START)
        box.pack_start(upstream_header, False, False, 0)

        upstream = Gtk.Label()
        upstream.set_markup(
            '    • <b>Alpine Linux</b> — Base system, package manager (apk)\n'
            '    • <b>Linux Kernel</b> — Kernel 6.12 LTS\n'
            '    • <b>XFCE</b> — Desktop environment\n'
            '    • <b>musl libc</b> — C standard library\n'
            '    • <b>BusyBox</b> — Core utilities\n'
            '    • <b>OpenRC</b> — Init system\n'
            '    • <b>llama.cpp</b> — Local LLM inference engine\n'
            '    • <b>Mozilla Firefox</b> — Web browser\n'
            '    • <b>NetworkManager</b> — Network management'
        )
        upstream.set_halign(Gtk.Align.START)
        upstream.set_line_wrap(True)
        box.pack_start(upstream, False, False, 0)

        scrolled = Gtk.ScrolledWindow()
        scrolled.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scrolled.add(box)
        return scrolled

    def _build_timeline_tab(self):
        """Development timeline tab."""
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        box.set_margin_top(20)
        box.set_margin_start(20)
        box.set_margin_end(20)
        box.set_margin_bottom(20)

        title = Gtk.Label()
        title.set_markup('<b>ArxOS Development Timeline</b>')
        title.set_halign(Gtk.Align.START)
        box.pack_start(title, False, False, 0)

        sep = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
        box.pack_start(sep, False, False, 4)

        # NOTE: Keep this timeline updated with every OS change.
        # Add new entries at the END of this list (newest last).
        timeline_entries = [
            ("September 2026", "Project Genesis",
             "• Project concept and architecture design\n"
             "• Initial directory structure and build system\n"
             "• KSPP-hardened kernel configuration\n"
             "• AppArmor MAC profiles authored\n"
             "• eBPF syscall monitor (CO-RE) written\n"
             "• AI daemon (asyncio Unix socket server) developed\n"
             "• CLI assistant wrapper created\n"
             "• Makefile + Dockerfile + all build scripts\n"
             "• First successful ISO build (664 MB)"),

            ("Early October 2026", "Debugging & Hardening",
             "• 28 bug fixes across 7 scripts and 3 source files\n"
             "• ShellCheck + Python lint: all clean\n"
             "• CRLF line ending fixes (Windows/WSL compat)\n"
             "• dinit → OpenRC init system alignment\n"
             "• Security audit script expanded (+6 sysctl checks)\n"
             "• Cross-file consistency verified"),

            ("Mid October 2026", "First Boot Attempt",
             "• VirtualBox VM created and tested\n"
             "• Kernel panic #1: 'No working init found'\n"
             "   → Fixed: CRLF in initramfs /init shebang\n"
             "• Kernel panic #2: 'init failed (error -2)'\n"
             "   → Fixed: Missing musl libc dynamic linker\n"
             "• Added storage drivers (ata_piix, ahci) to initramfs\n"
             "• Successful boot to initramfs shell"),

            ("Late October 2026", "Desktop & Integration",
             "• Full XFCE desktop environment integrated\n"
             "• LightDM display manager with autologin\n"
             "• NetworkManager + WiFi support\n"
             "• Qwen 2.5 0.5B AI model bundled\n"
             "• AI GUI chat application added\n"
             "• Camera, volume control, file manager configured\n"
             "• OverlayFS for writable live filesystem\n"
             "• Firefox ESR web browser integrated\n"
             "• GTK themes (Greybird, Numix, Adw-GTK3)\n"
             "• 6 custom ArxOS wallpapers generated\n"
             "• Full branding: os-release, MOTD, boot banner\n"
             "• Polkit + networking permissions fixed\n"
             "• About ArxOS application created\n"
             "• ArxOS v0.1.0 'Genesis' released"),

            ("November 2026", "Networking & Maintenance",
             "• Development timeline now auto-updated with every change\n"
             "• Timeline tracking policy established\n"
             "• NetworkManager wired connection made interface-agnostic\n"
             "• Added fallback DNS servers (8.8.8.8, 1.1.1.1)\n"
             "• Removed hardcoded eth0 interface name for broader compatibility\n"
             "• Project status review and documentation refresh"),

            ("December 2026", "Documentation, Timeline Fix & Final Build",
             "• Authored complete ArxOS engineering & user guide (GUIDE.md)\n"
             "• Synchronized README.md, os-release, and author GitHub links\n"
             "• Fixed Pango markup escaping in About ArxOS timeline phase headers\n"
             "• Prepared clean Git release commit and built final ArxOS v0.1.0 ISO"),
        ]

        for date, phase, details in timeline_entries:
            date_label = Gtk.Label()
            safe_date = html.escape(date)
            safe_phase = html.escape(phase)
            date_label.set_markup(
                f'<b><span foreground="#3498db">{safe_date}</span></b>  —  <b>{safe_phase}</b>'
            )
            date_label.set_halign(Gtk.Align.START)
            box.pack_start(date_label, False, False, 2)

            detail_label = Gtk.Label(label=details)
            detail_label.set_halign(Gtk.Align.START)
            detail_label.set_margin_start(20)
            detail_label.set_line_wrap(True)
            detail_label.set_max_width_chars(55)
            box.pack_start(detail_label, False, False, 0)

            timeline_sep = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
            box.pack_start(timeline_sep, False, False, 4)

        scrolled = Gtk.ScrolledWindow()
        scrolled.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scrolled.add(box)
        return scrolled

    def _build_license_tab(self):
        """License information tab."""
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.set_margin_top(20)
        box.set_margin_start(20)
        box.set_margin_end(20)
        box.set_margin_bottom(20)

        header = Gtk.Label()
        header.set_markup(
            '<b>ArxOS — Custom Linux Distribution</b>\n'
            'Copyright © 2026 Abhinav Kumar\n'
        )
        header.set_halign(Gtk.Align.START)
        box.pack_start(header, False, False, 0)

        license_text = (
            "This program is free software: you can redistribute it and/or modify "
            "it under the terms of the GNU General Public License as published by "
            "the Free Software Foundation, either version 3 of the License, or "
            "(at your option) any later version.\n\n"
            "This program is distributed in the hope that it will be useful, "
            "but WITHOUT ANY WARRANTY; without even the implied warranty of "
            "MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the "
            "GNU General Public License for more details.\n\n"
            "You should have received a copy of the GNU General Public License "
            "along with this program. If not, see https://www.gnu.org/licenses/."
        )
        license_label = Gtk.Label(label=license_text)
        license_label.set_line_wrap(True)
        license_label.set_max_width_chars(60)
        license_label.set_halign(Gtk.Align.START)
        box.pack_start(license_label, True, True, 0)

        buttons = Gtk.Box(spacing=8)
        for name in ["GPL v3"]:
            btn = Gtk.Button(label=name)
            btn.connect("clicked", lambda b: subprocess.Popen(
                ["firefox-esr", "https://www.gnu.org/licenses/gpl-3.0.en.html"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            ))
            buttons.pack_start(btn, False, False, 0)
        box.pack_start(buttons, False, False, 0)

        scrolled = Gtk.ScrolledWindow()
        scrolled.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scrolled.add(box)
        return scrolled


def main():
    win = AboutArxOS()
    win.connect("destroy", Gtk.main_quit)
    win.show_all()
    Gtk.main()


if __name__ == "__main__":
    main()
