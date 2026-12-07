#!/system/bin/sh
# Tombol "Action" di GrimFox = PEMULIHAN DARURAT + status
MODDIR=${0%/*}
GRF="$MODDIR/scripts/grimrf.sh"

echo "=========================================="
echo "   ZPERFOMANCE - Action"
echo "=========================================="
echo " "
echo "[*] Pemulihan darurat: unfreeze semua app & kembalikan tweak sesi..."
sh "$GRF" restore
echo " "
sh "$GRF" status
echo " "
sh "$GRF" doctor --text
echo " "
echo "Tip: buka WebUI untuk mengatur game, renderer, dan freezer."
