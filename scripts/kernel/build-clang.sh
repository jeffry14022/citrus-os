#!/usr/bin/env bash
# Bangun kernel dengan CLANG 10, bukan GCC — meniru toolchain kernel stok.
#
# Kenapa: kernel stok di HP ini dibuat dengan
#   "clang version 10.0.7 for Android NDK, GNU ld (binutils-2.27...)"
# sedangkan semua kernel kita sebelumnya dibuat dengan
#   aarch64-linux-gnu-gcc 9.4.
# Gejalanya khas salah-toolchain: kernel kita diam di logo POCO tanpa restart
# (mati sangat awal, sebelum watchdog/console hidup), sedangkan kernel pihak
# ketiga (clang) setidaknya sampai ke initcall. Tree Qualcomm 4.19 memang
# dirawat untuk clang; GCC bisa menghasilkan early-boot yang rusak.
#
# Skrip ini memakai config parity (stok + fitur container) apa adanya, hanya
# mengganti toolchain. Jadi kalau kernel ini boot, terbukti masalahnya
# toolchain — bukan config, bukan ukuran, bukan DTB, bukan initramfs.
#
#   bash scripts/kernel/build-clang.sh
set -uo pipefail
source "$(dirname "$0")/../lib.sh"

BASE_CFG="${BASE_CFG:-$BUILD_DIR/kernel/parity.config}"
CT="${CT:-kbuilder}"
OUT="${OUT:-$BUILD_DIR/kernel-clang}"
JOBS="${JOBS:-4}"

[ -f "$BASE_CFG" ] || die "config tidak ada: $BASE_CFG"
docker cp "$BASE_CFG" "$CT:/tmp/parity.config" >/dev/null

step "Pulihkan config techpack yang sempat dimatikan build-shrink.sh"
docker exec "$CT" bash -c '
set -e
cd /k
if [ -d .conf-bak ]; then
  for f in .conf-bak/*.conf; do
    [ -f "$f" ] || continue
    b=$(basename "$f")
    case "$b" in
      bengaldisp.conf) t=techpack/display/config/$b ;;
      bengalcamera.conf) t=techpack/camera/config/$b ;;
      bengalauto.conf) t=techpack/audio/config/$b ;;
      *) continue ;;
    esac
    cp "$f" "$t"
    echo "  dipulihkan: $t"
  done
fi
'

step "Config parity + build dengan clang 10 ($JOBS job)"
docker exec "$CT" bash -c "
set -e
cd /k
cp /tmp/parity.config .config
CL=/usr/lib/llvm-10/bin
MA=\"ARCH=arm64 CC=\$CL/clang CLANG_TRIPLE=aarch64-linux-gnu- CROSS_COMPILE=aarch64-linux-gnu- LD=aarch64-linux-gnu-ld AR=\$CL/llvm-ar NM=\$CL/llvm-nm OBJCOPY=\$CL/llvm-objcopy OBJDUMP=\$CL/llvm-objdump STRIP=\$CL/llvm-strip\"
make \$MA olddefconfig </dev/null
make \$MA -j$JOBS Image
" > "$BUILD_DIR/kernel-build-clang.log" 2>&1
rc=$?
[ "$rc" -eq 0 ] || die "build gagal (rc=$rc) — lihat build/kernel-build-clang.log"

step "Ambil hasil"
mkdir -p "$OUT"
docker cp "$CT:/k/arch/arm64/boot/Image" "$OUT/Image" >/dev/null
docker cp "$CT:/k/System.map" "$OUT/System.map" >/dev/null
docker cp "$CT:/k/.config" "$OUT/clang.config" >/dev/null

python3 - "$OUT/Image" <<'PY'
import gzip, struct, sys
d = open(sys.argv[1], 'rb').read()
isz, = struct.unpack('<Q', d[16:24])
print(f"  Image      : {len(d):,} byte  (image_size {isz:#x})")
print(f"  gzip       : {len(gzip.compress(d, 9, mtime=0)):,} byte")
print(f"  stok       : 34,730,496 byte  (image_size 0x2462000)")
PY
c_green "Selesai: $OUT/Image"
