#!/bin/bash
# Board-to-board WiFi link: one board becomes a WPA2 access point, the others join it.
# usage: host-tools/deploy-link.sh <LINK_SSID> <ap-board-ip> <client-board-ip> [more-client-ips...]
#   env: CHANNEL (default 1), SUBNET (default 10.42.0 -> AP is .1, clients get .10-.50 by DHCP)
#        LINK_PW (default <project>/link-password.txt; created with a random passphrase if missing, never printed)
# Drivers must already be installed (host-tools/deploy-to-board.sh <ip>). The AP adapter's driver must offer
# AP mode: rtw88 (RTL8812AU/8822BU/...) or rtl8xxxu for RTL8723BU/8188F/8192E/8192F/8710B. RTL8188EUS
# (Edimax N150, 0bda:8179) is client-only. Clients get no default route/DNS from the link, so Ethernet keeps them online.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(dirname "$here")
ssid="${1:?usage: $0 <LINK_SSID> <ap-ip> <client-ip> [client-ip...]}"; ap="${2:?ap ip}"; shift 2
[ $# -ge 1 ] || { echo "need at least one client ip"; exit 1; }
chan="${CHANNEL:-1}"; net="${SUBNET:-10.42.0}"; pw="${LINK_PW:-$root/link-password.txt}"
[ -f "$pw" ] || ( umask 077; python3 -I -c "import secrets; print(secrets.token_urlsafe(18))" > "$pw" )
S="ssh -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no -o ConnectTimeout=10"
for ip in "$ap" "$@"; do
  rsync -a --delete -e "$S" "$root/board/" "xilinx@$ip:zynq-usb-wifi/board/"
  scp -q -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no "$pw" "xilinx@$ip:.wifi_link_password"
  $S "xilinx@$ip" 'chmod 600 ~/.wifi_link_password'
done
echo ">> $ap: access point on channel $chan, $net.1/24"
$S "xilinx@$ap" "sudo ~/zynq-usb-wifi/board/configure-wifi-ap.sh '$ssid' /home/xilinx/.wifi_link_password $chan wlan0 $net" 2>&1 | sed "s/$ssid/[LINK_SSID]/g"
for ip in "$@"; do
  echo ">> $ip: joining the link"
  $S "xilinx@$ip" "sudo setsid ~/zynq-usb-wifi/board/configure-wifi.sh '$ssid' /home/xilinx/.wifi_link_password wlan0 </dev/null >/tmp/link-join.log 2>&1; grep -E 'DHCPACK|bound|No DHCP' /tmp/link-join.log; sleep 2; ip -br -4 addr show wlan0; ping -c 3 -W 2 $net.1 | tail -1"
done
