# zynq-usb-wifi: USB WiFi adapters on Zynq boards

Getting USB WiFi adapters working on Zynq boards by cross-compiling mainline-derived drivers on a
host PC, against each board's exact kernel, and deploying prebuilt kernel modules. So far that means
PYNQ-Z2 boards running two different PYNQ images (v3.0.1 and v3.1.1); §1.1 says what other Zynq
boards would need. (Before 2026-12-10 this project was called `zynq-wifi`.)

Used by [GPSDO-PYNQ-Z2](https://github.com/gallicchio/GPSDO-PYNQ-Z2), whose PYNQ-Z2 (v3.0.1) runs
unattended on an RTL8822BU through this driver (its `PYNQ_SETUP.md` §6).

This README is self-contained. With a **freshly flashed PYNQ SD card**, one host command
(§3) takes the board to working WiFi. If the image's kernel differs from the two below,
§4 rebuilds everything from source.

**Picking this up later (person or agent)?** Start with §13: current state, how to find the boards
again, open caveats, and the working rules.

---

## 1. What works

| Kernel (`uname -r`) | PYNQ image |
|---|---|
| `5.15.19-xilinx-v2022.1` | pynq_z2_v3.0.1 |
| `6.6.10-xilinx-v2024.1-g3c0eca68c652` | pynq_z2_v3.1.1 |

| Adapter (as tested) | Chip | USB ID | Driver | 5.15 | 6.6 |
|---|---|---|---|---|---|
| 2T2R AC dongle | RTL8812AU | `0bda:8812` | rtw88 `rtw_8812au` | ✅ verified | ✅ verified |
| AC1200 "Techkey" | RTL8822BU | `0bda:b812` | rtw88 `rtw_8822bu` | ✅ verified | ✅ verified |
| Edimax EW-7611ULB (n + BT) | RTL8723BU | `7392:a611` | rtl8xxxu (6.6.162) | driver binds, not yet run | ✅ AP for board link; ⚠️ weak on home AP — §6.6, §11 |
| Edimax N150 (EW-7811Un V2) | RTL8188EUS | `7392:b811` | rtl8xxxu (6.6.162) | ✅ link client; ⚠️ flaky first probe, weak on home AP — §6.6, §11 | not yet run |
| generic RTL8188EUS (e.g. TL-WN725N) | RTL8188EUS | `0bda:8179` | rtl8xxxu (6.6.162) | not yet tested | not yet tested |

Both boards: Zynq-7020 (ARMv7 hard-float, Cortex-A9 ×2), 512 MB RAM, **USB 2.0-only** host port.

Every driver is installed on every board, so any adapter can be moved between boards with
no further work: udev picks the right module by USB ID. The WiFi connection config is
adapter-independent (`wlan0`).

### 1.1 Other Zynq boards

Nothing in the drivers is PYNQ-specific. What is tied to the PYNQ-Z2 is the kernel the modules are
built against, the cross-compiler, and the board scripts' assumptions about the PYNQ image (Ubuntu,
ifupdown, the `xilinx` user). For another board:

| Board | Zynq | CPU | What changes |
|---|---|---|---|
| ZC706 | Zynq-7045 | Cortex-A9 ×2 (ARMv7, as PYNQ-Z2) | that board's kernel (§4); same toolchain. Its USB is an OTG micro-AB port, so the dongle needs an OTG adapter and host mode in the device tree |
| ZCU102 | Zynq UltraScale+ ZU9EG | Cortex-A53 ×4 (ARMv8, 64-bit) | that board's kernel, plus `ARCH=arm64` and an `aarch64-none-linux-gnu-` toolchain in `host-tools/env.sh` |
| Opal Kelly SYZYGY Brain-1 | Zynq-7012S | Cortex-A9 ×1 (ARMv7) | that board's kernel (§4); same toolchain |

None of these has been built or tested yet. The steps are §4's: prepare the board's kernel tree,
build, and check `vermagic`. `prebuilt/<release>/` keeps one directory per kernel, so boards can share
this repository. If a board's image does not use ifupdown, `board/configure-wifi.sh` needs its
equivalent.

### Driver choices, and why

