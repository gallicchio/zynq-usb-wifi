#!/bin/bash
# Run ON the board:  sudo ./identify-board.sh <green-count 0-4> <rgb: off|red|green|blue|white> [adapter-led: blink|off]
# Lights PYNQ-Z2 user LEDs LD0..LD(n-1) and sets both RGB LEDs (LD4, LD5) so a human can tell boards apart.
# Uses the already-loaded base overlay (download=False), so the FPGA is not reprogrammed.
# If the USB WiFi adapter exposes its LED to Linux (/sys/class/leds/rtl8xxxu-*, e.g. RTL8188EUS), it can blink it.
# PYNQ's own boot.py leaves all four green LEDs on with the RGB LEDs off; a reboot restores that.
set -euo pipefail
n="${1:?green count 0-4}"; rgb="${2:-off}"; aled="${3:-off}"
case "$rgb" in off) c=0;; blue) c=1;; green) c=2;; red) c=4;; white) c=7;; *) echo "bad rgb color"; exit 1;; esac
source /etc/profile.d/pynq_venv.sh; source /etc/profile.d/xrt_setup.sh
python3 - "$n" "$c" <<'PY'
import sys
from pynq.overlays.base import BaseOverlay
n, c = int(sys.argv[1]), int(sys.argv[2])
base = BaseOverlay("base.bit", download=False)
for i in range(4):
    (base.leds[i].on if i < n else base.leds[i].off)()
for i in (4, 5):
    base.rgbleds[i].on(c) if c else base.rgbleds[i].off()
print(f"green LEDs on: {n}  RGB color code: {c}")
PY
for l in /sys/class/leds/rtl8xxxu-* /sys/class/leds/*rtw*; do
  [ -d "$l" ] || continue
  if [ "$aled" = blink ]; then echo timer > "$l/trigger"; echo 100 > "$l/delay_on"; echo 100 > "$l/delay_off"; echo "adapter LED $(basename "$l"): fast blink"
  else echo none > "$l/trigger"; echo 0 > "$l/brightness"; fi
done
