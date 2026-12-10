#!/bin/bash
# usage: host-tools/build-rtl8xxxu.sh <board-kernel-release>
# Builds rtl8xxxu from the Linux 6.6.y long-term branch (tag v6.6.162) as an out-of-tree module that overrides
# the in-tree one (installed to updates/). Drives RTL8188EU(S), RTL8188F, RTL8192C/E/F, RTL8710B, RTL8723A/B.
# Why 6.6.162 and not the board's own copy:
#   * 5.15 in-tree rtl8xxxu has no RTL8188EU support at all.
#   * 6.6.10 (PYNQ v3.1.1) lacks stable fixes needed by the RTL8188EUS, notably "Fix RX skb size for aggregation
#     disabled" (receive dies) and "retry firmware download on error" (first probe fails with -EAGAIN).
# 6.6.x kernels build the source as-is; 5.15 gets host-tools/backport-rtl8xxxu-to-5.15.py first.
set -euo pipefail
. "$(dirname "$0")/env.sh"
rel="$1"; ksrc=$(ksrc_dir "$rel"); base=$(kernel_base_version "$rel")
TAG=v6.6.162
src="$ZYNQ_WIFI_ROOT/drivers/rtl8xxxu-6.6.162"
files="Kconfig Makefile rtl8xxxu.h rtl8xxxu_regs.h rtl8xxxu_core.c rtl8xxxu_8188e.c rtl8xxxu_8188f.c rtl8xxxu_8192c.c rtl8xxxu_8192e.c rtl8xxxu_8192f.c rtl8xxxu_8710b.c rtl8xxxu_8723a.c rtl8xxxu_8723b.c"
if [ ! -f "$src/rtl8xxxu_core.c" ]; then
  mkdir -p "$src"
  for f in $files; do
    curl -sfL -o "$src/$f" "https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain/drivers/net/wireless/realtek/rtl8xxxu/$f?h=$TAG"
  done
fi
bld="$ZYNQ_WIFI_ROOT/build/rtl8xxxu-$rel"
case "$base" in
  5.15.*) python3 -I "$ZYNQ_WIFI_ROOT/host-tools/backport-rtl8xxxu-to-5.15.py" "$src" "$bld" ;;
  6.6.*)  rm -rf "$bld"; cp -a "$src" "$bld" ;;
  *) echo "no rtl8xxxu recipe for $rel"; exit 1 ;;
esac
make -C "$ksrc" M="$bld" CONFIG_RTL8XXXU=m -j"$(nproc)" modules > "$bld/build.log" 2>&1 || { grep -E "error" "$bld/build.log" | head; exit 1; }
! grep -q "WARNING: modpost" "$bld/build.log" || { grep "WARNING: modpost" "$bld/build.log"; exit 1; }
out="$ZYNQ_WIFI_ROOT/prebuilt/$rel/rtl8xxxu"; rm -rf "$out"; mkdir -p "$out"; cp "$bld/rtl8xxxu.ko" "$out/"
echo "rtl8xxxu from linux $TAG (git.kernel.org stable), built for $rel$( [ "${base%.*}" = 5.15 ] && echo ' via backport-rtl8xxxu-to-5.15.py')" > "$out/SOURCE.txt"
echo ">> $(strings "$out/rtl8xxxu.ko" | grep -m1 ^vermagic=)"
echo ">> output in $out"