- **Prefer in-kernel / mainline code.** No random vendor forks.
- **rtw88** (<https://github.com/lwfinger/rtw88>, maintained by a kernel rtw88 maintainer) is the
  upstream `wireless-next` rtw88 driver plus version shims so it builds on older kernels. The
  in-kernel rtw88 on 5.15/6.6 lacks USB support for these chips (`rtw88_8812au` only landed in 6.14).
- **rtl8xxxu from Linux 6.6.162** (git.kernel.org stable). It drives RTL8188EU/8188F/8192C/E/F/
  8710B/8723A/B. Why not the boards' own copies:
  - 5.15's in-tree rtl8xxxu has **no RTL8188EU support**. The 5.15 staging `r8188eu` driver, which
    does list the N150, is wext-only, and the PYNQ 5.15 kernel is built **without**
    `CONFIG_WIRELESS_EXT`, `WEXT_PRIV`, or `LIB80211`. It cannot work without rebuilding the kernel.
  - 6.6.10 lacks later 6.6.y stable fixes, notably *"Fix RX skb size for aggregation disabled"*
    and *"retry firmware download on error"* (first probe failed with `-EAGAIN`).
- Vendor driver clones in `drivers/` (`rtl8812au`, `88x2bu-20210702`) are unused fallbacks.

---

## 2. Repository layout

```
zynq-usb-wifi/
├── README.md                      this file
├── LICENSE, LICENSES/             MIT for the scripts; GPL-2.0 for kernel code; Realtek's firmware licence
├── CLAUDE_CODE_CHAT.md            full build-session transcript (secrets redacted)
├── password.txt                   WiFi passphrase (user-supplied; .gitignore'd, never printed)
├── link-password.txt              random board-to-board link passphrase (generated; .gitignore'd, never printed)
├── results/                       standard adapter test results (§10)
├── host-tools/                    run on the HOST PC
│   ├── deploy-to-board.sh           ONE COMMAND: fresh board -> working WiFi (§3); no SSID = drivers only
│   ├── deploy-link.sh               board-to-board link: one AP + clients (§8)
│   ├── test-adapters.sh             run the standard adapter test on boards, collect results (§10)
│   ├── bootstrap-board.py           SSH key + passwordless sudo via the image's default login
│   ├── env.sh                       cross-compile environment (paths, ARCH, CROSS_COMPILE)
│   ├── prepare-kernel-tree.sh       build a module-ready kernel tree for one board kernel
│   ├── build-rtw88.sh               cross-compile rtw88 -> prebuilt/<release>/rtw88
│   ├── build-rtl8xxxu.sh            fetch rtl8xxxu v6.6.162, build -> prebuilt/<release>/rtl8xxxu
│   └── backport-rtl8xxxu-to-5.15.py API transforms so the 6.6.y rtl8xxxu builds on 5.15
├── board/                         run ON a board (as root)
│   ├── install-wifi-drivers.sh      install all prebuilt modules + firmware + configs
│   ├── configure-wifi.sh            write the WiFi connection (ifupdown + wpa) and bring it up
│   ├── configure-wifi-ap.sh         make this board a WPA2 access point (hostapd + DHCP-only dnsmasq)
│   ├── wifi-adapter-test.sh         standard per-adapter test (§10)
│   ├── identify-board.sh            light LED patterns to tell boards apart (§9)
│   ├── wifi-probe-recover           udev helper: USB reset + re-probe after a failed driver probe (§6.7)
│   ├── wifi-only-test.sh            prove traffic flows over wlan0 with the eth0 link down
│   ├── rtw88-hotplug                udev helper: free contiguous memory before driver probe
│   └── 79-usb-wifi-hotplug.rules    udev rules that call the helper
├── drivers/                       (not in git: fetched by the build scripts)
│   ├── rtw88/                       lwfinger/rtw88 clone (compat patch applied)
│   ├── rtl8xxxu-6.6.162/            pristine rtl8xxxu from linux v6.6.162
│   ├── r8188eu-staging-5.15/        5.15 staging r8188eu (dead end, kept for reference, §1)
│   ├── rtl8812au/, 88x2bu-20210702/ vendor drivers (unused fallbacks)
├── patches/0001-rtw88-compat-for-5.15-and-6.6-kernels.patch
├── prebuilt/<release>/            ready to install, one dir per kernel
│   ├── rtw88/*.ko  rtl8xxxu/rtl8xxxu.ko  firmware/rtw88/*.bin  rtw88.conf
├── kernel-config/<release>/       each board's .config, Module.symvers, version.txt
└── build/                         per-kernel build copies (not in git)
```

Large, regenerable inputs live outside the repo under `$HOME/.local` (no host root needed):

```
~/.local/toolchains/arm-gnu-toolchain-12.3.rel1-x86_64-arm-none-linux-gnueabihf/
~/.local/src/dl/                       downloaded tarballs (kernel.org, ARM toolchain, .debs)
~/.local/src/linux-<release>/          prepared kernel trees
~/.local/src/pynq-kbuild/<release>/    each board's /lib/modules/<release>/build, rsync'd
~/.local/hosttools/                    bison, flex, gmp/mpfr/mpc headers from Ubuntu .debs (dpkg -x)
```

---

## 3. Fresh board: one command

Prerequisites on the host: the board is on the LAN (Ethernet) with the stock PYNQ login
(`xilinx`/`xilinx`), `~/.ssh/id_rsa.pub` exists, `python3-pexpect` is installed, and the
passphrase is in `password.txt` (or pass another file).

```bash
git clone https://github.com/gallicchio/zynq-usb-wifi && cd zynq-usb-wifi
host-tools/deploy-to-board.sh <board-ip> '<SSID>' [password-file]
```

It runs these steps, each safe to re-run:

1. **Bootstrap** (skipped if key login + `sudo -n` already work): `bootstrap-board.py` installs the
   SSH key and `/etc/sudoers.d/90-xilinx-nopasswd`.
2. Reads the board's `uname -r` and refuses to continue if `prebuilt/<release>/` doesn't exist
   (then do §4 for that kernel first).
3. Copies `prebuilt/<release>/` and `board/` to `~/zynq-usb-wifi/` on the board, and copies the
   passphrase file to `~/.wifi_password` (mode 600). It is never printed.
4. Runs `board/install-wifi-drivers.sh` (§5) and then `board/configure-wifi.sh` (§5).

Afterwards WiFi comes up by itself on every boot and every hot-plug. Check with:

```bash
ssh xilinx@<board-ip> 'iw dev wlan0 link; ip -br -4 addr show wlan0'
```

**Power:** set jumper **JP5 = REG** and use the barrel jack (7–12 V). See §6.4. Move the jumper
only with the board shut down and SW1 off.

---

## 4. Rebuild from source (host PC)

Needed only if a board's kernel has no `prebuilt/<release>/`. Requirements are fetched into
`$HOME/.local`:

- ARM GNU toolchain 12.3 (`arm-none-linux-gnueabihf-`) from developer.arm.com.
- Exact mainline kernel source from kernel.org for the board's base version (5.15.19, 6.6.10).
- bison, flex, and gmp/mpfr/mpc headers: `apt-get download` + `dpkg -x` into `~/.local/hosttools`.
- The board's own build tree: `rsync -a xilinx@<ip>:/lib/modules/<release>/build/ ~/.local/src/pynq-kbuild/<release>/`.

```bash
R=$(ssh xilinx@<ip> uname -r)
host-tools/prepare-kernel-tree.sh $R   # mainline base + board overlay + modules_prepare, verified
host-tools/build-rtw88.sh         $R   # -> prebuilt/$R/rtw88 + firmware + rtw88.conf (fetches rtw88 at the tested commit and patches it)
host-tools/build-rtl8xxxu.sh      $R   # -> prebuilt/$R/rtl8xxxu (fetches v6.6.162 source)
```

### 4.1 Kernel tree preparation

`prepare-kernel-tree.sh` extracts the mainline base, overlays the board's build tree (board files
win), runs `olddefconfig` + `modules_prepare` with the cross toolchain, and forces `LOCALVERSION`
so `utsrelease.h` matches `uname -r` exactly.

