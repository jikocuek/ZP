#!/system/bin/sh
# Dijalankan GrimFox saat BOOT_COMPLETED (late_start) & re-ignite.
MODDIR=${0%/*}

# tunggu sistem benar-benar siap
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 120 ]; do sleep 2; i=$((i + 1)); done
sleep 5

# boot: pulihkan sesi lama (crash-safe), terapkan renderer global, jalankan daemon
sh "$MODDIR/scripts/grimrf.sh" boot >/dev/null 2>&1
