#!/usr/bin/env bash
# Bikin image partisi logical `system` berisi rootfs Citrus OS di root (/),
# siap di-flash ke logical system di dalam `super` (fastbootd) — TANPA
# menyentuh userdata Android.
#
#   bash os/mkimage.sh
#   hasil: build/os/system-citrus.img        (ext4 raw, ukuran persis system HP)
#          build/os/system-citrus.sparse.img (Android sparse untuk fastboot/QEMU)
#
# Ukuran logical system diambil dari dynamic_partitions_op_list ROM resmi
# citrus V14.0.2.0.SJFMIXM: 3.613.609.984 byte.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

TAR="$BUILD_DIR/dist/citrus-os-rootfs.tar.gz"
STAGE="$BUILD_DIR/os/stage"
IMG="$BUILD_DIR/os/system-citrus.img"
SPARSE="$BUILD_DIR/os/system-citrus.sparse.img"
SYSTEM_BYTES="${SYSTEM_BYTES:-3613609984}"

require() { command -v "$1" >/dev/null 2>&1 || die "butuh $1"; }
require docker
[ -f "$TAR" ] || die "rootfs belum ada: $TAR (jalankan: make os)"

step "Ekstrak rootfs ke staging (root filesystem = isi partisi system)"
rm -rf "$STAGE"
mkdir -p "$STAGE"
tar xzf "$TAR" -C "$STAGE"

# Suntikkan kredensial Wi-Fi terbaru (kalau ada) tanpa perlu rebuild rootfs.
if [ -f "$HOME/.citrus-wifi" ]; then
  WIFI_OUT="$STAGE/etc/citrus/wifi.conf"
  mkdir -p "$(dirname "$WIFI_OUT")"
  # grep -E, bukan sed dengan alternasi "\|": BSD sed di macOS tidak mengenalnya
  # dan hasilnya file kosong (pernah terjadi: wifi.conf 0 byte).
  grep -E '^(ssid|psk|ip|gw)=' "$HOME/.citrus-wifi" > "$WIFI_OUT" || true
  [ -s "$WIFI_OUT" ] || die "wifi.conf kosong padahal ~/.citrus-wifi ada"
  chmod 600 "$WIFI_OUT"
  printf '  wifi   : terpasang dari ~/.citrus-wifi\n'
else
  printf '  wifi   : PERINGATAN, ~/.citrus-wifi tidak ada\n'
fi

# Modul kernel + firmware Wi-Fi: partisi "vendor" Android itu logical (dm-*),
# tidak bisa di-mount tanpa Android, jadi dibawa ke dalam rootfs.
VENDOR_TAR="$BUILD_DIR/os/vendor.tar.gz"
if [ -f "$VENDOR_TAR" ]; then
  VTMP="$BUILD_DIR/os/vendor.tmp"
  rm -rf "$VTMP"; mkdir -p "$VTMP"
  tar xzf "$VENDOR_TAR" -C "$VTMP"
  R="$STAGE"
  mkdir -p "$R/lib/modules/vendor" "$R/lib/firmware/image"
  cp -a "$VTMP/vendor/lib/modules/." "$R/lib/modules/vendor/"
  cp -a "$VTMP/vendor/firmware/." "$R/lib/firmware/" 2>/dev/null || true
  cp -a "$VTMP/vendor/firmware_mnt/image/." "$R/lib/firmware/image/" 2>/dev/null || true
  # Salinan datar: sebagian driver meminta nama file tanpa prefiks image/.
  cp -a "$VTMP/vendor/firmware_mnt/image/." "$R/lib/firmware/" 2>/dev/null || true
  rm -rf "$VTMP"
  printf '  vendor : %s modul + firmware Wi-Fi\n' "$(ls "$R/lib/modules/vendor" | wc -l | tr -d ' ')"
else
  printf '  vendor : PERINGATAN, vendor.tar.gz tidak ada (jalankan: make os-vendor)\n'
fi

USED_MB="$(du -sm "$STAGE" | cut -f1)"
SIZE_MB=$(( SYSTEM_BYTES / 1024 / 1024 ))
[ "$USED_MB" -lt "$SIZE_MB" ] || die "rootfs ($USED_MB MB) tidak muat di system ($SIZE_MB MB)"
printf '  terpakai : %s MB / %s MB (system)\n' "$USED_MB" "$SIZE_MB"

step "Bangun ext4 rootfs (label system, kompatibel kernel 4.19)"
mkdir -p "$(dirname "$IMG")"
rm -f "$IMG" "$SPARSE"
truncate -s "$SYSTEM_BYTES" "$IMG"
docker run --rm \
  -v "$STAGE":/stage:ro -v "$(dirname "$IMG")":/out debian:bookworm bash -c "
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq e2fsprogs >/dev/null
mkfs.ext4 -q -F -m 0 -L system -O ^orphan_file,^metadata_csum_seed -d /stage /out/$(basename "$IMG")
"

step "Konversi ke Android sparse (untuk fastboot / QEMU)"
python3 "$(dirname "$0")/../scripts/make-sparse.py" "$IMG" "$SPARSE"

step "Hasil"
RAW_MB=$(python3 -c 'import os,sys; print(f"{os.path.getsize(sys.argv[1])/1048576:.0f} MB")' "$IMG")
printf '  raw    : %s (logis %s, fisik %s)\n' "$IMG" "$RAW_MB" "$(du -h "$IMG" | cut -f1)"
printf '  sparse : %s\n' "$SPARSE"
printf '  isi    : rootfs Citrus di / (label ext4: system)\n\n'
echo "Uji QEMU dulu: bash scripts/28-vm-os.sh --rebuild"