> **Compiler-dependent Kconfig pinning.** Running `olddefconfig` with a different compiler can
> silently enable `GCC_PLUGINS` / `STACKPROTECTOR_PER_TASK`. On ARM that changes
> `struct thread_info` and the stack-canary scheme, so modules would load but corrupt memory.
> The script pins these to the board's values. It also checks that the regenerated `asm-offsets.h`,
> `bounds.h`, `timeconst.h`, `utsrelease.h` are byte-identical to the board's, and that
> `autoconf.h` differs only in toolchain-version lines.

### 4.2 rtw88 compat patch

`patches/0001-rtw88-compat-for-5.15-and-6.6-kernels.patch` (applied in `drivers/rtw88/`):

| Issue | Upstream since | Shim |
|---|---|---|
| `ieee80211_purge_tx_queue()` exported | 6.13 | inline equivalent |
| `FIELD_PREP_CONST()` | 6.1/6.3 | fall back to `FIELD_PREP` |
| `device_get_mac_address()` signature | 5.16 | wrap the old `void*` form |
| `rtw8723bs.c` SDIO Realtek IDs | newer | use the repo's `sdio_ids.h` |
| `NO_PCI` / `NO_SDIO` knobs | — | skip buses absent on PYNQ (SDIO needs ≥6.4 APIs) |

### 4.3 rtl8xxxu backport to 5.15

`backport-rtl8xxxu-to-5.15.py <src> <dst>` copies the pristine v6.6.162 source and applies
these transforms. Each must match exactly, so a changed upstream source fails loudly:

| 6.6 API | 5.15 form |
|---|---|
| bitfield helpers pulled in implicitly | add `#include <linux/bitfield.h>` |
| `sta->deflink.X` (MLO, 6.0) | `sta->X` |
| `vif->cfg.assoc/aid` (6.0) | `vif->bss_conf.assoc/aid` |
| `ieee80211_beacon_get(hw, vif, 0)` | `ieee80211_beacon_get(hw, vif)` |
| `conf_tx(..., link_id, queue, ...)` | drop `link_id` |
| `bss_info_changed(..., u64 changed)` | `u32 changed` |
| `start_ap(hw, vif, link_conf)` | `start_ap(hw, vif)` |
| `.wake_tx_queue = ieee80211_handle_wake_tx_queue` (6.2) | removed (5.15 uses `.tx`) |
| `for (int retry ...)` | 5.15 builds gnu89: declare outside the loop |

