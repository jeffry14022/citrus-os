#!/usr/bin/env bash
# Bikin image partisi userdata berisi Citrus OS (/citrus/rootfs) yang bisa
# langsung di-flash lewat fastboot — tanpa perlu boot Android untuk menaruh file.
#
#   bash os/mkimage.sh
#   hasil: build/os/userdata-citrus.img
#
# Android TIDAK dijalankan, jadi partisi tidak pernah dienkripsi FBE.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

TAR="$BUILD_DIR/dist/citrus-os-rootfs.tar.gz"
STAGE="$BUILD_DIR/os/stage"
IMG="$BUILD_DIR/os/userdata-citrus.img"
EXTRA_MB="${EXTRA_MB:-1536}"

require() { command -v "$1" >/dev/null 2>&1 || die "butuh $1"; }
require docker
[ -f "$TAR" ] || die "rootfs belum ada: $TAR (jalankan: make os)"

step "Ekstrak rootfs ke staging"
rm -rf "$STAGE"
mkdir -p "$STAGE/citrus/rootfs"
tar xzf "$TAR" -C "$STAGE/citrus/rootfs"

# Suntikkan kredensial Wi-Fi terbaru (kalau ada) tanpa perlu rebuild rootfs.
if [ -f "$HOME/.citrus-wifi" ]; then
  WIFI_OUT="$STAGE/citrus/rootfs/etc/citrus/wifi.conf"
  mkdir -p "$(dirname "$WIFI_OUT")"
  sed -n 's/^\(ssid\|psk\|ip\|gw\)=/&/p' "$HOME/.citrus-wifi" > "$WIFI_OUT"
  chmod 600 "$WIFI_OUT"
  printf '  wifi   : %s (dari ~/.citrus-wifi)\n' "$(sed -n 's/^ssid=//p' "$HOME/.citrus-wifi" | head -1)"
else
  printf '  wifi   : PERINGATAN, ~/.citrus-wifi tidak ada\n'
fi

USED_MB="$(du -sm "$STAGE" | cut -f1)"
SIZE_MB=$(( USED_MB + EXTRA_MB ))
# bulatkan ke kelipatan 128 MB
SIZE_MB=$(( (SIZE_MB + 127) / 128 * 128 ))
printf '  terpakai : %s MB\n  image    : %s MB (+%s MB ruang kosong)\n' "$USED_MB" "$SIZE_MB" "$EXTRA_MB"

step "Bangun ext4 (kompatibel kernel 4.19: tanpa orphan_file/metadata_csum_seed)"
mkdir -p "$(dirname "$IMG")"
rm -f "$IMG"
truncate -s "${SIZE_MB}M" "$IMG"
docker run --rm --platform linux/arm64 \
  -v "$STAGE":/stage:ro -v "$(dirname "$IMG")":/out debian:bookworm bash -c "
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq e2fsprogs >/dev/null
mkfs.ext4 -q -F -m 0 -L userdata -O ^orphan_file,^metadata_csum_seed -d /stage /out/$(basename "$IMG")
"

step "Hasil"
printf '  image : %s (%s)\n' "$IMG" "$(du -h "$IMG" | cut -f1)"
printf '  isi   : /citrus/rootfs\n\n'
echo "Flash: bash os/flash.sh"
