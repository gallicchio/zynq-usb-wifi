# Claude Code chat log — PYNQ-Z2 WiFi bring-up

Session: 2026-11-19. Passwords and access-point names are redacted as `[REDACTED]`.

---

## User (prompt 1)

> You have two ZYNQ-Z2 devices plugged into USB (for their root terminal) and also on the local network at 192.168.4.68 and 192.168.4.69 through ethernet. They are fresh installs of the PYNQ SD card with the default login and password of `[REDACTED]`. One has pynq_z2_v3.0.1.img and one has pynq_z2_v3.1.1.img. They each have a different WiFi card. I want you use root on the pynq boards to get the WiFi cards working. If you can apt install something, great. If you need to cross compile on this computer, download the necessary tools and do that. All prompts (including this one) and all of your responses should be logged in CLAUDE_CODE_CHAT.md. You should document how you got everything that you did in README.md, which can be shared with people and other agents. Do not log any sensitive information like passwords or access point names. Feel free to install an ssh key for passwordles logins and set up passwordless sudo on the pynq boards. The password for the `[REDACTED]` wifi network is in passwords.txt. If you can get that onto the boards without looking at it yourself, great. Go as far as you can. When everything works on both versions, I

## User (prompt 2, continuation sent mid-turn)

> l'll swap the WiFi cards and you'll get the other to work.

## Claude

I'll start by inspecting the working directory, setting up the chat log, then reaching both boards over SSH to identify their WiFi hardware.

Got it. The full goal is both cards working on both PYNQ versions, with a card swap after the first round. Let me set up the chat log first, then reach the boards.

Both boards answer on the network and I have pexpect for the initial password login. Installing my SSH key on both boards now.

Key installed on both. Now gathering hardware and OS info from both boards in parallel.

Board .68 is PYNQ v3.0.1 (kernel 5.15) with an RTL8812AU dongle, board .69 is PYNQ v3.1.1 (kernel 6.6) with an RTL88x2BU dongle. Both have internet. Neither has passwordless sudo yet, so I'll set that up and then probe kernel config and module support.

## User (prompt 3, sent mid-turn)

> If you need to install things like cross compilers, do that either in $HOME/.local or in this project working directory. Similarly for linix or other driver code and builds.

## Claude

Both boards already have cfg80211 and mac80211 built into the kernel, a gcc toolchain on board, and what looks like a kernel build directory under /lib/modules. If that build directory is complete, I can compile the drivers natively on each board. Checking that now, and noting your instruction: anything I install on this host goes in $HOME/.local or the project directory.

The build trees on both boards have headers, Module.symvers and .config but lack the compiled helper tools (fixdep, modpost), so I'll need to run `make modules_prepare` on each board first. PYNQ's own Wifi class uses ifupdown with wpa-ssid/wpa-psk in /etc/network/interfaces.d, so I'll configure WiFi the same way to stay compatible. Next: install build prerequisites on both boards, clone the two driver repos into the project directory, and copy the password file to the boards unread.

The 8812au repo clone failed because that GitHub repo no longer exists under that name, and the scp failed because the shell's working directory had moved into drivers/. The kernel build trees also lack a couple of source files that `modules_prepare` would need, so I'll test an actual trivial module build to see exactly what breaks. Fixing all three now.

## User (prompt 4, sent mid-turn)

> I just plugged in a 3rd WiFi card, but to this desktop. I want that to work on both pynq boards also.

## Claude

Two findings from the test build. On the v3.0.1 board (kernel 5.15) the header tree is missing generated ARM headers, and on the v3.1.1 board (kernel 6.6) the kernel was built with GCC 12 and the on-board GCC 11 rejects its stack-protector flags. Native builds would need patching the trees and would take 30+ minutes per driver, so I'm switching to cross-compiling on this host with full kernel sources, which handles all three cards cleanly. Tools go in $HOME/.local, driver code in the project directory.

First, identifying the third card you just plugged in, and kicking off the downloads.

## User (prompt 5, sent mid-turn)

> Is there a reason that you're pulling from random githib sites for drivers rather than building from the linux kernel source?

## Claude

Good question, and it changes the plan. Here's the situation per card:

- **Edimax EW-7611ULB (RTL8723BU)**, the card you just plugged in: supported by the in-tree `rtl8xxxu` driver, which both PYNQ kernels already ship as a module. It should work with no build at all.
- **RTL88x2BU (RTL8822BU)**: in-tree `rtw88_8822bu` exists since Linux 6.2, so the v3.1.1 board's 6.6 kernel has the source but PYNQ did not enable it. The v3.0.1 board's 5.15 kernel has no USB support in rtw88 at all.
- **RTL8812AU**: no in-tree driver in either kernel. Mainline only gained `rtw88_8812au` in Linux 6.14 (2025).

So for the two Realtek AC cards I'll use the mainline `rtw88` driver code rather than vendor drivers. The lwfinger/rtw88 repo is the upstream kernel driver packaged to build against older kernels, with firmware from the official linux-firmware tree. That gives one driver family for both cards on both kernels. I'll keep the two vendor-driver clones only as a fallback and drop them if rtw88 works.

Starting the downloads and checking firmware and driver tables on the boards.

The Xilinx GitHub tags are 5.15.0 and 6.6.0 bases, not the exact 5.15.19 and 6.6.10 the boards run, so I'll use kernel.org stable tarballs of the exact versions as the source base and overlay each board's own headers, config and Module.symvers on top. Both boards already have the rtw8822b firmware and the rtl8723bu firmware, and rtl8xxxu lists the Edimax USB ID. Starting the kernel.org downloads and inspecting the rtw88 build setup.

The 6.6 tree is fully prepared and every regenerated header matches the board's byte for byte. The 5.15 tree matched too but stopped before building modpost: that kernel uses a GCC plugin for per-task stack protection, and the plugin needs the gmp/mpfr/mpc headers that this host lacks. I'll pull those headers from Ubuntu packages into ~/.local and retry, while starting the rtw88 build against the 6.6 tree.

Three items to handle: the 5.15 asm-offsets.h now differs after the plugin-enabled rerun, and rtw88 fails on 6.6 because `ieee80211_purge_tx_queue` was only exported by mac80211 in a newer kernel. Inspecting both.

The 5.15 asm-offsets difference is important: my toolchain has GCC plugin headers, so olddefconfig silently enabled CONFIG_GCC_PLUGINS and per-task stack protection, which the Xilinx build never had. That changes struct thread_info layout and the canary scheme, so I must force it off and re-prepare the 5.15 tree. Separately, rtw88 needs a small compat shim for ieee80211_purge_tx_queue on kernels older than 6.13.

The 5.15 tree is now correctly prepared with GCC plugins disabled. Now reading the rtw88 code to write the compat shim.

Shim applied and saved as a patch. Building rtw88 for both kernels in parallel.

The 6.6 build produced 35 modules with the right vermagic. The 5.15 build hit three older-kernel API gaps (device_get_mac_address, FIELD_PREP_CONST, SDIO ID macros). Gathering the details to write minimal compat fixes.

Now applying the three compat fixes and rebuilding for 5.15, while in parallel writing the board-side install and WiFi-config scripts and deploying the finished 6.6 build to board .69.

Two things to handle: the 5.15 build fails only in the SDIO code (which needs 6.4+ locking helpers and is irrelevant on PYNQ), so I'll add a Makefile switch to skip SDIO and PCI modules. On board .69 the driver loaded but the device probe failed with ENOMEM inside ieee80211_register_hw after the driver's "switch to USB 3 mode" re-enumeration. Getting the full trace and retrying with that switch disabled (the Zynq USB port is USB 2 only, so the switch is pointless).

The ENOMEM is a mac80211 order-5 (128 KB contiguous) allocation in ieee80211_txq_setup_flows failing because the board's memory had fragmented after 40 minutes of apt and other activity. That is inside the built-in kernel, not the driver, so the fix is to compact memory before the probe. Testing that on .69 now, and checking the 6.6 rebuild result.

Two problems found. The PYNQ kernels appear to lack memory compaction (no compact_memory sysctl), so I'll test dropping page caches to free contiguous blocks before re-probing. And my build script aborted the 6.6 run on a clean build because an output filter returned non-zero under pipefail, so the 6.6 prebuilt directory is empty. Fixing both now, plus aligning the FIELD_PREP_CONST shim with the repo's own form.