On 6.6.x the v6.6.162 source builds as-is and overrides the in-tree 6.6.10 module.

---

## 5. What the board scripts do

`board/install-wifi-drivers.sh`:

1. Verifies each module's `vermagic` matches `uname -r`, then unloads running `rtw_*` / `rtl8xxxu`.
2. Installs `rtw88/*.ko` and `rtl8xxxu.ko` to `/lib/modules/$(uname -r)/updates/`. depmod prefers
   `updates/` over `kernel/`, and PYNQ already uses it for `zocl.ko`.
3. Installs rtw88 firmware to `/lib/firmware/rtw88/`, backing up any replaced file as `*.orig`.
   rtl8xxxu uses `rtlwifi/` firmware already present in both images.
4. Installs `/etc/modprobe.d/rtw88.conf` (upstream blacklist of in-kernel rtw88, with
   `switch_usb_mode=n`) and the udev hot-plug rule + helper, then runs `depmod -a` and re-triggers USB.

`board/configure-wifi.sh <SSID> [passphrase-file] [iface]`:

- Stores only the **hashed PSK** (from `wpa_passphrase`). The plaintext is never written or echoed.
- Writes `/etc/network/interfaces.d/wlan0` (mode 600) in the same ifupdown `wpa-ssid` / `wpa-psk`
  format as PYNQ's own `pynq.lib.wifi.Wifi`. `allow-hotplug` brings it up at boot and on hot-plug.
- **Power-save off in `pre-up`**, before the wpasupplicant hook runs, plus again in `post-up` (§6.3).
- Writes `/etc/sysctl.d/90-wifi-dualhome.conf` (`arp_ignore=1`, `arp_announce=2`) so with eth0 and
  wlan0 on one LAN each interface answers ARP only for its own address. Otherwise the WiFi IP maps
  to the eth0 MAC and "WiFi" traffic silently rides the wire.

---

## 6. Gotchas

### 6.1 Order-5 allocation failure at probe

`ieee80211_register_hw()` makes a 128 KB physically contiguous (`order:5`) allocation. Both PYNQ
kernels have `CONFIG_COMPACTION` off, so once 512 MB of RAM fragments the probe fails with
`page allocation failure: order:5` / `probe ... failed with error -12`. `rtw88-hotplug` drops the
page cache from a udev `PROGRAM` rule on every USB add for vendors `0bda` and `7392`, before
the driver loads.

### 6.2 USB-3 mode switch

rtw88 defaults to re-enumerating dongles as USB 3. The Zynq host is USB 2.0 only, so this only adds
a disconnect/reconnect. Installed with `switch_usb_mode=n`.

### 6.3 Power-save breaks the WPA handshake (rtl8xxxu / RTL8723BU)

With power-save on, the RTL8723BU authenticates and associates and then gets
`deauthenticated ... Reason: 15=4WAY_HANDSHAKE_TIMEOUT`. Turning power-save off **before**
wpa_supplicant starts fixes it. cfg80211 rejects the setting until the interface is up, which is
why a udev `net add` rule does not work (`EOPNOTSUPP`) and `pre-up` does
`ip link set wlan0 up; iw dev wlan0 set power_save off`.

### 6.4 Power: barrel jack for the RTL8812AU

The 2T2R RTL8812AU draws over 400 mA on TX peaks. Powered from micro-USB, board A reset itself during
a sustained download, which is the brownout signature (no panic on the serial console). Use
JP5 = REG and the barrel jack. JP4 (boot mode) stays on SD.

### 6.5 Testing pitfalls

- Never `pkill -f "wpa_supplicant.*wlan0"` inside an `ssh host '...'` command. The pattern also
  matches the remote shell's own command line and kills your session. Use
  `pkill -f "^/sbin/wpa_supplicant .*wlan0"`.
- Root can't write into a `/tmp` file owned by `xilinx` (`fs.protected_regular`). Detached root
  scripts should log to root-owned paths.
- With two interfaces on one subnet, `ping -I wlan0` is not a valid test. Route the default via
  wlan0 and download something, or use `wifi-only-test.sh`.
- A network namespace does not isolate processes. A bare `pkill dhclient` or `pkill wpa_supplicant`
  run through `ip netns exec` still kills every matching process on the board, including eth0's
  dhclient. The board then silently drops its wired address when the lease expires, leaving only the
  PYNQ fallback `192.168.2.99`. Earlier versions of `wifi-adapter-test.sh` did this on the DHCP-failure
  path. It now kills only its own clients, matching their unique config and PID-file paths. A reboot
  restores eth0.
