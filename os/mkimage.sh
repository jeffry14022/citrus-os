#!/usr/bin/env bash
# Bikin image logical `system` (basis rootfs Citrus OS di /) + image
# `userdata` (ext4 writable untuk overlayfs/data), siap di-flash ke HP.
#
#   bash os/mkimage.sh
#   hasil: build/os/system-citrus.img         (ext4 basis read-only, ukuran system HP)
#          build/os/system-citrus.sparse.img  (Android sparse untuk fastboot/QEMU)
#          build/os/userdata-citrus.img       (ext4 writable overlay/data)
#          build/os/userdata-citrus.sparse.img
#
# Ukuran logical system diambil dari dynamic_partitions_op_list ROM resmi
# citrus V14.0.2.0.SJFMIXM: 3.613.609.984 byte. Userdata image default 8 GiB
# (diresize online ke seluruh partisi ~50 GB saat boot pertama).
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

TAR="$BUILD_DIR/dist/citrus-os-rootfs.tar.gz"
STAGE="$BUILD_DIR/os/stage"
IMG="$BUILD_DIR/os/system-citrus.img"
SPARSE="$BUILD_DIR/os/system-citrus.sparse.img"
DATA_IMG="$BUILD_DIR/os/userdata-citrus.img"
DATA_SPARSE="$BUILD_DIR/os/userdata-citrus.sparse.img"
DATA_STAGE="$BUILD_DIR/os/datastage"
SYSTEM_BYTES="${SYSTEM_BYTES:-3613609984}"
DATA_BYTES="${DATA_BYTES:-8589934592}"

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

step "Bangun ext4 system + userdata (kompatibel kernel 4.19)"
mkdir -p "$(dirname "$IMG")"
rm -rf "$DATA_STAGE"; mkdir -p "$DATA_STAGE"
rm -f "$IMG" "$SPARSE" "$DATA_IMG" "$DATA_SPARSE"
truncate -s "$SYSTEM_BYTES" "$IMG"
truncate -s "$DATA_BYTES" "$DATA_IMG"
docker run --rm \
  -v "$STAGE":/stage:ro -v "$DATA_STAGE":/data-stage:ro \
  -v "$(dirname "$IMG")":/out debian:bookworm bash -c "
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq e2fsprogs >/dev/null
mkfs.ext4 -q -F -m 0 -L system   -O ^orphan_file,^metadata_csum_seed -d /stage      /out/$(basename "$IMG")
mkfs.ext4 -q -F -m 0 -L userdata -O ^orphan_file,^metadata_csum_seed -d /data-stage /out/$(basename "$DATA_IMG")
"

step "Konversi ke Android sparse (untuk fastboot / QEMU)"
python3 "$(dirname "$0")/../scripts/make-sparse.py" "$IMG" "$SPARSE"
python3 "$(dirname "$0")/../scripts/make-sparse.py" "$DATA_IMG" "$DATA_SPARSE"

step "Hasil"
RAW_MB=$(python3 -c 'import os,sys; print(f"{os.path.getsize(sys.argv[1])/1048576:.0f} MB")' "$IMG")
printf '  system : %s (logis %s, fisik %s)\n' "$IMG" "$RAW_MB" "$(du -h "$IMG" | cut -f1)"
printf '           %s\n' "$SPARSE"
DATA_MB=$(python3 -c 'import os,sys; print(f"{os.path.getsize(sys.argv[1])/1048576:.0f} MB")' "$DATA_IMG")
printf '  data   : %s (logis %s, fisik %s)\n' "$DATA_IMG" "$DATA_MB" "$(du -h "$DATA_IMG" | cut -f1)"
printf '           %s\n' "$DATA_SPARSE"
printf '  isi    : system = basis read-only; userdata = overlay/data writable\n\n'
echo "Uji QEMU dulu: bash scripts/28-vm-os.sh --rebuild"
