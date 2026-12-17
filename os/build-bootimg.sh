#!/usr/bin/env bash
# Bikin build/os/boot-citrusos.img SEPENUHNYA DI HOST (tanpa adb/magiskboot).
#
# Versi lama (os/build-initramfs.sh) memakai magiskboot DI DALAM HP: butuh
# Android hidup, root, dan satu putaran push/pull. Kalau HP sedang bootloop
# (keadaan normal saat kita menguji kernel), skrip itu tidak bisa dipakai.
# Sekarang perakitan boot.img dikerjakan scripts/kernel/repack-boot.py yang
# sudah lolos --self-test (merakit ulang image dasar byte-identik).
#
#   bash os/build-bootimg.sh              # kernel=build/kernel/Image
#   IMAGE=/path/Image bash os/build-bootimg.sh
#   bash os/build-bootimg.sh --flash      # + fastboot flash boot + reboot
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

IMAGE="${IMAGE:-$BUILD_DIR/kernel/Image}"
BASE_IMG="${BASE_IMG:-$BUILD_DIR/stock/magisk_patched-bootstrap.img}"
OUT_IMG="${OUT_IMG:-$BUILD_DIR/os/boot-citrusos.img}"
IR="$BUILD_DIR/os/initramfs"

FLASH=0
for a in "$@"; do
  case "$a" in
    --flash) FLASH=1 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

[ -f "$IMAGE" ] || die "kernel belum ada: $IMAGE"
[ -f "$BASE_IMG" ] || die "boot.img dasar tidak ada: $BASE_IMG"

step "Build initramfs Citrus OS (busybox statis, Docker)"
mkdir -p "$IR"
docker run --rm --platform linux/arm64 \
  -v "$(cd "$(dirname "$0")/initramfs" && pwd)":/src:ro \
  -v "$(cd "$(dirname "$0")/ui" && pwd)":/ui:ro \
  -v "$IR":/out debian:bookworm bash -c '
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq busybox-static cpio gcc libc6-dev >/dev/null
rm -rf /ir && mkdir -p /ir/bin /ir/sbin /ir/proc /ir/sys /ir/dev /ir/tmp /ir/run /ir/mnt /ir/newroot
cp /src/init /ir/init
cp /bin/busybox /ir/bin/busybox
# Layar boot ada di initramfs: binary statis yang sama dengan desktop, jadi
# logo + bilah progres sudah tampil sebelum rootfs siap.
gcc -O2 -static -s -o /ir/bin/citrus-ui /ui/citrus-ui.c
# lpmap: memetakan logical `system` di dalam `super` lewat dm-linear (initramfs
# tidak punya dmsetup/udev). Sumbernya ada di os/initramfs/lpmap.c.
gcc -O2 -static -s -o /ir/bin/lpmap /src/lpmap.c
/ir/bin/busybox --install -s /ir/bin
# PENTING: --install membuat symlink ABSOLUT ke /ir/bin/busybox (path build).
# Di HP initramfs diekstrak ke /, jadi semua applet (mount, sed, dd) gagal
# "not found" dan init mati di baris pertama. Ubah jadi relatif.
cd /ir/bin
for a in *; do
  [ -L "$a" ] && ln -sfn busybox "$a"
done
cd /ir
chmod +x /ir/init /ir/bin/busybox /ir/bin/citrus-ui /ir/bin/lpmap
find . | cpio -o -H newc 2>/dev/null > /out/initramfs.cpio
'
printf '  initramfs: %s\n' "$(du -h "$IR/initramfs.cpio" | cut -f1)"

step "Periksa isi initramfs (symlink tidak boleh menggantung)"
python3 "$(dirname "$0")/../scripts/kernel/cpio-check.py" "$IR/initramfs.cpio" \
  || die "initramfs rusak: symlink menunjuk path build"

step "Rakit boot.img (kernel + initramfs kita)"
python3 "$(dirname "$0")/../scripts/kernel/repack-boot.py" --base "$BASE_IMG" \
  --kernel "$IMAGE" --ramdisk "$IR/initramfs.cpio" --out "$OUT_IMG"

step "Verifikasi isi image hasil"
python3 - "$OUT_IMG" "$IMAGE" "$IR/initramfs.cpio" <<'PY'
import gzip, hashlib, struct, sys
img, kern, rd = sys.argv[1], sys.argv[2], sys.argv[3]
d = open(img, 'rb').read()
ks, = struct.unpack('<I', d[8:12])
rs, = struct.unpack('<I', d[16:20])
ps, = struct.unpack('<I', d[36:40])
k = d[ps:ps + ks]
r = d[ps + (ks + ps - 1) // ps * ps:]
r = r[:rs]
kraw = gzip.decompress(k) if k[:2] == b'\x1f\x8b' else k
rraw = gzip.decompress(r) if r[:2] == b'\x1f\x8b' else r
ksrc = open(kern, 'rb').read()
rsrc = open(rd, 'rb').read()
def sha(b): return hashlib.sha1(b).hexdigest()[:16]
print(f"  kernel : {len(kraw):,} byte  sha {sha(kraw)} == {sha(ksrc)}")
print(f"  ramdisk: {len(rraw):,} byte  sha {sha(rraw)} == {sha(rsrc)}")
if kraw != ksrc:
    raise SystemExit("kernel di image BEDA dari sumber")
if rraw != rsrc:
    raise SystemExit("initramfs di image BEDA dari sumber")
print("  cocok: kernel dan initramfs sama persis")
PY

c_green "Image: $OUT_IMG ($(du -h "$OUT_IMG" | cut -f1))"

if [ "$FLASH" -eq 0 ]; then
  echo
  c_dim "Flash boot + logical system: bash os/flash.sh"
  c_dim "Pulihkan Android: lihat docs/06-rollback.md"
  exit 0
fi

# --flash hanya menulis partisi boot. Rootfs Citrus harus sudah ada di logical
# system (os/flash.sh --system-only) supaya HP bisa boot; kalau belum, HP akan
# diam di initramfs. Aman: tetap bisa masuk fastboot dan flash ulang.
need fastboot
step "Flash boot + reboot"
fastboot flash boot "$OUT_IMG"
fastboot reboot
c_green "Boot terflash. Pastikan logical system sudah berisi rootfs Citrus."