- If a board drops off the wired LAN but the board-to-board link is up, reach it through the other board:
  `ssh -o HostKeyAlias=<its LAN IP> -J xilinx@<other board> xilinx@10.42.0.1` (the AP), or the
  client's `10.42.0.x` address. `HostKeyAlias` checks the host key you already trust for that board.

### 6.6 Small 2.4 GHz dongles: weak reception at moderate signal

Both tiny Edimax adapters work well at short range: as a board-to-board link at -31 dBm they pass
30–39 Mbit/s with 0% loss. Against the home AP at -46 to -51 dBm they struggle:

| Adapter | Board | Home AP found by scan | Home-AP beacons heard in 10 s (≈98 sent) | Home network |
|---|---|---|---|---|
| EW-7611ULB (RTL8723BU) | B, 6.6 | yes, -46 dBm | 37 (37%) | associated after 38 s, DHCP failed |
| N150 (RTL8188EUS) | A, 5.15 | no | — | not attempted (AP not found) |

Ruled out: the beacon interval (100 TU confirmed), exotic rates (1 Mbit/s CCK basic rates), MAC
blocking by the AP (a random MAC changes nothing), the 6.6.162 driver (the stock driver behaves the
same), Bluetooth coexistence (the PYNQ kernels have no Bluetooth support, so the RTL8723BU's BT side is
idle). Telling sign: the boards' scans list about 5 networks while the desktop sees about 30 in the same
room. Leading hypothesis: poor receive sensitivity, likely made worse by noise from the PYNQ board next
to the dongles' tiny antennas. Update: the Alfa RTL8812AU (external antennas) on board A heard 89% of the 2.4 GHz home-AP beacons and passed
82–85 Mbit/s on 2.4 GHz, so the home 2.4 GHz network is usable from the boards; receive quality is what
differs between adapters. The second RTL88x2BU unit (otherwise excellent) also failed to find the home
2.4 GHz network from board B, so the 2.4 GHz problem is at least partly environmental (distance or
obstruction to that radio, or noise around the boards), not only the tiny adapters. Ruled out: the world
regulatory domain (channel 11 has no restriction on the boards; only 12–13 are no-IR). Still to test: a USB
extension cable, and moving a board closer to the home AP.

### 6.7 RTL8188EUS: first probe after power-up fails

At plug-in, and on 1 of 6 boots observed, the N150's first probe fails with `-EAGAIN` during firmware
download. A plain re-bind then "succeeds" but leaves the receiver dead (scans empty), while driver
reloads, which reset the USB device, always work (8/8, plus 10/10 USB-reset re-probes in the standard
test). `board/wifi-probe-recover` plus a udev rule handle this automatically: 8 s after a Realtek/Edimax
USB interface appears, if `rtl8xxxu`/`rtw88` claims it but no driver is bound, it resets the USB device
and re-probes, at most 3 times, logging to the journal (`journalctl -t wifi-probe-recover`).

### 6.8 Bring WiFi up through ifup@wlan0.service, never a bare ifup

Under systemd, udev hotplug runs `ifup@wlan0.service`, which is bound to the network device, so
unplugging or re-probing the adapter runs `ifdown`. A bare `ifup` bypasses that. After the device
vanishes, ifupdown still thinks `wlan0` is configured, the next hotplug `ifup` is refused ("already
configured"), and the new device is left without an address (seen as an AP with no IP and a stale
hostapd failing with "Could not add STA to kernel driver"). All scripts now use
`systemctl stop/start ifup@wlan0.service`. That unit is `Type=simple`, so `systemctl start` returns
immediately and the scripts poll until it reports `exited` before printing state. Verified: resetting the
AP's or the client's dongle re-forms the link in 2–4 s.

### 6.9 dnsmasq and re-created interfaces; stale DHCP leases

- dnsmasq serving one interface binds its DHCP socket to that device, and a re-plugged adapter is a new
  device. The AP stanza now has `post-up systemctl restart --no-block dnsmasq`.
- dhclient falls back to a recorded lease from a previous network and "validates" it by pinging that
  network's gateway, which can succeed over eth0. The configure scripts delete
  `/var/lib/dhcp/dhclient.wlan0.leases` when switching networks.

## 7. Verified results (AC adapters)

5 GHz VHT80, leased and passing traffic over WiFi with the default route via wlan0:

| Kernel | RTL8812AU | RTL8822BU |
|---|---|---|
| 5.15 | ~8.0 MB/s | ~2.4 MB/s |
| 6.6 | ~6.8 MB/s | ~7.4 MB/s |

Reboot and barrel-power cold boot: the driver auto-loaded, wlan0 associated and leased with no
manual step, power-save off.

---

## 8. Board-to-board WiFi link (one board as access point)

