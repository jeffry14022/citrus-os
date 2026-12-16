#!/usr/bin/env bash
# Satu putaran uji boot: flash boot.img -> amati -> pulihkan Android -> baca jejak.
#
# Kenapa ada: setiap uji kernel sebelumnya butuh tangan (tekan Vol Bawah+Power)
# dan mata (melihat logo), karena hasil "kembali ke fastboot" ternyata ambigu —
# ABL juga mengembalikan HP ke fastboot kalau image ditolak. Skrip ini membuat
# hasilnya bisa dibaca mesin:
#
#   DITOLAK  kembali ke fastboot < 15 s  -> bootloader menolak/mengembalikan
#            image sebelum userspace (biasanya header/AVB/DTB)
#   MATI     tidak ada fastboot/adb sampai batas waktu -> kernel macet/mati
#   ADB      Android menyala -> ramdisk Android yang jalan (init kita dilewati)
#   JEJAK    ada tulisan "CITRUS-HARVEST"/"CITRUS-BOOT" baru di ekor `cache`
#            setelah Android dipulihkan -> init kita BENAR-BENAR berjalan
#
# Pemakaian:
#   bash scripts/27-boot-cycle.sh build/stock/boot-harvest-clang.img
#   WAIT=180 bash scripts/27-boot-cycle.sh <boot.img> --no-restore
set -uo pipefail
source "$(dirname "$0")/lib.sh"

IMG="${1:-}"
[ -n "$IMG" ] || die "pakai: bash scripts/27-boot-cycle.sh <boot.img>"
[ -f "$IMG" ] || die "image tidak ada: $IMG"
WAIT="${WAIT:-150}"
RESTORE=1
[ "${2:-}" = "--no-restore" ] && RESTORE=0

STOCK_BOOT="$BUILD_DIR/stock/magisk_patched-bootstrap.img"
LOG="$BUILD_DIR/boot-cycle.log"

ke_fastboot() {
  if fastboot devices 2>/dev/null | grep -q .; then return 0; fi
  if [ "$(adb get-state 2>/dev/null)" = device ]; then
    step "Android hidup — reboot ke fastboot lewat adb (tanpa tombol)"
    adb reboot bootloader >/dev/null 2>&1
  else
    die "HP tidak terdeteksi (adb/fastboot). Tahan Vol Bawah + Power ±12 detik."
  fi
  for _ in $(seq 1 30); do
    fastboot devices 2>/dev/null | grep -q . && return 0
    sleep 2
  done
  die "tidak masuk fastboot"
}

tunggu_adb() {
  for _ in $(seq 1 "$1"); do
    [ "$(adb get-state 2>/dev/null)" = device ] && return 0
    sleep 3
  done
  return 1
}

step "Siapkan fastboot"
ke_fastboot

step "Flash $(basename "$IMG")"
{
  echo "=== $(date '+%F %T') $(basename "$IMG") ==="
  fastboot flash boot "$IMG" 2>&1 | tail -3
  fastboot reboot 2>&1 | tail -1
} | tee -a "$LOG"

step "Amati $WAIT detik"
t0=$(date +%s)
hasil="MATI"
while [ $(( $(date +%s) - t0 )) -lt "$WAIT" ]; do
  if fastboot devices 2>/dev/null | grep -q .; then
    dt=$(( $(date +%s) - t0 ))
    if [ "$dt" -lt 15 ]; then hasil="DITOLAK:$dt"; else hasil="FASTBOOT:$dt"; fi
    break
  fi
  if [ "$(adb get-state 2>/dev/null)" = device ]; then
    hasil="ADB:$(( $(date +%s) - t0 ))"
    break
  fi
  sleep 3
done
echo "$hasil" | tee -a "$LOG"

if [ "$RESTORE" -eq 1 ]; then
  step "Pulihkan Android (boot stok)"
  if ! fastboot devices 2>/dev/null | grep -q .; then ke_fastboot; fi
  fastboot flash boot "$STOCK_BOOT" >/dev/null 2>&1
  fastboot reboot >/dev/null 2>&1
  if tunggu_adb 25; then
    step "Baca jejak di ekor partisi cache"
    adb shell 'su -c "tail -c 2097152 /dev/block/by-name/cache"' > "$BUILD_DIR/cache-tail.bin" 2>/dev/null
    python3 - "$BUILD_DIR/cache-tail.bin" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
head = d[:400].decode(errors="replace").split("\n")
if d and (b"CITRUS-HARVEST" in d[:4096] or b"CITRUS-BOOT" in d[:4096]):
    print("  JEJAK BARU ADA:")
    for l in head[:6]:
        print("   ", l)
else:
    print("  tidak ada jejak baru (init tidak pernah menulis)")
PY
  else
    c_red "  Android tidak menyala dalam 75 s — tekan Vol Bawah+Power lalu flash boot stok manual"
  fi
fi

step "Ringkasan"
case "$hasil" in
  DITOLAK:*) c_red "  DITOLAK dalam ${hasil#*:}s — ABL menolak image ini (header/AVB/DTB)" ;;
  MATI)      c_dim "  MATI — tidak ada fastboot/adb; kernel macet sebelum userspace" ;;
  ADB:*)     c_green "  ADB ${hasil#*:}s — Android menyala (ramdisk Android, bukan init kita)" ;;
  FASTBOOT:*) c_green "  FASTBOOT ${hasil#*:}s — kemungkinan init kita jalan lalu reboot sendiri" ;;
esac
