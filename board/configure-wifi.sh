#!/bin/bash
# Run ON the PYNQ board:  sudo ./configure-wifi.sh <SSID> [password-file] [interface]
# Writes /etc/network/interfaces.d/<interface> in the same ifupdown + wpa_supplicant format that PYNQ's own
# pynq.lib.wifi.Wifi class uses, so the two stay compatible. The passphrase is read from a file and stored
# only as the WPA PSK hash (wpa_passphrase), never echoed. 'allow-hotplug' means the interface comes up by
# itself whenever the adapter is present (at boot or on hot-plug) without delaying boot if it is absent.
set -euo pipefail
ssid="${1:?usage: $0 <SSID> [password-file] [interface]}"
pwfile="${2:-/home/xilinx/.wifi_password}"
iface="${3:-wlan0}"
pass=$(tr -d '\r\n' < "$pwfile")
psk=$(wpa_passphrase "$ssid" "$pass" | sed -n 's/^[[:space:]]*psk=//p')
[ ${#psk} -eq 64 ] || { echo "ERROR: wpa_passphrase did not produce a PSK (passphrase must be 8-63 chars)"; exit 1; }
umask 077
cat > "/etc/network/interfaces.d/$iface" <<CFG
allow-hotplug $iface
iface $iface inet dhcp
    wpa-ssid $ssid
    wpa-psk $psk
    wpa-scan-ssid 1
    # 802.11 power-save off BEFORE wpa_supplicant starts (stanza pre-up runs before if-pre-up.d/wpasupplicant).
    # With rtl8xxxu (RTL8723BU) power-save during the WPA 4-way handshake makes it time out (deauth reason 15).
    # The interface must be up for cfg80211 to accept the setting. post-up repeats it as a safety net.
    pre-up ip link set $iface up; iw dev $iface set power_save off || true
    post-up iw dev $iface set power_save off || true
CFG
chmod 600 "/etc/network/interfaces.d/$iface"
echo "wrote /etc/network/interfaces.d/$iface (ssid + hashed psk, root-only)"

# When eth0 and wlan0 are on the same LAN, Linux by default answers ARP for *any* local address on *any*
# interface, so the wlan0 address often ends up mapped to the eth0 MAC on other hosts. Make each interface
# answer/announce only its own addresses so traffic to the WiFi address really travels over WiFi.
cat > /etc/sysctl.d/90-wifi-dualhome.conf <<SYS
net.ipv4.conf.all.arp_ignore = 1
net.ipv4.conf.all.arp_announce = 2
SYS
sysctl -q -p /etc/sysctl.d/90-wifi-dualhome.conf
echo "wrote /etc/sysctl.d/90-wifi-dualhome.conf (arp_ignore=1, arp_announce=2)"
# Bring the interface down/up through systemd's ifup@<iface>.service (the unit udev hotplug uses), never with
# a bare ifup: the unit is bound to the network device, so when the adapter is unplugged or re-probed systemd
# runs ifdown. A bare ifup leaves ifupdown state "configured" after the device vanishes, and the next hotplug
# ifup is refused ("already configured"), leaving the new device unconfigured.
systemctl stop "ifup@$iface.service" 2>/dev/null || true
ifdown --force "$iface" >/dev/null 2>&1 || true
pkill -f "^/sbin/wpa_supplicant .*-i $iface" 2>/dev/null || true
# forget leases from a previous network: dhclient would otherwise fall back to an old recorded lease and
# "validate" it by pinging that network's gateway, which can succeed over eth0
rm -f "/var/lib/dhcp/dhclient.$iface.leases"
echo "bringing up $iface (ifup@$iface.service) ..."
since=$(date "+%Y-%m-%d %H:%M:%S")
systemctl start "ifup@$iface.service" || true
# ifup@ is Type=simple: "systemctl start" returns once ifup is launched, so wait for it to finish (max 90 s)
for i in $(seq 1 90); do case "$(systemctl show -p SubState --value "ifup@$iface.service")" in exited|failed|dead) break;; esac; sleep 1; done
journalctl --no-pager -q -u "ifup@$iface.service" --since "$since" -o cat | grep -viE "ssid" | grep -E "DHCP|bound|No DHCP|rror" | awk '!seen[$0]++' || true
echo "--- state:"
ip -br addr show "$iface"
iw dev "$iface" link 2>/dev/null | grep -iE "connected|freq|signal|rx bitrate|tx bitrate" || echo "(not associated)"