One board turns its adapter into a WPA2 access point and the others join it directly; no home network
is involved. Verified with the two tiny Edimax adapters (EW-7611ULB as AP on the 6.6 board, N150 as client
on the 5.15 board): 0% loss at ~1 ms, iperf3 30 Mbit/s one way and 38 Mbit/s the other (steady state; the
first seconds after an idle period run ~5 Mbit/s while rate control ramps up). The link re-forms by
itself after reboots.

```bash
host-tools/deploy-to-board.sh <ap-ip>          # drivers only (no SSID) on each board first
host-tools/deploy-to-board.sh <client-ip>
CHANNEL=1 host-tools/deploy-link.sh '<LINK_SSID>' <ap-ip> <client-ip> [more-client-ips]
```

- The AP gets `10.42.0.1/24`; clients get `10.42.0.10-50` by DHCP with **no default route and no DNS**, so
  their Ethernet routing is untouched. Override the subnet with `SUBNET=10.43.0`.
- The link passphrase is generated randomly into `link-password.txt` (mode 600, never printed) and copied
  to every board as `~/.wifi_link_password`.
- AP side: `board/configure-wifi-ap.sh` writes `/etc/hostapd/wifi-link-wlan0.conf`, an `interfaces.d`
  stanza that starts hostapd through its ifupdown hook, and `/etc/dnsmasq.d/wifi-link-ap.conf`
  (DHCP only, `port=0`, because systemd-resolved owns port 53 on PYNQ).
- AP channels: 2.4 GHz channels 1–11 only (verified on channel 1). Without a loaded regulatory database the
  boards use the world domain. Channels 12–13 are no-IR, and channel 14 is passive-scan with no OFDM.
  Every 5 GHz rule is passive-scan, so a 5 GHz AP can't start. Clients still use 5 GHz normally.
- AP-capable adapters: rtw88 ones (RTL8812AU, RTL8822BU, 2.4 and 5 GHz) and, under rtl8xxxu,
  RTL8723BU/8188F/8192E/8192F/8710B (2.4 GHz). RTL8188EUS is client-only.
- To return a board to the home network: `host-tools/deploy-to-board.sh <ip> '<SSID>'`.

## 9. Telling boards apart: LED patterns

```bash
ssh xilinx@<ip> 'sudo ~/zynq-usb-wifi/board/identify-board.sh <green-LEDs 0-4> <off|red|green|blue|white> [blink]'
```

Lights user LEDs LD0..LDn-1 and both RGB LEDs through the already-loaded PYNQ base overlay
(`download=False`, the FPGA is not reprogrammed). `blink` also blinks the WiFi adapter's own LED when the
driver exposes it (`/sys/class/leds/rtl8xxxu-*`, e.g. RTL8188EUS). A reboot restores PYNQ's default (all four
green LEDs on). In this session board A = 1 green + red, board B = 3 green + blue.

## 10. Standard adapter test

```bash
host-tools/test-adapters.sh '<home-SSID>' <board-ip> [<board-ip> ...]    # results -> results/*.txt
```

Runs `board/wifi-adapter-test.sh` on each board in turn, testing whatever adapter is plugged in, with the
next board serving iperf3 over Ethernet. Per adapter: identity (USB ID, chip, driver copy, bands, AP and
monitor support); probe reliability over 5 USB resets with a scan after each; receive health as the share
of the home AP's beacons heard in monitor mode in 10 s; and a home-network client test inside an isolated
network namespace (connect time, DHCP, signal/rate, 50 pings, iperf3 TX/RX across the LAN, internet
download, 60 s ping stability). The board's persistent WiFi role is restored afterwards. SSIDs, BSSIDs and
passphrases never appear in the results.

## 11. Adapter verdicts (keep / retire)

Criteria: reliable, easy to set up, standard (in-kernel or mainline driver), useful features. Standard-test
result files are in `results/`. Both boards sit at the same spot, a fair distance from the home AP.

