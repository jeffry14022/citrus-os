#!/usr/bin/env bash
# Flash Citrus OS ke HP: image userdata (rootfs) + boot.img (kernel + initramfs).
#
#   bash os/flash.sh                 # userdata + boot, lalu reboot
#   bash os/flash.sh --wipe          # fastboot -w dulu (hapus metadata FBE lama)
#   bash os/flash.sh --boot-only     # hanya boot.img
#   bash os/flash.sh --userdata-only # hanya rootfs
#
# PERINGATAN: menimpa partisi userdata berarti seluruh data Android hilang.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

BOOT_IMG="${BOOT_IMG:-$BUILD_DIR/os/boot-citrusos.img}"
DATA_IMG="${DATA_IMG:-$BUILD_DIR/os/userdata-citrus.img}"

DO_BOOT=1
DO_DATA=1
WIPE=0
for a in "$@"; do
  case "$a" in
    --boot-only) DO_DATA=0 ;;
    --userdata-only) DO_BOOT=0 ;;
    --wipe) WIPE=1 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

need fastboot
[ "$DO_BOOT" -eq 1 ] && [ ! -f "$BOOT_IMG" ] && die "boot.img belum ada: $BOOT_IMG (jalankan: make os-image)"
[ "$DO_DATA" -eq 1 ] && [ ! -f "$DATA_IMG" ] && die "userdata.img belum ada: $DATA_IMG (jalankan: make os-image)"

step "Masuk fastboot"
if ! adb reboot bootloader 2>/dev/null; then
  # Tanpa adb (USB debugging mati setelah wipe), satu-satunya jalan masuk:
  # matikan HP, lalu tahan Vol Down + Power ~12 detik.
  c_yellow "  adb tidak tersedia. Tahan Vol Down + Power ~12 dtk sampai layar fastboot."
fi
for _ in $(seq 1 60); do fastboot devices | grep -q fastboot && break; sleep 2; done
fastboot devices | grep -q fastboot || die "HP tidak masuk fastboot."

if [ "$WIPE" -eq 1 ]; then
  step "Hapus userdata + metadata (erase, tanpa fastboot -w)"
  # Wajib sebelum boot Citrus: kalau tidak, sisa enkripsi FBE Android dan
  # kunci di partisi metadata bisa membuat /data tidak bisa dipakai.
  # Jangan pakai `fastboot -w`: di macOS platform-tools mencoba membuat image
  # f2fs dengan make_f2fs dan gagal ("Cannot generate image for userdata").
  fastboot erase userdata 2>&1 | tail -1
  fastboot erase metadata 2>&1 | tail -1 || true
fi

if [ "$DO_DATA" -eq 1 ]; then
  step "Flash userdata /citrus/rootfs ($(du -h "$DATA_IMG" | cut -f1))"
  fastboot flash userdata "$DATA_IMG"
fi

if [ "$DO_BOOT" -eq 1 ]; then
  step "Flash boot Citrus OS (kernel + initramfs sendiri)"
  fastboot flash boot "$BOOT_IMG"
fi

step "Reboot"
fastboot reboot

c_green "Selesai. Citrus OS menyala tanpa Android; SSH aktif setelah Wi-Fi tersambung."
echo "  Pemulihan Android: bash scripts/13-flash-boot.sh build/stock/magisk_patched-bootstrap.img"
