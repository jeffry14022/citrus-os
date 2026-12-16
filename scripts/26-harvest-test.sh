#!/usr/bin/env bash
# Uji "pemanen": flash satu boot.img, lalu tunggu apakah HP kembali ke fastboot
# SENDIRI. Kalau kembali sendiri, artinya kernel di image itu benar-benar
# sampai userspace dan initramfs pemanen berjalan (ia menulis BCB
# "bootonce-bootloader" lalu reboot). Tidak perlu menekan tombol.
#
#   bash scripts/26-harvest-test.sh build/stock/boot-harvest-stock.img
#   WAIT=180 bash scripts/26-harvest-test.sh build/stock/boot-harvest-halium.img
#
# Hasil yang mungkin:
#   KEMBALI-KE-FASTBOOT  kernel boot sampai userspace, initramfs jalan
#   ADB-Android          kernel boot, tapi ramdisk Android yang jalan
#                         (berarti initramfs kita tidak dipakai)
#   MATI                 tidak ada fastboot maupun adb sampai batas waktu
set -uo pipefail
source "$(dirname "$0")/lib.sh"

IMG="${1:-}"
[ -n "$IMG" ] || die "pakai: bash scripts/26-harvest-test.sh <boot.img>"
[ -f "$IMG" ] || die "image tidak ada: $IMG"
WAIT="${WAIT:-150}"
LOG="$BUILD_DIR/harvest-test.log"

step "Cek fastboot"
fastboot devices 2>/dev/null | grep -q . || die "HP tidak di fastboot (tahan Vol Bawah + Power ±12 detik)"
echo "  $(fastboot devices | awk '{print $1, $2}')"

step "Flash $(basename "$IMG")"
{
  echo "=== $(date '+%F %T') $(basename "$IMG") ==="
  fastboot flash boot "$IMG" 2>&1 | tail -3
} | tee -a "$LOG"
fastboot reboot 2>&1 | tail -1 | tee -a "$LOG"

step "Tunggu $WAIT detik: kembali ke fastboot sendiri?"
t0=$(date +%s)
res="MATI"
while [ $(( $(date +%s) - t0 )) -lt "$WAIT" ]; do
  if fastboot devices 2>/dev/null | grep -q .; then res="KEMBALI-KE-FASTBOOT"; break; fi
  if [ "$(adb get-state 2>/dev/null)" = "device" ]; then res="ADB-Android"; break; fi
  sleep 3
done
dt=$(( $(date +%s) - t0 ))

case "$res" in
  KEMBALI-KE-FASTBOOT)
    c_green "HASIL: KEMBALI-KE-FASTBOOT setelah ${dt}s"
    echo "  -> kernel + initramfs pemanen BERJALAN."
    echo "  -> sekarang panen isi cache (butuh root Android): bash scripts/21-read-boot-dump.sh --full"
    ;;
  ADB-Android)
    c_green "HASIL: ADB-Android setelah ${dt}s"
    echo "  -> kernel boot, tetapi yang jalan ramdisk Android, bukan initramfs kita."
    ;;
  *)
    c_red "HASIL: MATI (tidak ada fastboot/adb dalam ${WAIT}s)"
    echo "  -> kernel tidak sampai userspace."
    echo "  -> tekan Vol Bawah + Power ±12 detik untuk kembali ke fastboot."
    ;;
esac
echo "$res ${dt}s $(basename "$IMG")" | tee -a "$LOG"
