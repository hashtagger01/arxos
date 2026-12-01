#!/usr/bin/env bash
# ==============================================================================
# Script Name: setup_wifi.sh
# Description: Helper script to configure WiFi on ArxOS
# Usage:       sudo ./setup_wifi.sh
# ==============================================================================

set -euo pipefail

# Check if running as root
if [ "$(id -u)" -ne 0 ]; then
    echo "This script must be run as root (use sudo)."
    exit 1
fi

echo "ArxOS WiFi Configuration Helper"
echo "================================"
echo ""

# Check for wireless interface
WIFI_INTERFACE=$(iw dev | awk '/Interface/{print $2}' | head -n1)

if [ -z "$WIFI_INTERFACE" ]; then
    echo "Error: No wireless interface found."
    echo "Available network interfaces:"
    ip link show
    exit 1
fi

echo "Found wireless interface: $WIFI_INTERFACE"
echo ""

# Get SSID
read -p "Enter WiFi SSID (network name): " SSID

if [ -z "$SSID" ]; then
    echo "Error: SSID cannot be empty."
    exit 1
fi

# Get password
read -s -p "Enter WiFi password: " PASSWORD
echo ""

if [ -z "$PASSWORD" ]; then
    echo "Error: Password cannot be empty."
    exit 1
fi

# Generate wpa_supplicant configuration
WPA_CONF="/etc/wpa_supplicant/wpa_supplicant-$WIFI_INTERFACE.conf"

echo "Generating wpa_supplicant configuration..."
wpa_passphrase "$SSID" "$PASSWORD" > "$WPA_CONF"

# Start wpa_supplicant
echo "Starting wpa_supplicant on $WIFI_INTERFACE..."
killall wpa_supplicant 2>/dev/null || true
wpa_supplicant -B -i "$WIFI_INTERFACE" -c "$WPA_CONF"

# Wait for connection
echo "Waiting for connection..."
sleep 5

# Request IP via DHCP
echo "Requesting IP address via DHCP..."
dhcpcd "$WIFI_INTERFACE"

echo ""
echo "WiFi configuration complete!"
echo "Check connection status with: ip addr show $WIFI_INTERFACE"
echo "Test connectivity with: ping -c 3 8.8.8.8"