Memory compaction is compiled out of both PYNQ kernels, so dropping page caches is the right tool, and it worked: the adapter probed and wlan0 now exists on .69. Both prebuilt sets are rebuilt (20 USB modules each). Next I'll make the install script handle this automatically (udev hot-plug helper that drops caches before the driver loads, and disables the pointless USB-3 mode switch), then deploy to both boards.

Both boards now have a working wlan0 through rtw88: the RTL8822BU on the v3.1.1 board and the RTL8812AU on the v3.0.1 board, with the hot-plug helper firing as intended. Now configuring the WiFi connection on both boards using the password file (I never read it).

Both boards associated with the access point on 5 GHz at 80 MHz. The v3.0.1 board (RTL8812AU) got a DHCP lease, the v3.1.1 board (RTL8822BU) did not get an offer on the first try, and the ping test was meaningless because both boards have eth0 on the same subnet and answer ARP for every address on any interface. I'll set per-interface ARP behaviour, retry DHCP on .69, and run a real WiFi-only test on .68 by taking eth0 down with a self-restoring script.

Board .69 now has a WiFi DHCP lease. The test on .68 is inconclusive: the ssh session over the wlan0 address connected but then stalled once eth0 went down, and the host's ARP entry for that address ended up unresolved, which points at a WiFi receive-path issue, possibly power save. The test script restores eth0 on its own, so I'll read its results over the wire and check power-save state.

Board .69's WiFi path is confirmed working end to end: the host reaches its wlan0 address with ARP resolving to the WiFi MAC. For .68 the host's ARP points at the eth0 MAC, so that ping proved nothing, and the test log is missing. Checking what actually happened on .68 and running direct internet tests over wlan0 on both boards.

Board .69 (RTL8822BU) is fully verified: pings and a 44 MB download at about 7.4 MB/s all went over wlan0. Board .68 looks like it rebooted during my test and my session dropped again during the WiFi download, so I suspect a kernel crash under WiFi load with the 8812AU on 5.15. Checking its boot history and setting up serial-console capture so I can catch any panic.

Board .68 did reboot (uptime 2 minutes), and no kernel log survived. Since the kernel's panic setting would hang rather than reboot, a hardware reset such as a USB power brownout from the power-hungry 8812AU under load is my leading suspicion. I'll capture both serial consoles on the host, identify which is which, and then reproduce under load to see whether a panic or a silent restart appears.


## User (prompt 6, sent mid-turn)

> Both PYNQ-Z2 boards are plugged in with the barrel adapter. Do I need to flip a jumper or switch to power them off of that rather than USB?

## Claude

Explained JP5 selects the power source (set to REG for the barrel jack, 7-12 V; USB otherwise), JP4 is the separate boot-mode jumper (leave on SD). Noted this is directly relevant: the RTL8812AU's >400 mA TX peaks can brown out the weaker micro-USB supply, which matches board A resetting during a WiFi download. Re-ran the load test on board A with power-save off and it did not reset (44 MB at ~8 MB/s, no serial output).

## User (prompt 7, sent mid-turn)

> Let me know when i should move the jumper to REG. If it will power off the board, you should do a shutdown.

## Claude

Confirmed: move the jumper with the board off, because switching the source live can brown out the rails mid-write and corrupt the SD card. First proved reboot-persistence on board B (soft reboot: rtw88 auto-loaded, wlan0 associated and leased with no manual step, power-save off). Then cleanly powered off both boards and told the user to: slide SW1 off, move JP5 to REG, confirm the barrel adapter, slide SW1 on; leave micro-USB connected for the serial console.

## User (prompt 8, sent mid-turn)

> They should both be booting

## Claude

Both boards came back on barrel power and verified:
- Board A (.68, 5.15, RTL8812AU): wlan0 auto-connected, associated at -48 dBm, power-save off, clean boot, no brownout.
- Board B (.69, 6.6, RTL8822BU): wlan0 auto-connected, associated at -51 dBm, power-save off.

Wrote README.md documenting the full approach (reproducible build + fast deploy path, all gotchas). Both AC adapters' modules are installed on both boards, so swapping the two cards between boards needs no further work; the third card (RTL8723BU) uses the in-tree rtl8xxxu driver and the existing Wi-Fi connection config.

