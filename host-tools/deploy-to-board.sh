#!/bin/bash
# One command to take a FRESH PYNQ-Z2 (v3.0.1 or v3.1.1 image) to working USB WiFi.
# usage: host-tools/deploy-to-board.sh <board-ip> [<SSID> [password-file]]
#   Without an SSID only the drivers are installed (e.g. before host-tools/deploy-link.sh).
#   1. bootstrap: SSH key + passwordless sudo (skipped if key login already works)
#   2. check the board kernel has a prebuilt driver set (else: run prepare-kernel-tree.sh + build-*.sh first)
#   3. copy prebuilt modules + board scripts; copy the WiFi passphrase file (never printed)
#   4. install drivers, then write the WiFi connection config and bring wlan0 up if an adapter is plugged in
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(dirname "$here")
ip="${1:?usage: $0 <board-ip> [<SSID> [password-file]]}"; ssid="${2:-}"; pwfile="${3:-$root/password.txt}"
SSH=(ssh -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new "xilinx@$ip")
RSYNC_SSH="ssh -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no"

if ! "${SSH[@]}" true 2>/dev/null || ! "${SSH[@]}" sudo -n true 2>/dev/null; then
  echo ">> bootstrapping $ip (SSH key + passwordless sudo)"; python3 -I "$here/bootstrap-board.py" "$ip"
fi
rel=$("${SSH[@]}" uname -r)
echo ">> board kernel: $rel"
[ -d "$root/prebuilt/$rel/rtw88" ] || { echo "ERROR: no prebuilt/$rel. Build it: host-tools/prepare-kernel-tree.sh $rel && host-tools/build-rtw88.sh $rel && host-tools/build-rtl8xxxu.sh $rel"; exit 1; }

"${SSH[@]}" "mkdir -p ~/zynq-usb-wifi/prebuilt"
rsync -a --delete -e "$RSYNC_SSH" "$root/prebuilt/$rel/" "xilinx@$ip:zynq-usb-wifi/prebuilt/$rel/"
rsync -a --delete -e "$RSYNC_SSH" "$root/board/" "xilinx@$ip:zynq-usb-wifi/board/"
echo ">> installing drivers"
"${SSH[@]}" "sudo ~/zynq-usb-wifi/board/install-wifi-drivers.sh"
[ -n "$ssid" ] || { echo ">> no SSID given: drivers installed, WiFi connection not configured"; exit 0; }
scp -q -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no "$pwfile" "xilinx@$ip:.wifi_password"
"${SSH[@]}" "chmod 600 ~/.wifi_password"
echo ">> configuring WiFi"
"${SSH[@]}" "sudo ~/zynq-usb-wifi/board/configure-wifi.sh '$ssid' /home/xilinx/.wifi_password wlan0" 2>&1 \
  | grep -vE "Copyright|rights reserved|isc.org|^Listening|^Sending|DHCPDISCOVER|duid|Internet Systems|^\s*$" | sed "s/$ssid/[SSID]/g"
