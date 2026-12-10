#!/bin/bash
# Run ON a board as root:  sudo ./wifi-adapter-test.sh <SSID> [password-file] [iperf3-server-ip] [iface]
# Standard, repeatable test of whatever USB WiFi adapter is currently wlan0, so adapters can be compared fairly.
#   1. identity      USB ID, product, chip, driver (+ which copy), bands, AP/monitor support
#   2. probe         5 USB resets: does the driver re-probe, and does the receiver work afterwards (scan)?
#   3. rx health     monitor mode on each band's home-AP channel: % of the AP's beacons heard in 10 s
#   4. home client   per band, in an isolated network namespace (traffic can only use WiFi):
#                    connect time, DHCP, signal/rate, 50 pings to gateway, iperf3 TX/RX to a LAN host,
#                    internet download, 60 s ping stability
# The board's persistent WiFi role (client or AP) is restored afterwards. SSID/BSSIDs/passphrase are never
# written to the results. Results: /home/xilinx/zynq-usb-wifi/results/<time>_<vid>-<pid>_<kernel>.txt
set -uo pipefail
ssid="${1:?usage: $0 <SSID> [password-file] [iperf3-server-ip] [iface]}"
pwfile="${2:-/home/xilinx/.wifi_password}"; iperf="${3:-}"; iface="${4:-wlan0}"
NS=wifitest; T=/run/wifitest; mkdir -p "$T"; chmod 700 "$T"
outdir=/home/xilinx/zynq-usb-wifi/results; mkdir -p "$outdir"
cfg=/etc/network/interfaces.d/$iface
for p in tcpdump iperf3 curl; do command -v $p >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y $p >/dev/null 2>&1; done
[ -e /sys/class/net/$iface ] || { echo "no $iface: plug in an adapter"; exit 1; }

usbdev=$(dirname "$(readlink -f /sys/class/net/$iface/device)")
vid=$(cat $usbdev/idVendor); pid=$(cat $usbdev/idProduct)
res="$outdir/$(date +%Y%m%d-%H%M%S)_${vid}-${pid}_$(uname -r).txt"
R() { echo "$*" | tee -a "$res"; }
phyof() { if [ -n "$1" ]; then ip netns exec "$1" iw dev "$iface" info; else iw dev "$iface" info; fi 2>/dev/null | awk '/wiphy/ {print "phy"$2}'; }
wait_iface() { for i in $(seq 1 30); do [ -e /sys/class/net/$iface ] && return 0; sleep 0.5; done; return 1; }
usb_reset() { sync; echo 3 > /proc/sys/vm/drop_caches; usbreset "$(printf %03d $(cat $usbdev/busnum))/$(printf %03d $(cat $usbdev/devnum))" >/dev/null 2>&1; }

restore() {
  ip netns pids $NS 2>/dev/null | xargs -r kill 2>/dev/null; sleep 1
  if ip netns list | grep -qw $NS; then
    p=$(ip netns exec $NS iw dev "$iface" info 2>/dev/null | awk '/wiphy/ {print "phy"$2}')
    [ -n "$p" ] && ip netns exec $NS iw phy "$p" set netns 1
    ip netns del $NS
  fi
  rm -rf /etc/netns/$NS "$T"
  if [ -e /sys/class/net/$iface ]; then ip link set $iface down; iw dev $iface set type managed 2>/dev/null; fi
  [ -f /root/wifitest.cfg.bak ] && mv /root/wifitest.cfg.bak "$cfg"
  [ -f "$cfg" ] && [ -e /sys/class/net/$iface ] && systemctl restart "ifup@$iface.service"
  chown -R xilinx:xilinx "$outdir" 2>/dev/null
}
trap restore EXIT

# stop the persistent role (client or AP) and keep hotplug from restarting it during the test
systemctl stop "ifup@$iface.service" 2>/dev/null; ifdown --force $iface >/dev/null 2>&1; pkill -f "^/sbin/wpa_supplicant .*$iface" 2>/dev/null; pkill -f "^/sbin/dhclient .*$iface" 2>/dev/null
[ -f "$cfg" ] && mv "$cfg" /root/wifitest.cfg.bak
sleep 1

