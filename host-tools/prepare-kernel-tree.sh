#!/bin/bash
# usage: host-tools/prepare-kernel-tree.sh <board-kernel-release>
# Builds a kernel tree suitable for compiling out-of-tree modules for a PYNQ board kernel:
#   1. extract the exact mainline base version (kernel.org tarball) into ~/.local/src/linux-<release>
#   2. overlay the board's own /lib/modules/<release>/build tree (headers, .config, Module.symvers, Makefile),
#      which was rsync'd to ~/.local/src/pynq-kbuild/<release> -- board files win over mainline files
#   3. make olddefconfig + modules_prepare with the cross toolchain, forcing LOCALVERSION so that
#      include/generated/utsrelease.h matches the board's `uname -r` exactly (vermagic must match)
#   4. verify that the regenerated headers (asm-offsets.h, bounds.h, utsrelease.h ...) equal the board's originals
set -euo pipefail
. "$(dirname "$0")/env.sh"
rel="$1"
base=$(kernel_base_version "$rel")
major=${base%%.*}
tarball="$LOCAL_SRC/dl/linux-$base.tar.xz"
kb="$LOCAL_SRC/pynq-kbuild/$rel"
dst=$(ksrc_dir "$rel")
[ -f "$tarball" ] || { echo "missing $tarball (download from https://cdn.kernel.org/pub/linux/kernel/v$major.x/linux-$base.tar.xz)"; exit 1; }
[ -f "$kb/.config" ] || { echo "missing board build tree $kb (rsync xilinx@board:/lib/modules/$rel/build/ there)"; exit 1; }

if [ ! -d "$dst" ]; then
  echo ">> extracting $tarball -> $dst"
  mkdir -p "$dst"
  tar -xJf "$tarball" -C "$dst" --strip-components=1
fi
echo ">> saving board's generated headers for later comparison"
mkdir -p "$dst/.board-orig"
for f in include/generated/utsrelease.h include/generated/autoconf.h include/generated/asm-offsets.h include/generated/bounds.h include/generated/timeconst.h include/config/kernel.release Module.symvers .config; do
  [ -f "$kb/$f" ] && { mkdir -p "$dst/.board-orig/$(dirname $f)"; cp -a "$kb/$f" "$dst/.board-orig/$f"; }
done
echo ">> overlaying board build tree (board files win)"
rsync -a "$kb/" "$dst/"
touch "$dst/.config"

localver=$(kernel_localversion "$rel")
echo ">> LOCALVERSION='$localver'  (base $base, target release $rel)"
cd "$dst"
# Kconfig options that depend on *compiler capabilities* can flip when a different toolchain runs olddefconfig.
# The dangerous one is GCC_PLUGINS -> STACKPROTECTOR_PER_TASK (ARM 5.15): it changes struct thread_info and the
# stack-canary scheme, so modules would not match the running kernel. Force every such option to the board's state.
for opt in GCC_PLUGINS STACKPROTECTOR_PER_TASK GCC_PLUGIN_ARM_SSP_PER_TASK INIT_STACK_ALL_ZERO INIT_STACK_ALL_PATTERN; do
  if grep -q "^#define CONFIG_$opt 1" .board-orig/include/generated/autoconf.h; then scripts/config --enable $opt; else scripts/config --disable $opt; fi
done
echo ">> make olddefconfig"
make -s LOCALVERSION="$localver" olddefconfig
echo ">> make modules_prepare (-j$(nproc))"
make -s -j"$(nproc)" LOCALVERSION="$localver" HOSTCXXFLAGS="-I$HOSTTOOLS_DIR/usr/include" modules_prepare 2>&1 | grep -vE "^\s*$" | tail -20 || true

echo ">> verifying generated files against the board's originals"
ok=1
for f in include/generated/utsrelease.h include/generated/asm-offsets.h include/generated/bounds.h include/generated/timeconst.h include/config/kernel.release; do
  if [ -f ".board-orig/$f" ]; then
    if cmp -s ".board-orig/$f" "$f"; then echo "   same   : $f"; else echo "   DIFFERS: $f"; diff ".board-orig/$f" "$f" | head -10; ok=0; fi
  fi
done
echo "   utsrelease: $(cat include/generated/utsrelease.h)"
echo "   autoconf.h vs board (only toolchain-version/capability lines are acceptable):"
diff .board-orig/include/generated/autoconf.h include/generated/autoconf.h | grep '^[<>]' | sed 's/^/      /'
if diff .board-orig/include/generated/autoconf.h include/generated/autoconf.h | grep '^[<>]' | grep -vqE 'CONFIG_(CC_VERSION_TEXT|GCC_VERSION|AS_VERSION|LD_VERSION|CC_CAN_LINK|CC_CAN_LINK_STATIC|CC_HAS_|AS_HAS_|LD_HAS_|AS_IS_|LD_IS_|CC_IS_|CLANG_VERSION|RUSTC_VERSION|PAHOLE_VERSION|TOOLS_SUPPORT_RELR|ARCH_SUPPORTS_)'; then
  echo "   ERROR: autoconf.h differs in a non-toolchain option"; ok=0
fi
for t in scripts/basic/fixdep scripts/mod/modpost scripts/genksyms/genksyms scripts/module.lds; do printf "   %-28s %s\n" "$t" "$([ -e $t ] && echo ok || echo MISSING)"; done
[ $ok = 1 ] && echo ">> OK: $dst ready" || { echo ">> WARNING: some generated files differ, inspect before use"; exit 2; }
