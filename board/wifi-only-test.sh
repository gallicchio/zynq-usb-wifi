#!/bin/bash
# Run ON the board as root (detached):  sudo nohup ./wifi-only-test.sh >/dev/null 2>&1 &
# Proves that WiFi carries traffic on its own: takes the eth0 *link* down, points the default route at wlan0,
# pings + downloads, then restores eth0. Results in /tmp/wifi-test.txt, /tmp/wifi-test.done marks completion.
# The restore step always runs (trap), so a wired session can be recovered even if the WiFi test fails.
log=/tmp/wifi-test.txt; : > "$log"; rm -f /tmp/wifi-test.done
gw=$(ip route | awk '/^default via/ {print $3; exit}')
restore() {
  echo "--- restoring eth0" >> "$log"
  ip link set eth0 up
  sleep 4
  ip route replace default via "$gw" dev eth0
  ip route >> "$log"
  echo DONE >> "$log"; touch /tmp/wifi-test.done
}
trap restore EXIT
echo "gateway: $gw" >> "$log"
ip link set eth0 down
ip route replace default via "$gw" dev wlan0
echo "--- routes with eth0 link down:" >> "$log"; ip route >> "$log"
echo "--- ping gateway via wlan0:" >> "$log"; ping -c 3 -W 2 "$gw" 2>&1 | tail -2 >> "$log"
echo "--- ping 8.8.8.8:" >> "$log"; ping -c 5 -W 2 8.8.8.8 2>&1 | tail -2 >> "$log"
echo "--- DNS + 15 s download from ports.ubuntu.com:" >> "$log"
curl -s -o /dev/null --max-time 15 -w "downloaded %{size_download} bytes at %{speed_download} B/s (http %{http_code})\n" \
     http://ports.ubuntu.com/ubuntu-ports/dists/jammy/Contents-armhf.gz >> "$log" 2>&1 || true
echo "--- wlan0 link:" >> "$log"; iw dev wlan0 link | grep -iE "signal|bitrate" >> "$log"
