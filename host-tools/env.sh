# Source this file: . host-tools/env.sh
# Host-side cross-compile environment for PYNQ-Z2 (Zynq-7000, ARMv7 hard-float) kernel modules.
# Everything lives under $HOME/.local so no root is needed on the host.

export ZYNQ_WIFI_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export LOCAL_SRC="$HOME/.local/src"                  # kernel source trees + downloads
export TOOLCHAIN_DIR="$HOME/.local/toolchains/arm-gnu-toolchain-12.3.rel1-x86_64-arm-none-linux-gnueabihf"
export HOSTTOOLS_DIR="$HOME/.local/hosttools"        # bison/flex extracted from Ubuntu .debs (dpkg -x)

export PATH="$TOOLCHAIN_DIR/bin:$HOSTTOOLS_DIR/usr/bin:$PATH"
export BISON_PKGDATADIR="$HOSTTOOLS_DIR/usr/share/bison"   # bison needs its skeleton files
export ARCH=arm
export CROSS_COMPILE=arm-none-linux-gnueabihf-

# Board kernel releases (output of `uname -r` on each board) and the matching mainline base version.
# PYNQ v3.0.1 -> 5.15.19-xilinx-v2022.1               (mainline 5.15.19)
# PYNQ v3.1.1 -> 6.6.10-xilinx-v2024.1-g3c0eca68c652  (mainline 6.6.10)
kernel_base_version() {   # usage: kernel_base_version <release>  -> e.g. 5.15.19
  echo "$1" | sed -E 's/^([0-9]+\.[0-9]+\.[0-9]+).*/\1/'
}
kernel_localversion() {   # the part setlocalversion must append so utsrelease.h matches uname -r exactly
  # release = <base><CONFIG_LOCALVERSION><scm suffix>; CONFIG_LOCALVERSION comes from .config, the rest we pass as LOCALVERSION
  local rel="$1" base cfglocal
  base=$(kernel_base_version "$rel")
  cfglocal=$(sed -nE 's/^CONFIG_LOCALVERSION="([^"]*)"/\1/p' "$LOCAL_SRC/pynq-kbuild/$rel/.config")
  echo "${rel#${base}${cfglocal}}"
}
ksrc_dir() { echo "$LOCAL_SRC/linux-$1"; }   # prepared kernel tree for a given release
