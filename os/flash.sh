#!/usr/bin/env bash
# Flash Citrus OS ke Poco M3:
#   * boot   -> kernel + initramfs Citrus (partisi fisik boot)
#   * system -> rootfs ext4 Citrus, ditulis ke partisi LOGICAL `system` di
#               dalam `super` lewat fastbootd.
#
# userdata TIDAK disentuh/dihapus — data Android tetap di sana. Untuk kembali
# ke Android cukup pulihkan boot + partisi system dari ROM resmi (butuh mode
# fastbootd/ROM recovery; lihat docs/06-rollback.md).
#
#   bash os/flash.sh                 # boot + system, lalu reboot
#   bash os/flash.sh --boot-only     # hanya boot.img
#   bash os/flash.sh --system-only   # hanya logical system
#
# Env:
#   BOOT_IMG   default build/os/boot-layar.img
#   SYSTEM_IMG default build/os/system-citrus.sparse.img
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

BOOT_IMG="${BOOT_IMG:-$BUILD_DIR/os/boot-layar.img}"
SYSTEM_IMG="${SYSTEM_IMG:-$BUILD_DIR/os/system-citrus.sparse.img}"

DO_BOOT=1
DO_SYSTEM=1
for a in "$@"; do
  case "$a" in
    --boot-only) DO_SYSTEM=0 ;;
    --system-only) DO_BOOT=0 ;;
    --wipe)
      c_yellow "  --wipe diabaikan: skema baru TIDAK menyentuh userdata."
      ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

need fastboot
[ "$DO_BOOT" -eq 1 ] && [ ! -f "$BOOT_IMG" ] && die "boot.img belum ada: $BOOT_IMG (jalankan: make kernel-layar lalu IMAGE=build/kernel-layar/Image OUT_IMG=build/os/boot-layar.img bash os/build-bootimg.sh)"
[ "$DO_SYSTEM" -eq 1 ] && [ ! -f "$SYSTEM_IMG" ] && die "system image belum ada: $SYSTEM_IMG (jalankan: make os-rootfsimg)"

fastboot_get() {
  # getvar mencetak variabel di stderr/stdout; ambil nilainya saja.
  fastboot getvar "$1" 2>&1 | sed -n "s/^$1: *//p" | head -1 | tr -d '\r'
}

wait_fastboot() {
  for _ in $(seq 1 60); do
    fastboot devices 2>/dev/null | grep -q fastboot && return 0
    sleep 2
  done
  return 1
}

enter_bootloader() {
  step "Masuk fastboot (bootloader)"
  if adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{found=1} END{exit !found}'; then
    adb reboot bootloader >/dev/null 2>&1 || true
  elif ! fastboot devices 2>/dev/null | grep -q fastboot; then
    c_yellow "  adb tidak tersedia. Matikan HP, lalu tahan Vol Down + Power ~12 dtk sampai layar fastboot."
  fi
  wait_fastboot || die "HP tidak masuk fastboot."
  printf '  device : %s (userspace=%s)\n' \
    "$(fastboot devices | awk '{print $1; exit}')" "$(fastboot_get is-userspace || true)"
}

enter_fastbootd() {
  step "Masuk fastbootd (userspace fastboot untuk partisi logical)"
  if [ "$(fastboot_get is-userspace || true)" = "yes" ]; then
    printf '  sudah di fastbootd\n'
    return 0
  fi
  fastboot reboot fastboot >/dev/null 2>&1 || true
  if ! wait_fastboot; then
    die "HP tidak masuk fastbootd. Coba dari Android: adb reboot fastboot (butuh USB debugging)."
  fi
  # beri waktu init userspace fastboot selesai
  for _ in $(seq 1 30); do
    [ "$(fastboot_get is-userspace || true)" = "yes" ] && return 0
    sleep 2
  done
  die "fastbootd tidak merespons (is-userspace != yes). Bootloader ini mungkin butuh ROM recovery/fastbootd."
}

enter_bootloader

# --- 1. logical system dulu (lewat fastbootd) --------------------------------
# Sengaja system lebih dulu: kalau bootloader HP tidak punya fastbootd, skrip
# berhenti sebelum boot Citrus ditulis, jadi Android stok tetap utuh dan bisa
# dipulihkan hanya dengan me-reboot. Kalau boot ditulis duluan lalu fastbootd
# gagal, HP akan diam di initramfs karena logical system masih kosong/Android.
if [ "$DO_SYSTEM" -eq 1 ]; then
  enter_fastbootd
  step "Flash logical system / (ext4 Citrus, $(du -h "$SYSTEM_IMG" | cut -f1) sparse)"
  fastboot flash system "$SYSTEM_IMG"
  if [ "$DO_BOOT" -eq 1 ]; then
    step "Kembali ke bootloader untuk flash boot"
    fastboot reboot bootloader >/dev/null 2>&1 || true
    sleep 2
    wait_fastboot || die "HP tidak kembali ke bootloader setelah fastbootd."
  fi
fi

# --- 2. boot (fisik) di bootloader ------------------------------------------
if [ "$DO_BOOT" -eq 1 ]; then
  step "Flash boot Citrus ($(basename "$BOOT_IMG"), $(du -h "$BOOT_IMG" | cut -f1))"
  fastboot flash boot "$BOOT_IMG"
fi

step "Reboot (userdata tidak disentuh)"
fastboot reboot >/dev/null 2>&1 || fastboot reboot bootloader >/dev/null 2>&1 || true
c_green "Selesai. Citrus OS boot dari logical system di dalam super; userdata utuh."
echo "  Cek setelah Wi-Fi tersambung: bash os/verify.sh"
echo "  Pulihkan Android: lihat docs/06-rollback.md (boot + system dari ROM resmi)"
