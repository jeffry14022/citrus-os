#!/usr/bin/env bash
# Bangun kernel yang bisa MENAMPILKAN sesuatu di layar HP.
#
# Kenapa perlu config sendiri: config stok HP mematikan tiga hal yang membuat
# /dev/fb0 (dan karenanya `citrus-ui`) tidak mungkin ada:
#
#   # CONFIG_DRM_FBDEV_EMULATION is not set   <- tidak ada node framebuffer
#   # CONFIG_VT is not set                    <- tidak ada konsol teks
#   # CONFIG_FRAMEBUFFER_CONSOLE is not set   <- fbcon tidak ada
#
# Android tidak butuh ketiganya: SurfaceFlinger berbicara langsung ke DRM
# (atomic). Citrus OS tidak punya SurfaceFlinger, jadi kita balik ketiganya.
#
# Catatan penting yang sempat menyesatkan: `grep CONFIG_DRM_MSM .config` selalu
# menjawab "not set", tetapi driver display tetap dibangun. Penyebabnya
# `techpack/display/config/bengaldisp.conf` (di-include dari Makefile techpack)
# berisi `export CONFIG_DRM_MSM=y`. Jadi yang benar-benar hilang dari config
# hanyalah fbdev/VT/fbcon di atas — bukan driver display-nya.
#
#   bash scripts/kernel/build-layar.sh
#   BASE_CFG=... OUT=... bash scripts/kernel/build-layar.sh
set -uo pipefail
source "$(dirname "$0")/../lib.sh"

BASE_CFG="${BASE_CFG:-$BUILD_DIR/kernel/parity.config}"
OUT="${OUT:-$BUILD_DIR/kernel-layar}"
CFG="$BUILD_DIR/kernel/layar.config"

[ -f "$BASE_CFG" ] || die "config dasar tidak ada: $BASE_CFG"

step "Buat config layar dari $(basename "$BASE_CFG")"
mkdir -p "$(dirname "$CFG")"
python3 - "$BASE_CFG" "$CFG" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
want = {
    # Node /dev/graphics/fb0 (vendor: techpack/display/msm/msm_fbdev.c).
    'CONFIG_DRM_FBDEV_EMULATION': 'y',
    # Konsol teks + fbcon: log kernel terlihat di layar sejak awal.
    'CONFIG_VT': 'y',
    'CONFIG_VT_CONSOLE': 'y',
    'CONFIG_FRAMEBUFFER_CONSOLE': 'y',
    'CONFIG_FRAMEBUFFER_CONSOLE_DETECT_PRIMARY': 'y',
}

def keyof(line):
    s = line.strip()
    if s.startswith('#'):
        parts = s.lstrip('#').strip().split()
        return parts[0] if parts else ''
    return s.split('=')[0].strip()

out, seen = [], set()
for line in open(src).read().splitlines():
    k = keyof(line)
    if k in want:
        out.append(f'{k}={want[k]}')
        seen.add(k)
    else:
        out.append(line)
for k, v in want.items():
    if k not in seen:
        out.append(f'{k}={v}')
open(dst, 'w').write('\n'.join(out) + '\n')
for k in want:
    print(f'  {k}={want[k]}')
PY

step "Build kernel dengan clang 10 (fbdev + VT + fbcon)"
CT="${CT:-kbuilder}"
# Logo boot: ganti Tux dengan jeruk Citrus. Tanpa ini layar paling awal
# (sebelum initramfs jalan) masih menampilkan logo Linux.
step "Pasang logo boot Citrus (pengganti Tux di kernel)"
python3 "$(dirname "$0")/make-logo.py" "$BUILD_DIR/kernel/logo-citrus.ppm"
docker cp "$BUILD_DIR/kernel/logo-citrus.ppm" \
  "$CT:/k/drivers/video/logo/logo_linux_clut224.ppm" \
  || die "gagal menyalin logo ke container kernel"

BASE_CFG="$CFG" OUT="$OUT" bash "$(dirname "$0")/build-clang.sh" || exit $?

step "Periksa hasil: driver fbdev benar-benar ikut dibangun"
if docker exec "$CT" test -f /k/techpack/display/msm/msm_fbdev.o; then
  c_green "  msm_fbdev.o ada (node framebuffer akan dibuat)"
else
  c_red "  msm_fbdev.o TIDAK ada — config tidak terbaca, jangan flash"
  exit 1
fi
if grep -q '^CONFIG_FRAMEBUFFER_CONSOLE=y' "$OUT/clang.config"; then
  c_green "  fbcon aktif di config hasil"
else
  c_red "  fbcon tidak aktif di config hasil"
  exit 1
fi

c_green "Selesai: $OUT/Image"
printf '  Rakit boot.img: IMAGE=%s/Image OUT_IMG=%s/os/boot-layar.img bash os/build-bootimg.sh\n' \
  "$OUT" "$BUILD_DIR"