# ---------- 1. identity
phy=$(phyof "")
[ -n "$phy" ] || { echo "ERROR: could not find the wiphy of $iface"; exit 1; }
drv=$(basename "$(readlink -f /sys/class/net/$iface/device/driver)")
modname=$(echo "$drv" | tr - _)
chip=$(dmesg | grep -oE "(RTL[0-9A-Z]+ rev [A-Z]+[^,]*|rtw_[0-9a-z]+ [0-9-]+:[0-9.]+: Firmware version [0-9.]+)" | tail -1)
bands=$(iw phy $phy info | grep -oE "Band [0-9]+" | sed 's/Band 1/2.4GHz/;s/Band 2/5GHz/' | paste -sd,)
modes=$(iw phy $phy info | sed -n '/Supported interface modes/,/Band/p' | grep -oE '\* (AP|monitor|IBSS|mesh point|P2P-GO)$' | sed 's/\* //' | paste -sd,)
R "=== WiFi adapter test  $(date -Is)"
R "board_kernel=$(uname -r)  board_eth0=$(ip -4 -o addr show eth0 | awk '{print $4}' | grep -v ^192.168.2 | head -1)"
R "usb_id=$vid:$pid  product=\"$(cat $usbdev/manufacturer 2>/dev/null) $(cat $usbdev/product 2>/dev/null)\""
R "chip=\"$chip\"  driver=$drv  module=$(modinfo -n $modname 2>/dev/null)"
R "bands=$bands  modes=$modes"
R "probe_failures_logged_this_boot=$(dmesg | grep -c 'probe of .* failed')  recover_resets_all_boots=$(journalctl --no-pager -q -t wifi-probe-recover 2>/dev/null | grep -c 'USB reset')"

# ---------- 2. probe reliability (USB reset = re-enumeration without power loss)
ok=0; dead=0; fail=0; scans=""
for i in 1 2 3 4 5; do
  usb_reset; sleep 1
  if ! wait_iface; then fail=$((fail+1)); scans="$scans X"; usb_reset; wait_iface; continue; fi
  ip link set $iface up 2>/dev/null; sleep 1
  n=0; for t in 1 2; do n=$(iw dev $iface scan 2>/dev/null | grep -c '^BSS'); [ "$n" -gt 0 ] && break; sleep 1; done
  scans="$scans $n"; if [ "$n" -gt 0 ]; then ok=$((ok+1)); else dead=$((dead+1)); fi
  ip link set $iface down
done
R "probe_test: 5 USB resets -> working=$ok rx_dead=$dead probe_failed=$fail  (BSSes per scan:$scans)"
phy=$(phyof "")

# ---------- find the home AP per band (strongest BSS with this SSID, merged over 3 scans)
ip link set $iface up; sleep 1
for k in 1 2 3; do iw dev $iface scan 2>/dev/null; sleep 1; done | awk -v s="$ssid" '
  /^BSS /{b=substr($2,1,17); f=""; g=""} /freq:/{f=$2} /signal:/{g=$2} /SSID: /{sub(/^[ \t]*SSID: /,""); if($0==s) print b, int(f), g}' \
  | sort -k3 -nr | awk '!seen[$1]++' > $T/aps
ap24=$(awk '$2<3000' $T/aps | head -1); ap5=$(awk '$2>4900' $T/aps | head -1)
R "home_ap_seen: 2.4GHz=$([ -n "$ap24" ] && echo "yes ch_freq=$(echo $ap24|cut -d' ' -f2) signal=$(echo $ap24|cut -d' ' -f3)dBm" || echo no)  5GHz=$([ -n "$ap5" ] && echo "yes ch_freq=$(echo $ap5|cut -d' ' -f2) signal=$(echo $ap5|cut -d' ' -f3)dBm" || echo no)"
ip link set $iface down

# ---------- 3. receive health (monitor mode)
if echo "$modes" | grep -q monitor; then
  for ap in "$ap24" "$ap5"; do
    [ -n "$ap" ] || continue; b=${ap%% *}; f=$(echo $ap | cut -d' ' -f2); band=$([ $f -lt 3000 ] && echo 2.4GHz || echo 5GHz)
    echo "$bands" | grep -q "${band}" || continue
    ip link set $iface down; iw dev $iface set type monitor; ip link set $iface up; iw dev $iface set freq $f
    c=$(timeout 10 tcpdump -i $iface -n -q "type mgt subtype beacon and wlan addr2 $b" 2>/dev/null | wc -l)
    R "rx_health_$band: heard $c of ~98 home-AP beacons in 10 s ($((c*100/98))%)"
    ip link set $iface down; iw dev $iface set type managed
  done
else R "rx_health: monitor mode not supported"; fi

# ---------- 4. home-network client test, isolated in a network namespace
ip netns add $NS; mkdir -p /etc/netns/$NS; echo "nameserver 8.8.8.8" > /etc/netns/$NS/resolv.conf
ip netns exec $NS ip link set lo up
iw phy "$phy" set netns name $NS
cat > $T/dhcp.sh <<'DH'
#!/bin/sh
case "$reason" in BOUND|RENEW|REBIND|REBOOT)
  c=$(echo "$new_subnet_mask" | awk -F. '{n=0; for(i=1;i<=4;i++){x=$i; while(x){n+=x%2; x=int(x/2)}} print n}')
  ip addr flush dev "$interface"; ip addr add "$new_ip_address/$c" dev "$interface"
  ip route replace default via "${new_routers%% *}" dev "$interface"
  echo "$new_ip_address ${new_routers%% *}" > /run/wifitest/lease ;;
