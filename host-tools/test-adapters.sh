#!/bin/bash
# Run the standard adapter test (board/wifi-adapter-test.sh) on each board in turn, one at a time.
# usage: host-tools/test-adapters.sh <home-SSID> <board-ip> [<board-ip> ...]
#   With one board, set IPERF_SERVER=<another board's eth0 ip> to include the LAN throughput test.
# The next board in the list serves iperf3 on its Ethernet address, so LAN throughput is measured
# WiFi -> home AP -> wired LAN. Result files are copied to <project>/results/.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(dirname "$here")
ssid="${1:?usage: $0 <home-SSID> <board-ip> [board-ip...]}"; shift; boards=("$@")
S="ssh -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no -o ConnectTimeout=10"
mkdir -p "$root/results"
for i in "${!boards[@]}"; do
  b=${boards[$i]}; srv=""
  if [ ${#boards[@]} -gt 1 ]; then srv=${boards[$(( (i+1) % ${#boards[@]} ))]}; else srv=${IPERF_SERVER:-}; fi
  [ -n "$srv" ] && $S xilinx@$srv "pkill -x iperf3; iperf3 -s -B $srv -D"
  rsync -a -e "$S" "$root/board/" "xilinx@$b:zynq-usb-wifi/board/"
  echo ">> testing adapter on $b (iperf3 server: ${srv:-none}) ... takes ~5 min"
  $S xilinx@$b "sudo rm -f /root/wifitest.log; sudo setsid bash -c \"/home/xilinx/zynq-usb-wifi/board/wifi-adapter-test.sh '$ssid' /home/xilinx/.wifi_password '$srv' > /root/wifitest.log 2>&1; echo WIFITEST_DONE >> /root/wifitest.log\" </dev/null >/dev/null 2>&1 &"
  sleep 20; t0=$(date +%s)
  until $S xilinx@$b 'sudo grep -q WIFITEST_DONE /root/wifitest.log 2>/dev/null' 2>/dev/null; do
    [ $(( $(date +%s) - t0 )) -gt 900 ] && { echo "   timeout"; break; }; sleep 10; done
  f=$($S xilinx@$b 'ls -t ~/zynq-usb-wifi/results/*.txt 2>/dev/null | head -1')
  [ -n "$f" ] && scp -q -o BatchMode=yes -o ForwardAgent=no -o ForwardX11=no "xilinx@$b:$f" "$root/results/" && cat "$root/results/$(basename "$f")"
  [ -n "$srv" ] && $S xilinx@$srv "pkill -x iperf3" || true
done
