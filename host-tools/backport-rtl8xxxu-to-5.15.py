#!/usr/bin/env python3
"""Backport the Linux 6.6.y (6.6.162) rtl8xxxu driver (mac80211, supports RTL8188EU/8188F/8192F/8710B/8723B...)
so it builds as an out-of-tree module against the PYNQ v3.0.1 kernel (5.15.19).

usage: backport-rtl8xxxu-to-5.15.py <pristine-6.6.y-rtl8xxxu-dir> <output-dir>

Why: the 5.15 in-tree rtl8xxxu has no RTL8188EU support, and the 5.15 staging r8188eu driver is
wext-only while the PYNQ kernel is built without CONFIG_WIRELESS_EXT, so it cannot work at all.
Every transform below maps a mac80211 API that changed between 5.15 and 6.6 back to its 5.15 form;
each is asserted to match so a changed upstream source fails loudly instead of building wrongly.
"""
import os, re, shutil, sys

src, dst = sys.argv[1], sys.argv[2]
if os.path.exists(dst):
    shutil.rmtree(dst)
shutil.copytree(src, dst)

def edit(fname, old, new, count=1, regex=False):
    p = os.path.join(dst, fname)
    s = open(p).read()
    if regex:
        s2, n = re.subn(old, new, s)
    else:
        n = s.count(old); s2 = s.replace(old, new)
    if n == 0 or (count is not None and n != count):
        sys.exit(f"backport: pattern matched {n} times (expected {count}) in {fname}: {old!r}")
    open(p, 'w').write(s2)
    print(f"  {fname}: {n}x {old[:60]!r}")

# 1. bitfield helpers (FIELD_GET, u32_get_bits, le32_encode_bits ...) exist in 5.15 but are not pulled in implicitly
edit('rtl8xxxu.h', '#include <asm/byteorder.h>', '#include <asm/byteorder.h>\n#include <linux/bitfield.h>')
# 2. 6.0 multi-link: per-link station data moved to sta->deflink
edit('rtl8xxxu_core.c', 'sta->deflink.', 'sta->', count=None)
# 3. 6.0 multi-link: vif-wide assoc/aid moved from bss_conf to vif->cfg
edit('rtl8xxxu_core.c', r'(\bvif)->cfg\.(assoc|aid)\b', r'\1->bss_conf.\2', count=None, regex=True)
# 4. 6.0: ieee80211_beacon_get() gained a link_id argument
edit('rtl8xxxu_core.c', 'ieee80211_beacon_get(hw, vif, 0)', 'ieee80211_beacon_get(hw, vif)')
# 5. 6.0: conf_tx gained link_id
edit('rtl8xxxu_core.c', 'struct ieee80211_vif *vif,\n\t\t\t    unsigned int link_id, u16 queue,', 'struct ieee80211_vif *vif,\n\t\t\t    u16 queue,')
# 6. 6.0: bss_info_changed 'changed' widened from u32 to u64
edit('rtl8xxxu_core.c', 'struct ieee80211_bss_conf *bss_conf, u64 changed)', 'struct ieee80211_bss_conf *bss_conf, u32 changed)')
# 7. 6.0: start_ap gained a link_conf argument (unused by this driver)
edit('rtl8xxxu_core.c', 'static int rtl8xxxu_start_ap(struct ieee80211_hw *hw, struct ieee80211_vif *vif,\n\t\t\t     struct ieee80211_bss_conf *link_conf)',
     'static int rtl8xxxu_start_ap(struct ieee80211_hw *hw, struct ieee80211_vif *vif)')
# 8. 6.2: ieee80211_handle_wake_tx_queue does not exist; 5.15 drivers without wake_tx_queue use .tx directly
edit('rtl8xxxu_core.c', '\t.wake_tx_queue = ieee80211_handle_wake_tx_queue,\n', '')
# 9. 5.15 builds with -std=gnu89: no declarations inside for() (6.6.y firmware-download retry loop)
edit('rtl8xxxu_core.c', 'for (int retry = 5; retry >= 0 ; retry--) {', '{ int retry; for (retry = 5; retry >= 0 ; retry--) {')
edit('rtl8xxxu_core.c', '			dev_dbg(dev, "%s: retry firmware download\\n", __func__);\n\t}\n', '			dev_dbg(dev, "%s: retry firmware download\\n", __func__);\n\t} }\n')
print("backport transforms applied ->", dst)
