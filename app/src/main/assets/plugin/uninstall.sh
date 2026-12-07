#!/system/bin/sh
# Dipanggil GrimFox saat plugin dihapus (maks 40 detik)
MODDIR=${0%/*}
sh "$MODDIR/scripts/grimrf.sh" uninstall
wm size reset >/dev/null 2>&1
wm density reset >/dev/null 2>&1
settings delete global display_size_forced >/dev/null 2>&1
settings delete secure display_density_forced >/dev/null 2>&1
settings delete global policy_control >/dev/null 2>&1
