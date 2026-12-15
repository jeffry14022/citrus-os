#!/usr/bin/env bash
# Diagnosa HP sebelum mulai. Read-only, tidak mengubah apa pun.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

need adb

step "Perangkat terhubung"
adb devices -l

require_device

step "Identitas perangkat"
printf '  model    : %s\n' "$(adb shell getprop ro.product.model | tr -d '\r')"
printf '  device   : %s\n' "$(adb shell getprop ro.product.device | tr -d '\r')"
printf '  build    : %s\n' "$(adb shell getprop ro.build.version.incremental | tr -d '\r')"
printf '  Android  : %s\n' "$(adb shell getprop ro.build.version.release | tr -d '\r')"
printf '  MIUI     : %s\n' "$(adb shell getprop ro.miui.ui.version.name | tr -d '\r')"
printf '  ABI      : %s\n' "$(adb shell getprop ro.product.cpu.abi | tr -d '\r')"

CODENAME="$(device_codename)"
if [ "$CODENAME" = "citrus" ]; then
  c_green "Codename cocok: citrus (Poco M3)."
else
  c_red "PERINGATAN: codename '$CODENAME', bukan 'citrus'."
  die "Jangan lanjut. Flashing ROM untuk model lain bisa brick permanen."
fi

step "Status root"
if has_root; then
  c_green "Root aktif (Magisk)."
  c_dim "su: $(su_bin)"
elif adb shell '[ -x /debug_ramdisk/magisk ]' >/dev/null 2>&1; then
  c_red "Magisk terpasang & berjalan, tapi 'su' untuk adb belum diizinkan."
  c_dim "su menjawab: $(adb shell "$(su_bin) -c id" 2>&1 | tr -d '\r' | head -1)"
  c_dim "Jalankan: make bootstrap  (lihat docs/07-bootstrap-root.md)"
else
  c_red "Belum root. Ikuti docs/02-root-magisk.md dulu."
fi

step "Kapasitas penyimpanan"
adb shell df -h /data | tr -d '\r'

step "Arsitektur kernel"
adb shell 'uname -m; uname -r' | tr -d '\r'
c_dim "Butuh >= 3 GB kosong di /data untuk rootfs + ruang kerja."
