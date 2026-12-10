#!/bin/bash
# Run ON the PYNQ board:  sudo ./install-wifi-drivers.sh [prebuilt-root]
# Installs every cross-compiled WiFi driver for the running kernel, plus firmware, modprobe config and udev rules.
#   prebuilt-root defaults to ../prebuilt relative to this script; modules come from <root>/$(uname -r)/
#   rtw88/     lwfinger rtw88 (RTL8812AU, RTL8822BU, RTL8821AU/CU, RTL8822CU, RTL8814AU, RTL8723DU ...)
#   rtl8xxxu/  (5.15 only) Linux 6.6 rtl8xxxu backport: adds RTL8188EU(S) support, overrides the in-tree module
# Modules go to /lib/modules/$(uname -r)/updates/, which depmod prefers over kernel/ (PYNQ already uses it for zocl).
set -euo pipefail
rel=$(uname -r)
here=$(cd "$(dirname "$0")" && pwd)
root=${1:-"$here/../prebuilt"}
src="$root/$rel"
[ -d "$src/rtw88" ] || { echo "ERROR: no prebuilt modules for kernel $rel in $src"; exit 1; }
for ko in "$src"/rtw88/rtw_core.ko "$src"/rtl8xxxu/rtl8xxxu.ko; do
  [ -f "$ko" ] || continue
  vm=$(modinfo -F vermagic "$ko" | awk '{print $1}')
  [ "$vm" = "$rel" ] || { echo "ERROR: $ko vermagic '$vm' != running kernel '$rel'"; exit 1; }
done

# unload running copies so the files we replace are not in use (leaf modules first, several passes)
for pass in 1 2 3 4; do
  for m in $(awk '($1 ~ /^rtw_/ || $1 == "rtl8xxxu") && $3 == 0 {print $1}' /proc/modules); do rmmod "$m" 2>/dev/null || true; done
done

upd=/lib/modules/$rel/updates
for d in rtw88 rtl8xxxu; do
  rm -rf "$upd/$d"
  if [ -d "$src/$d" ]; then mkdir -p "$upd/$d"; cp -a "$src/$d"/*.ko "$upd/$d"/; echo "modules : $d ($(ls "$upd/$d" | wc -l) files) -> $upd/$d"; fi
done

# rtw88 firmware: one-time backup of any file we replace
mkdir -p /lib/firmware/rtw88
for f in "$src"/firmware/rtw88/*.bin; do
  b=$(basename "$f")
  if [ -f /lib/firmware/rtw88/$b ] && [ ! -f /lib/firmware/rtw88/$b.orig ] && ! cmp -s "$f" /lib/firmware/rtw88/$b; then cp -a /lib/firmware/rtw88/$b /lib/firmware/rtw88/$b.orig; fi
  cp -a "$f" /lib/firmware/rtw88/$b
done
echo "firmware: rtw88 ($(ls "$src"/firmware/rtw88/*.bin | wc -l) files); rtl8xxxu uses the image's /lib/firmware/rtlwifi"

# upstream rtw88 modprobe config, but no USB-3 mode switch: the Zynq-7000 USB host is USB 2.0 only
sed 's/^options rtw_usb switch_usb_mode=y/options rtw_usb switch_usb_mode=n/' "$src/rtw88.conf" > /etc/modprobe.d/rtw88.conf
chmod 644 /etc/modprobe.d/rtw88.conf
echo "modprobe: /etc/modprobe.d/rtw88.conf (switch_usb_mode=n)"

install -m 755 "$here/rtw88-hotplug" /usr/local/sbin/rtw88-hotplug
install -m 755 "$here/wifi-probe-recover" /usr/local/sbin/wifi-probe-recover
install -m 644 "$here/79-usb-wifi-hotplug.rules" /etc/udev/rules.d/79-usb-wifi-hotplug.rules
udevadm control --reload
echo "udev    : 79-usb-wifi-hotplug.rules (drop caches before probe; reset + re-probe if a probe fails)"

depmod -a
echo "depmod  : done"
for m in rtw_core rtl8xxxu; do echo "   $m -> $(modinfo -n $m)"; done

sync; echo 3 > /proc/sys/vm/drop_caches
udevadm trigger --subsystem-match=usb --action=add 2>/dev/null || true
sleep 8
echo "--- loaded WiFi modules:"; lsmod | awk '$1 ~ /^rtw_/ || $1 == "rtl8xxxu" {print "   " $1}'
echo "--- wireless interfaces:"; iw dev 2>/dev/null | grep -E "Interface|addr" || echo "   (none - plug in an adapter)"