## User (prompt 9)

> Does a ZC706 board have USB A to plug in a wifi card like this? What about ZC706 knockoff boards on AliExpress?

## Claude

Answered from hardware knowledge: the genuine ZC706 has no USB-A host port, only a USB 2.0 OTG micro-AB connector (ULPI PHY to the Zynq PS), plus separate USB-UART and USB-JTAG that cannot host devices. A USB-A WiFi dongle needs a micro-B OTG-to-USB-A adapter, with VBUS current and device-tree host mode as caveats, and no official PYNQ image (PetaLinux/Yocto + cross-compiled rtw88). For AliExpress knockoffs: varies per board, check for a populated ULPI PHY, a host-capable connector, and VBUS; many expose only USB-UART.

## User (prompt 10)

> Cards swapped.

## Claude

Verified the swap in both directions, each adapter auto-loading the correct module on hot-plug and associating:
- Board A (.68, 5.15) now RTL8822BU -> rtw_8822bu, associated, DHCP .73, ping 8.5 ms, WiFi download ~2.4 MB/s.
- Board B (.69, 6.6) now RTL8812AU -> rtw_8812au, associated, DHCP .72, ping 7.7 ms, WiFi download ~6.8 MB/s.

Full cross-product now proven: RTL8812AU and RTL8822BU each work on both the 5.15 and 6.6 kernels. The third card (RTL8723BU) remains ready via the in-tree rtl8xxxu driver plus the existing connection config and hot-plug helper.

## User (prompt 11)

> Try now. You've got two of the small adapters, which may or may not be the same. Get both to work on both boards.

## Claude

The two small adapters are different chips: an Edimax N150 (7392:b811, RTL8188EUS) on board A and an Edimax EW-7611ULB (7392:a611, RTL8723BU) on board B. The EW-7611ULB bound to the in-tree rtl8xxxu and associated, but the WPA 4-way handshake timed out (deauth reason 15). Turning 802.11 power-save off before the handshake fixed it; the AP was then joined on 2.4 GHz. The N150 had no driver on the 5.15 kernel.

## User (prompt 12, sent mid-turn)

> I plugged in 3 new adapters into the desktop. Cross compile whatever you need to cross compile to get all of these to work on the PYNQ boards too. Some may or may not be redundant.

## Claude

Only two new adapters enumerate on the desktop: a generic RTL8188EUS (0bda:8179, same chip as the N150) and another RTL88x2BU (0bda:b812, already covered by rtw88). A third adapter never appeared in lsusb.

For RTL8188EUS on 5.15: the kernel's own staging r8188eu lists the N150 ID but is wext-only, and the PYNQ 5.15 kernel is built without CONFIG_WIRELESS_EXT/WEXT_PRIV/LIB80211, so it cannot work there even after build fixes. Instead I backported mainline rtl8xxxu (which gained RTL8188EU support in 6.0) to 5.15 with a reproducible, assertion-checked transform script (host-tools/backport-rtl8xxxu-to-5.15.py). The driver binds the N150 and loads firmware, but authentication times out.

## User (prompt 13, sent mid-turn)

> In the future, I'll give you a fresh PYNQ board or fresh SD card and tell you to install all of this on it, so be sure to document everything you'll need to do that.

## User (prompt 14, sent mid-turn)

> Keep going.

## Claude