| Adapter (MAC) | Verdict | Evidence |
|---|---|---|
| **Alfa RTL8812AU** 2T2R AC (`0bda:8812`, `00:c0:ca:b6:b7:27`) | **keep: best** | Tested on both boards. 5/5 probes each time. 89–93% of home-AP beacons on both bands. 2.4 GHz: 82–88 Mbit/s; 5 GHz: 148–200 Mbit/s; 0% loss. Scans list 15–24 networks. AP-capable. Needs a firm USB connection and the barrel jack (declares 500 mA). |
| RTL8812AU 2T2R AC, first unit (`0bda:8812`, `fc:22:1c:20:05:92`) | **keep** | Verified on both kernels at 5 GHz VHT80, 6–8 MB/s (§7). Browned out board A on micro-USB power; fine on the barrel jack. Not run through the standard test. |
| RTL8822BU AC1200, first unit (`0bda:b812`, `44:01:bb:a5:fa:83`) | **keep** | Verified on both kernels at 5 GHz VHT80, 2.4–7.4 MB/s (§7). Not run through the standard test. |
| RTL88x2BU AC1200, second unit (`0bda:b812`, `00:e0:4c:4c:f6:05`) | **keep for 5 GHz** | Tested on both boards. 5 GHz: 91–92% of beacons, 91–96 Mbit/s TX / 158–202 Mbit/s RX, 0% loss. 2.4 GHz is weak: didn't find the home 2.4 GHz network from board B and couldn't connect from board A (64% of beacons). |
| Edimax EW-7611ULB, RTL8723BU (`7392:a611`) | **keep, weak** | In-kernel driver, 5/5 probes, works well as a short-range board-to-board AP (30–38 Mbit/s). Poor at range: 37% of home 2.4 GHz beacons, couldn't get an address from the home network. 2.4 GHz only. Bluetooth unusable on PYNQ kernels. |
| Edimax N150, RTL8188EUS (`7392:b811`) | **retire** | Needs the out-of-tree rtl8xxxu on both PYNQ images. First probe after power-up is flaky and needs a USB-reset workaround (§6.7). Client-only. Weakest reception: didn't find the home network. |
| Generic RTL8188EUS (`0bda:8179`, `20:0d:b0:1f:f4:35`) | **retire (untested)** | Same chip and driver situation as the N150. Not worth the effort. |

## 12. Reconnaissance commands

```bash
lsusb | grep -iE 'realtek|edimax|0bda|7392'          # which chip
iw dev; ip -br link | grep '^wl'                      # driver bound + interface
modinfo -n rtl8xxxu; modinfo -n rtw_core              # which copy depmod resolves (updates/ wins)
zcat /proc/config.gz | grep -E 'RTW88|RTL8XXXU|COMPACTION|WIRELESS_EXT|LIB80211|GCC_PLUGIN'
modinfo -F vermagic <module>.ko; uname -r             # module/kernel match
sudo wpa_cli -i wlan0 status | grep wpa_state         # supplicant state
sudo dmesg | grep -E 'wlan0:|rtl8xxxu|rtw_'           # auth/assoc/handshake progress
# RX health check: monitor mode on the AP's channel, count frames for 5 s
sudo ip link set wlan0 down; sudo iw dev wlan0 set type monitor; sudo ip link set wlan0 up
sudo iw dev wlan0 set channel 11; sudo timeout 5 tcpdump -i wlan0 -e -n | wc -l
```

---

## 13. Status and handoff notes (as of 2026-11-21)

### 13.1 Where things stand

- Everything in §1 works on both PYNQ images. Adapters hot-swap between boards with no manual steps.
- **Both boards were shut down on 2026-11-20 to be moved.** At shutdown:

  | Board | Image / kernel | Adapter in it | WiFi role |
  |---|---|---|---|
  | A | PYNQ v3.0.1, `5.15.19-xilinx-v2022.1` | second RTL88x2BU (`00:e0:4c:4c:f6:05`) | link client (`10.42.0.x`) |
  | B | PYNQ v3.1.1, `6.6.10-xilinx-v2024.1-g3c0eca68c652` | Alfa RTL8812AU (`00:c0:ca:b6:b7:27`) | link AP (`10.42.0.1`, channel 1) |

  Both were on the barrel jack with JP5 = REG. Neither is joined to the home network. The link needs no
  home network and comes back by itself on boot.
- State on each board:
  - `~/zynq-wifi/` (prebuilt modules and `board/` scripts; `~/zynq-usb-wifi/` on boards deployed after the rename);
  - `~/.wifi_password` and `~/.wifi_link_password` (mode 600);
  - modules in `/lib/modules/<release>/updates/`;
  - the udev rules and helpers;
  - `/etc/network/interfaces.d/wlan0` (the role);
  - `/etc/sysctl.d/90-wifi-dualhome.conf`;
  - `/etc/sudoers.d/90-xilinx-nopasswd`;
  - board B also has the hostapd and dnsmasq configs (§8);
  - extra packages on both: iperf3, tcpdump, hostapd, dnsmasq.
- Retired adapters (§11): Edimax N150 (`7392:b811`) and generic RTL8188EUS (`0bda:8179`).

### 13.2 After a move: finding the boards again

1. **Identify boards by kernel, not by IP.** The LAN addresses came from DHCP (`.68` = A, `.69` = B on the
   old network) and may change or swap. `uname -r` tells them apart: 5.15 = A, 6.6 = B. Every script
   takes the IP as an argument, and none hard-codes it.
2. **Find the new IPs.** Use the router's lease list, or the serial console. Each board's micro-USB
   enumerates as two FTDI ports, and the UART is the second, odd-numbered `ttyUSB`. Numbering depends on
   plug order (it was `ttyUSB1` = A and `ttyUSB3` = B before the move). Run
   `stty -F /dev/ttyUSBn 115200 raw -echo; cat /dev/ttyUSBn`, then log in on the console and run
   `uname -r; ip -br -4 addr`. With no DHCP server, eth0 still has the PYNQ fallback `192.168.2.99/24`.
