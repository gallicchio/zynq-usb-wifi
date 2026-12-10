#!/bin/bash
# usage: host-tools/build-rtw88.sh <board-kernel-release>
# Cross-compiles the rtw88 out-of-tree driver (drivers/rtw88, from https://github.com/lwfinger/rtw88)
# against the prepared kernel tree for that release, in a per-kernel copy under build/, and collects
# the resulting .ko files + firmware into prebuilt/<release>/.
set -euo pipefail
. "$(dirname "$0")/env.sh"
rel="$1"
ksrc=$(ksrc_dir "$rel")
src="$ZYNQ_WIFI_ROOT/drivers/rtw88"
bld="$ZYNQ_WIFI_ROOT/build/rtw88-$rel"
out="$ZYNQ_WIFI_ROOT/prebuilt/$rel"
[ -f "$ksrc/scripts/mod/modpost" ] || { echo "kernel tree $ksrc not prepared (run prepare-kernel-tree.sh)"; exit 1; }
# drivers/ is not in git: on a fresh clone, fetch rtw88 at the tested commit and apply the compat patch
RTW88_COMMIT=${RTW88_COMMIT:-f1dd7c3a5b87478ab23c3dbb1f8f0d6b82f3f71c}
if [ ! -d "$src/.git" ]; then
  echo ">> fetching rtw88 $RTW88_COMMIT into $src"
  git clone -q https://github.com/lwfinger/rtw88 "$src"
  git -C "$src" checkout -q "$RTW88_COMMIT"
  git -C "$src" apply "$ZYNQ_WIFI_ROOT/patches/0001-rtw88-compat-for-5.15-and-6.6-kernels.patch"
fi
mkdir -p "$bld" "$out/rtw88" "$out/firmware/rtw88"
rsync -a --delete --exclude=.git "$src/" "$bld/"
cd "$bld"
echo ">> building rtw88 ($(git -C "$src" log -1 --format='%h %cd' --date=short)) against $rel"
make -s KSRC="$ksrc" KVER="$rel" JOBS="$(nproc)" NO_PCI=y NO_SDIO=y all > "$bld/build.log" 2>&1 || { echo "BUILD FAILED, see $bld/build.log"; grep -E "error|Error" "$bld/build.log" | head -20; exit 1; }
grep -E "warning:" "$bld/build.log" | sort -u | head -10 || true
[ -f rtw_core.ko ] && [ -f rtw_usb.ko ] || { echo "BUILD FAILED: no rtw_core.ko/rtw_usb.ko"; exit 1; }
echo ">> modules built:"
ls -1 *.ko | wc -l
rm -f "$out"/rtw88/*.ko; cp -a *.ko "$out/rtw88/"
cp -a firmware/*.bin "$out/firmware/rtw88/"
cp -a rtw88.conf "$out/rtw88.conf"
git -C "$src" log -1 --format='rtw88 commit %H (%cd) %s' --date=short > "$out/rtw88/SOURCE.txt"
echo ">> vermagic check:"
"$TOOLCHAIN_DIR/bin/${CROSS_COMPILE}strip" --version >/dev/null 2>&1 || true
modinfo_field() { strings -a "$1" | grep -m1 "^$2=" | cut -d= -f2-; }
for m in rtw_core.ko rtw_usb.ko rtw_8822bu.ko rtw_8812au.ko; do printf "   %-16s vermagic=%s\n" "$m" "$(modinfo_field "$out/rtw88/$m" vermagic)"; done
echo ">> output in $out"