Added a one-shot path for fresh boards: host-tools/bootstrap-board.py (SSH key + passwordless sudo via the image's default login), host-tools/deploy-to-board.sh (copies prebuilt modules and scripts, copies the passphrase file unread, installs drivers, configures WiFi), and board/install-wifi-drivers.sh (installs rtw88 + rtl8xxxu, firmware, modprobe and udev config). Power-save-off now happens in an ifupdown pre-up hook so it is already off during the handshake.

Switched rtl8xxxu for both kernels to the 6.6.y long-term source (v6.6.162), which carries stable fixes the boards' 6.6.10 lacks, including "Fix RX skb size for aggregation disabled" and "retry firmware download on error". Built as an out-of-tree override for 6.6.10 and via the backport for 5.15.

Diagnosis of the remaining 2.4 GHz failures: both small adapters now time out on authentication, the stock 6.6.10 driver fails the same way, and a random MAC does not help, so neither the new driver nor AP blocking is the cause. The 2.4 GHz network is plain WPA2-PSK/CCMP serving 3 other clients. In monitor mode on channel 11 the EW-7611ULB received only 19 of ~49 AP beacons in 5 s despite a -36 to -46 dBm signal, and the N150 received 1 frame in 5 s. This points to receiver desensitization from nearby noise (dongles plugged directly into the PYNQ USB-A port), with the N150 additionally much worse. Asked the user for two physical tests: a USB extension cable for the small dongles, and swapping the two small adapters between boards.

After restoring both boards to the 6.6.162 driver, the EW-7611ULB on board B reached wpa_state=COMPLETED (-46 dBm, TX MCS 7), but the data path is unusable: pings to the internet fail and a download stalled at 5 KB. This matches the measured receive loss. README updated with all of the above, the one-shot fresh-board deploy, and the rtl8xxxu backport.

## User (prompt 15)

> Can the PYNQ-Z2 board talk to each other through the wifi? Can one be set up as an access point or do some peer to peer thing?

## Claude

Yes, three ways (checked against driver source and `iw list`): through the existing home AP; one board as a WPA2 access point (hostapd + dnsmasq, both apt-installable) with the other joining; or ad-hoc / Wi-Fi Direct (rtw88 only). AP mode: rtw88 adapters yes (2.4 + 5 GHz), RTL8723BU yes (2.4 GHz), RTL8188EUS no (client only). Recommended a 5 GHz AP on an AC adapter.

## User (prompt 16)

> Can it be done with the tiny wifi adapters currently plugged into each of them? Try it.

## Claude

Yes. Board B's EW-7611ULB (RTL8723BU) runs as a WPA2 access point on channel 1 (world regulatory domain blocks AP on 10-14) at 10.42.0.1 with DHCP-only dnsmasq (systemd-resolved owns port 53); clients get no default route. Board A's N150 joined on the first try: 0% ping loss at ~1 ms, steady-state iperf3 30 Mbit/s A->B and 38 Mbit/s B->A (the first run after idle is ~5 Mbit/s while rate control ramps from 1 Mbit/s). New scripts: board/configure-wifi-ap.sh, host-tools/deploy-link.sh (random link passphrase in link-password.txt, never printed).

After a reboot the N150's first probe failed (-EAGAIN) and a plain re-bind left its receiver dead (scans empty), while 8 clean driver reloads all worked. Root cause pattern: a failed first probe after power-up followed by a re-bind without USB reset. Added board/wifi-probe-recover + a udev rule: if a Realtek/Edimax WiFi interface has no driver 8 s after it appears, reset the USB device and re-probe (max 3 times). Verified by forcing it; then 4 consecutive reboots formed the link automatically. Also fixed dhclient reusing a stale lease from the previous network (lease file is now cleared when switching networks).

## User (prompt 17, sent mid-turn)

> One of these little adapters seems bad and the other one better. These are nice because they are small, but they have caused problems before. If one is bad and isn't really worth the trouble, let me know. Unfortunately, I can't tell the difference between the boards, and they've been swapped around. The two tiny WiFi adapters also look nearly identical. You'll need to light one light or three lights or blink them in some distinguishing pattern to let me know which board is which. I'm happy marking one with a label that explains the difficulty that you're encountering and never bringing that adapter out again. If you do the same set of tests for all of the adapters plugged into USB into the desktop, we can also potentially eliminate some of the more troublesome ones from consideration in future projects. If you need root, though, I'd prefer to just wait to plug them into the PYNQ boards where you have root.

## User (prompt 18, sent mid-turn)

> A card can be rejected for being unreliable in addition to difficult to set up or very non-standard. I'm happy to cut down on my large collection of WiFi cards that I never use because they've caused trouble in the past.

## Claude

Identification via board/identify-board.sh (PYNQ base overlay, download=False): board A (PYNQ v3.0.1) shows 1 green LED + both RGB LEDs red, with the N150's own LED blinking fast; board B (PYNQ v3.1.1) shows 3 green LEDs + both RGB LEDs blue.

Wrote a standard adapter test (board/wifi-adapter-test.sh, run via host-tools/test-adapters.sh): identity, 5 USB-reset re-probes with scan check, monitor-mode beacon reception per band, and a home-network client test inside an isolated network namespace (connect time, DHCP, ping, iperf3 to the other board over the wired LAN, internet download, 60 s stability). Desktop adapters will be tested once plugged into the boards (desktop testing would need root).

Standard test results for the two tiny adapters (after fixing a bug that skipped tests): both passed 5/5 USB-reset re-probes with a live receiver. EW-7611ULB on board B: found the home AP at -46 dBm, heard 37% of its beacons (interval confirmed 100 TU), associated after 38 s, DHCP failed. N150 on board A: did not find the home AP at all. Both work well on the board-to-board link at -31 dBm, so the shared weakness is reception at moderate signal; Bluetooth coexistence ruled out (no Bluetooth in the PYNQ kernels). Boards' scans list ~5 networks vs ~30 seen by the desktop.

Robustness fixes found while testing: dnsmasq stays bound to a vanished interface after the AP dongle is re-probed (now restarted on every AP bring-up); bare `ifup` left ifupdown state stale after a device vanished, so hot-replug left the AP without an address (all scripts now use ifup@wlan0.service and wait for it to finish). Verified: resetting either dongle re-forms the link in 2-4 s.

Verdict: retire the Edimax N150 (RTL8188EUS): needs an out-of-tree driver on both PYNQ images, flaky first probe after power-up requiring a USB-reset workaround, client-only, weakest reception. Keep the EW-7611ULB (RTL8723BU) for short-range use: in-kernel driver, reliable probing, works as an AP, but weak at moderate signal. The generic RTL8188EUS (0bda:8179) on the desktop is the same chip as the N150 and likely shares its problems; it still needs the standard test.

## User (prompt 19)

> The boxes for the "Edimax N150" and "Edimax EW-7611ULB" look nearly identical. One claims that it also supports bluetooth. Which one is that?

## Claude

The EW-7611ULB (the keeper) is the Bluetooth one; it reports itself as "Edimax Wi-Fi N150 Bluetooth4.0 USB Adapter". The N150 (EW-7811Un V2, the one to retire) is WiFi-only. Bluetooth does nothing on these boards (no Bluetooth in the PYNQ kernels).

## User (prompt 20)

> I am 95% sure that I pulled out the Edimax N150 and kept the Edimax EW-7611ULB in. Check that.

## Claude

Confirmed: board B still had the EW-7611ULB (same MAC as the tested unit), board A had no USB adapter, and the desktop had neither Edimax.

## User (prompt 21)

> Is the one that I just pulled out of the desktop the one that is expected to fail in the same way as the N150? If so, I won't bother putting it into a PYNQ.

## Claude

Yes: the adapter removed from the desktop was the generic RTL8188EUS (0bda:8179), the same chip as the N150. It shares the chip-level problems (out-of-tree driver on both PYNQ images, client-only); the start-up flakiness and weak reception were measured on the N150 and not confirmed on this unit. Skipping it is reasonable.

## User (prompt 22)

> I plugged in adapters to each of the PYNQ boards. Make them work and then I'll swap them.

## Claude

Board B got the second RTL88x2BU unit (MAC 00:e0:4c:4c:f6:05): rtw_8822bu loaded and the board came back as the link AP by itself. Standard test: 5/5 probes, 92% of 5 GHz home-AP beacons heard, connected in 7.9 s, 0% ping loss, iperf3 96 Mbit/s TX / 158 Mbit/s RX to the LAN, 8.4 MB/s internet, 0% loss over 60 s. Its scan did not find the home 2.4 GHz network either, so the 2.4 GHz trouble is not only the tiny adapters. Checked and ruled out the world regulatory domain: channel 11 carries no restriction on the board (only 12-13 do). The standard test now merges three scans before deciding which bands the home AP is visible on.

Board A got the RTL8812AU: it enumerated, loaded firmware, then dropped off USB 0.5 s after the radio powered up, and nothing is detected on the port even after re-binding the USB host controller (PHY integrity check passes, over-current counter 0). Asked the user to reseat it and confirm JP5 = REG with the barrel adapter on board A.

## User (prompt 23)

> Try again with the RTL8812AU. It is on barrel power (REG and barrel plugged in). I changed to a different cable that seemed tighter.

## Claude

Detected and working. It is a different RTL8812AU unit from the first (MAC prefix 00:c0:ca, Alfa Network); it joined board B's link by itself (MCS 15, ~1.6 ms). Standard test on board A: 5/5 probes, scans list 20-24 networks (others: 5-8), 89% / 93% of home-AP beacons on 2.4 / 5 GHz, home 2.4 GHz iperf3 85 TX / 82 RX Mbit/s, home 5 GHz 200 TX / 155 RX Mbit/s, internet 7.1 / 15.9 MB/s, 0% loss everywhere. Its absolute signal readings are inflated (rtw88 RTL8812AU RSSI quirk). Conclusion: the home 2.4 GHz network is reachable from the boards; the 2.4 GHz failures come from weaker receivers. README verdicts updated. Ready for the swap.

## User (prompt 24)

> It is an ALFA. Both adapters swapped.

## Claude

Hotplug handled the swap with no intervention: board A came up as link client with the second RTL88x2BU, board B as the link AP with the Alfa RTL8812AU. Standard test after the swap: Alfa RTL8812AU on board B: 5/5 probes, 93% / 91% of beacons on 2.4 / 5 GHz, home 2.4 GHz 88 TX / 54 RX Mbit/s, home 5 GHz 148 / 193 Mbit/s, 0% loss. Second RTL88x2BU on board A: 5/5 probes, 5 GHz 91 / 202 Mbit/s with 0% loss, but 2.4 GHz only 64% of beacons and it failed to connect. Both adapters work on both kernels; the second RTL88x2BU is a 5 GHz adapter in practice.

## User (prompt 25, sent mid-turn)

> By my count, it seems we have 4 good adapters and one weak, but acceptable adapter. I will put the two that I no longer want to waste time on out to pasture.

## Claude

Agreed: four good adapters (two RTL8812AU including the Alfa, two RTL88x2BU/8822BU), one weak but acceptable (EW-7611ULB), and two to retire (the Edimax N150 and the generic RTL8188EUS 0bda:8179). Caveat: the second RTL88x2BU is weak on 2.4 GHz, so use it on 5 GHz. README §11 updated with MAC addresses so units of the same model can be told apart.

## User (prompt 26)

> Shut down both PYNQ-Z2s. I'll turn them off and move them.

## Claude

Both boards are shut down and safe to power off: each serial console printed `reboot: System halted`, and neither answers on the network. The Zynq can't cut its own power, so the power LED stays on until you switch it off.

Board B had dropped off the wired LAN. It answered only over the WiFi link, so I shut it down through board A. The cause was a bug in my test script. When a DHCP attempt failed, it ran `pkill dhclient` inside the test network namespace. A network namespace doesn't isolate processes, so that also killed eth0's dhclient. This happened during the EW-7611ULB test on board B, and board B lost its LAN address when the lease expired. I fixed `board/wifi-adapter-test.sh` to kill only the test's own clients, and added the pitfall to README §6.5. A reboot restores eth0, and none of the test results are affected.

## User (prompt 27)

> Write any notes that would be relevant for me or for other agents setting things up. I'm going to turn off this computer.

## Claude

Added README §13, "Status and handoff notes", with a pointer at the top of the README:
- **13.1 Where things stand:** which adapter and role each board had at shutdown, what's installed on each board, and the retired adapters.
- **13.2 After a move:** identify boards by `uname -r` rather than IP, find new IPs from the router or serial console, handle changed SSH host keys, reach a board over the link, join a different home network, and keep the barrel power.
- **13.3 Open caveats:** the test-script fix is untested on hardware, two adapters have no standard-test run, 2.4 GHz reception is weak at the old spot, an AP works only on 2.4 GHz channels 1–11, and only two kernels have prebuilt modules.
- **13.4 Working rules:** secret handling (including leaving both password files out when sharing), logging, no root or WiFi testing on the host, in-tree drivers first, ifup@ only, no unscoped pkill.

I also corrected §8. The boards' recorded `iw reg get` output shows AP channels 1–11 are usable (it previously said 1–9), and every 5 GHz rule is passive-scan, so a 5 GHz AP can't start. Nothing worth keeping was in `/tmp`, and the rebuild inputs under `~/.local` are on disk. The project memory points at §13.