3. **SSH host keys.** The board host keys don't change, but if the IPs swap or are reused, ssh refuses
   with "REMOTE HOST IDENTIFICATION HAS CHANGED". Clear the stale entry with `ssh-keygen -R <ip>` after
   checking the fingerprint on the serial console (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`).
   Alternatively, use `-o HostKeyAlias=<old-ip>` to keep checking against the key already trusted.
4. **Only on the link?** If a board is off the wired LAN but the link is up, jump through the other board
   (§6.5): `ssh -o HostKeyAlias=<its old LAN IP> -J xilinx@<other board> xilinx@10.42.0.1`.
5. **Different home network at the new spot:** put its passphrase in a file and run
   `host-tools/deploy-to-board.sh <ip> '<SSID>' <that-file>` on each board that should join it. To get
   the link back afterwards, rerun `host-tools/deploy-link.sh` (§8).
6. **Power:** keep JP5 = REG and the barrel jack, which the RTL8812AU adapters need (§6.4). Move JP5 only
   with the board shut down and SW1 off.

### 13.3 Open caveats

- **`board/wifi-adapter-test.sh` cleanup fix (2026-11-20) has only been syntax-checked, not run on a
  board.** Before the fix, a DHCP failure in the test killed eth0's dhclient (§6.5). Board B lost its LAN
  address this way and was reached over the link to shut it down. After the next test run, check that
  `pgrep -af 'dhclient.*eth0'` still shows a process and that eth0 still has its LAN address.
- Not run through the standard test (§10): the first RTL8812AU and the first RTL8822BU. They were only
  checked as in §7.
- 2.4 GHz home-network reception is poor at the boards' old spot for every adapter except the Alfa
  (§6.6). Untested ideas: a USB extension cable, or a spot closer to the AP.
- An AP works on 2.4 GHz channels 1–11 only, because no regulatory database is loaded (§8). Loading
  `regulatory.db` and setting a country was not tried.
- EW-7611ULB Bluetooth doesn't work on the PYNQ kernels.
- Only kernels `5.15.19-xilinx-v2022.1` and `6.6.10-xilinx-v2024.1-g3c0eca68c652` have prebuilt modules.
  `deploy-to-board.sh` refuses any other kernel; build that kernel with §4 first.

### 13.4 Working rules for whoever picks this up

- **Secrets.**
  - `password.txt` (the user's home-WiFi passphrase) and `link-password.txt` (generated) are never read,
    printed or logged. The scripts copy them as files without displaying them.
  - Boards keep them as `~/.wifi_password` and `~/.wifi_link_password` (mode 600). The client config
    holds only the hashed PSK. hostapd needs the link passphrase itself, so
    `/etc/hostapd/wifi-link-wlan0.conf` holds it, also mode 600.
  - Write SSIDs as `[SSID]` / `[LINK_SSID]` and never record AP BSSIDs. Adapter MACs are fine.
  - `.gitignore` keeps both files out of git. When sharing the directory any other way, leave them out:
    `tar --exclude=password.txt --exclude=link-password.txt -czf zynq-usb-wifi.tgz zynq-usb-wifi`.
- **Logging.** Append every user prompt and response to `CLAUDE_CODE_CHAT.md`, with the same redactions.
  Keep this README current.
- **Host PC.** No root on the host and no WiFi testing on the host. Adapters plugged into the host are only
  identified (`lsusb`), then moved to a board for anything that needs root. Install tools only under
  `$HOME/.local` or this directory (§2).
- **Drivers.** Prefer in-tree or mainline-derived drivers (rtw88, rtl8xxxu). The vendor trees in
  `drivers/` are unused fallbacks.
- **On the boards.**
  - Bring WiFi up and down only with `systemctl start|stop ifup@wlan0.service` (§6.8).
  - Never use an unscoped `pkill`: anchor the pattern to the full binary path, or to a file only your
    process uses (§6.5).
  - Keep eth0 up while working on WiFi so you never lose access.
- **Host state needed for rebuilds** lives on disk under `~/.local` (§2), so it survives a shutdown. Nothing
  needed was in `/tmp`. `prebuilt/` already holds working modules for both kernels, so a fresh SD card with
  either image needs only §3.

---

## Licence

The scripts and documentation are MIT. The rtw88 patch, the backported rtl8xxxu and the prebuilt kernel
modules are GPL-2.0, as the Linux code they come from; their sources are lwfinger/rtw88 at the commit in
each `prebuilt/<release>/rtw88/SOURCE.txt` plus `patches/`, and Linux v6.6.162's rtl8xxxu. The firmware
files are Realtek's, under linux-firmware's redistribution licence. See `LICENSE` and `LICENSES/`.
