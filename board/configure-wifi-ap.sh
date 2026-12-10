#!/bin/bash
# Run ON the PYNQ board:  sudo ./configure-wifi-ap.sh <SSID> [passphrase-file] [channel] [iface] [subnet-prefix]
# Turns this board's USB WiFi adapter into a WPA2 access point so other boards can join it directly
# (board-to-board link, no other infrastructure). Uses hostapd via its ifupdown hook and dnsmasq for DHCP.
#   * Static address <subnet-prefix>.1/24 on the AP (default 10.42.0.1), DHCP pool .10-.50 for clients.
#   * Clients get NO default route and NO DNS from this link, so their Ethernet/home-WiFi routing is untouched.
#   * dnsmasq runs DHCP-only (port=0): on PYNQ, systemd-resolved already owns port 53.
#   * Default channel 1: the world regulatory domain (no regulatory.db at boot) makes channels 12-14 and also
#     10-11 passive-scan/no-IR, where an AP may not start.
# Needs: hostapd dnsmasq (apt), an adapter whose driver offers AP mode (`iw list` -> "Supported interface modes: AP").
set -euo pipefail
ssid="${1:?usage: $0 <SSID> [passphrase-file] [channel] [iface] [subnet-prefix]}"
pwfile="${2:-/home/xilinx/.wifi_link_password}"
chan="${3:-1}"; iface="${4:-wlan0}"; net="${5:-10.42.0}"
pass=$(tr -d '\r\n' < "$pwfile")
[ ${#pass} -ge 8 ] && [ ${#pass} -le 63 ] || { echo "ERROR: passphrase must be 8-63 characters"; exit 1; }
for p in hostapd dnsmasq; do dpkg -s $p >/dev/null 2>&1 || DEBIAN_FRONTEND=noninteractive apt-get install -y $p >/dev/null; done
phy=$(iw dev "$iface" info 2>/dev/null | awk '/wiphy/ {print "phy"$2}')
[ -n "$phy" ] && ! iw phy "$phy" info | sed -n '/Supported interface modes/,/Band/p' | grep -q '\* AP$' && { echo "ERROR: $iface driver has no AP mode"; exit 1; }

umask 077
mkdir -p /etc/hostapd
cat > /etc/hostapd/wifi-link-$iface.conf <<CFG
interface=$iface
driver=nl80211
ssid=$ssid
hw_mode=g
channel=$chan
ieee80211n=1
wmm_enabled=1
auth_algs=1
wpa=2
wpa_key_mgmt=WPA-PSK
rsn_pairwise=CCMP
wpa_passphrase=$pass
CFG
chmod 600 /etc/hostapd/wifi-link-$iface.conf

cat > /etc/network/interfaces.d/$iface <<CFG
allow-hotplug $iface
iface $iface inet static
    address $net.1/24
    hostapd /etc/hostapd/wifi-link-$iface.conf
    # dnsmasq binds its DHCP socket to the interface's device; a re-plugged/re-probed adapter is a new device,
    # so restart it (without blocking ifup) every time the AP interface comes up
    post-up systemctl restart --no-block dnsmasq || true
CFG
chmod 600 /etc/network/interfaces.d/$iface

umask 022
cat > /etc/dnsmasq.d/wifi-link-ap.conf <<CFG
# board-to-board WiFi link: DHCP only (port=0 disables DNS; systemd-resolved owns :53 on PYNQ)
port=0
interface=$iface
bind-dynamic
dhcp-range=$net.10,$net.50,255.255.255.0,12h
# no default gateway and no DNS server for link clients
dhcp-option=3
dhcp-option=6
CFG
systemctl enable dnsmasq >/dev/null 2>&1 || true
echo "wrote /etc/hostapd/wifi-link-$iface.conf, /etc/network/interfaces.d/$iface, /etc/dnsmasq.d/wifi-link-ap.conf"

# Bring the interface down/up through systemd's ifup@<iface>.service (the unit udev hotplug uses), never with
# a bare ifup: the unit is bound to the network device, so when the adapter is unplugged or re-probed systemd
# runs ifdown. A bare ifup leaves ifupdown state "configured" after the device vanishes, and the next hotplug
# ifup is refused ("already configured"), leaving the new device unconfigured.
systemctl stop "ifup@$iface.service" 2>/dev/null || true
ifdown --force "$iface" >/dev/null 2>&1 || true
pkill -f "^/usr/sbin/hostapd .*wifi-link-$iface" 2>/dev/null || true
pkill -f "^/sbin/wpa_supplicant .*-i $iface" 2>/dev/null || true
# forget leases from a previous network: dhclient would otherwise fall back to an old recorded lease and
# "validate" it by pinging that network's gateway, which can succeed over eth0
rm -f "/var/lib/dhcp/dhclient.$iface.leases"
ip addr flush dev "$iface" 2>/dev/null || true
systemctl start "ifup@$iface.service" || true
# ifup@ is Type=simple: "systemctl start" returns once ifup is launched, so wait for it to finish (max 90 s)
for i in $(seq 1 90); do case "$(systemctl show -p SubState --value "ifup@$iface.service")" in exited|failed|dead) break;; esac; sleep 1; done
systemctl restart dnsmasq
sleep 2
echo "--- state:"
ip -br -4 addr show "$iface"
iw dev "$iface" info | grep -E "type|channel|txpower"
echo "hostapd: $(pgrep -f "hostapd.*wifi-link-$iface" >/dev/null && echo running || echo NOT running)   dnsmasq: $(systemctl is-active dnsmasq)"