esac
DH
chmod +x $T/dhcp.sh
psk=$(wpa_passphrase "$ssid" "$(tr -d '\r\n' < "$pwfile")" | sed -n 's/^[[:space:]]*psk=\([0-9a-f]\{64\}\)$/\1/p')
X() { ip netns exec $NS "$@"; }
# Kill only this test's own clients. A netns does not isolate PIDs, so a bare "pkill dhclient" would
# also kill eth0's dhclient and the board drops off the wired LAN when that lease expires.
stopclients() { pkill -f "wpa_supplicant .*-c $T/wpa.conf" 2>/dev/null; pkill -f "dhclient .*-pf $T/dhcp.pid" 2>/dev/null; sleep 1; }
for ap in "$ap24" "$ap5"; do
  [ -n "$ap" ] || continue; f=$(echo $ap | cut -d' ' -f2); band=$([ $f -lt 3000 ] && echo 2.4GHz || echo 5GHz)
  echo "$bands" | grep -q "$band" || continue
  fl=$([ $band = 2.4GHz ] && echo "2412 2417 2422 2427 2432 2437 2442 2447 2452 2457 2462 2467 2472" || echo "5180 5200 5220 5240 5260 5280 5300 5320 5500 5520 5540 5560 5580 5600 5620 5640 5660 5680 5700 5720 5745 5765 5785 5805 5825")
  umask 077; printf 'ctrl_interface=%s/ctrl\nnetwork={\n  ssid="%s"\n  psk=%s\n  scan_ssid=1\n  freq_list=%s\n}\n' "$T" "$ssid" "$psk" "$fl" > $T/wpa.conf
  rm -f $T/lease; X ip link set $iface up; X iw dev $iface set power_save off 2>/dev/null
  d0=$(dmesg | wc -l); t0=$(date +%s.%N)
  X wpa_supplicant -B -D nl80211 -i $iface -c $T/wpa.conf -P $T/wpa.pid >/dev/null 2>&1
  st=""; for i in $(seq 1 90); do st=$(X wpa_cli -p $T/ctrl -i $iface status 2>/dev/null | sed -n 's/^wpa_state=//p'); [ "$st" = COMPLETED ] && break; sleep 0.5; done
  ct=$(echo "$(date +%s.%N) - $t0" | bc | xargs printf %.1f)
  tmo=$(dmesg | tail -n +$((d0+1)) | grep -cE 'timed out|4WAY_HANDSHAKE_TIMEOUT')
  if [ "$st" != COMPLETED ]; then R "home_${band}: FAILED to connect within 45 s (state=$st, auth/assoc/handshake timeouts=$tmo)"; stopclients; continue; fi
  X timeout 40 dhclient -1 -4 -sf $T/dhcp.sh -lf $T/dhcp.leases -pf $T/dhcp.pid $iface >/dev/null 2>&1
  [ -f $T/lease ] || { R "home_${band}: connected in ${ct}s (timeouts=$tmo) but DHCP FAILED"; stopclients; continue; }
  gw=$(cut -d' ' -f2 $T/lease)
  lk=$(X iw dev $iface link | awk '/signal/ {s=$2} /tx bitrate/ {sub(/.*tx bitrate: /,""); t=$0} END {print s" dBm, tx "t}')
  p1=$(X ping -c 50 -i 0.2 -W 1 $gw 2>/dev/null | awk -F'[ ,/]+' '/packet loss/ {for(i=1;i<=NF;i++) if($i~/%$/) l=$i} /rtt/ {a=$8} END {print "loss="l" avg_rtt="a"ms"}')
  X curl -s -o /dev/null --max-time 3 http://ports.ubuntu.com/ >/dev/null 2>&1   # warm up rate control
  if [ -n "$iperf" ]; then
    tx=$(X iperf3 -c $iperf -t 10 -J 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(round(d["end"]["sum_received"]["bits_per_second"]/1e6,1))' 2>/dev/null || echo fail)
    rx=$(X iperf3 -c $iperf -t 10 -R -J 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(round(d["end"]["sum_received"]["bits_per_second"]/1e6,1))' 2>/dev/null || echo fail)
    ip3="iperf3_to_LAN: tx=${tx} rx=${rx} Mbit/s"
  else ip3="iperf3: skipped (no server)"; fi
  dl=$(X curl -s -o /dev/null --max-time 15 -w '%{speed_download}' http://ports.ubuntu.com/ubuntu-ports/dists/jammy/Contents-armhf.gz 2>/dev/null | awk '{printf "%.2f", $1/1e6}')
  p2=$(X ping -c 300 -i 0.2 -W 1 $gw 2>/dev/null | awk -F'[ ,/]+' '/packet loss/ {for(i=1;i<=NF;i++) if($i~/%$/) l=$i} END {print l}')
  R "home_${band}: connected in ${ct}s (timeouts=$tmo), DHCP ok, $lk"
  R "home_${band}: ping_gw_50 $p1 | $ip3 | internet_dl=${dl} MB/s | 60s_ping_loss=$p2"
  stopclients; X ip addr flush dev $iface
done
R "=== end"
echo "RESULTS_FILE=$res"
