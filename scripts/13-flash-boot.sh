#!/usr/bin/env bash
# Flash boot.img (hasil patch Magisk) dengan deteksi slot dan verifikasi setelah boot.
# Pemakaian: bash scripts/13-flash-boot.sh <magisk_patched.img>
set -euo pipefail
source "$(dirname "$0")/lib.sh"

IMG="${1:-}"
[ -n "$IMG" ] || die "Pemakaian: bash scripts/13-flash-boot.sh <patched-boot.img>"
[ -f "$IMG" ] || die "File tidak ada: $IMG"
need adb fastboot

step "Validasi image"
printf '  file   : %s\n' "$IMG"
printf '  ukuran : %s\n' "$(du -h "$IMG" | cut -f1)"
IMG_SHA="$(shasum -a 256 "$IMG" | cut -d' ' -f1)"
if [ -f "$IMG.verified" ] && [ "$(sed -n 's/^sha256=//p' "$IMG.verified")" = "$IMG_SHA" ]; then
  c_green "Image ini sudah diverifikasi 'make patch' (init = magiskinit)."
elif [ -f "$IMG.verified" ]; then
  c_red "PERINGATAN: isi file .verified tidak cocok dengan image ini."
  c_dim "Jalankan ulang: make patch"
else
  c_red "PERINGATAN: image belum diverifikasi 'make patch'."
  c_dim "Kalau ini image lain, pastikan benar hasil patch Magisk versi ROM yang sama."
fi

step "Reboot ke fastboot"
adb reboot bootloader
for _ in $(seq 1 30); do
  fastboot devices | grep -q fastboot && break
  sleep 2
done
fastboot devices | grep -q fastboot || die "HP tidak masuk fastboot. Coba Volume Down + Power."

step "Cek status bootloader"
fastboot oem device-info 2>&1 | grep -i 'unlocked' || true

step "Deteksi slot"
SLOT_OUT="$(fastboot getvar current-slot 2>&1 || true)"
SLOT="$(printf '%s' "$SLOT_OUT" | grep -oE 'current-slot: *[ab]' | awk '{print $NF}' || true)"
if [ -n "${SLOT:-}" ]; then
  printf '  slot aktif: %s\n' "$SLOT"
  fastboot flash "boot_$SLOT" "$IMG"
else
  c_dim "Tidak ada slot A/B (A-only). Flash partisi boot biasa."
  fastboot flash boot "$IMG"
fi

step "Reboot"
fastboot reboot
adb wait-for-device
c_dim "Boot pertama 1-3 menit. Menunggu sistem siap..."
for _ in $(seq 1 60); do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 3
done

step "Verifikasi root"
if has_root; then
  c_green "Root aktif — Magisk berhasil."
  dev_su id | tr -d '\r'
else
  c_red "Root belum aktif."
  c_dim "Kemungkinan: (1) prompt izin belum disetujui di HP, (2) perlu"
  c_dim "flash vbmeta dengan verity dimatikan, (3) image dari versi ROM berbeda."
  c_dim "Rollback cepat: make flash-boot IMG=build/stock/boot.img"
  exit 1
fi
