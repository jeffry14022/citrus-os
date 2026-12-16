#!/usr/bin/env bash
# Bangun boot.img "pemanen" (harvest): kernel apa pun + initramfs os/harvest.
#
# Kenapa: kernel yang kita bangun sendiri mati sebelum sempat menulis apa pun
# (tidak ada rekaman pstore, tidak ada restart). Untuk memisahkan "kernelnya
# salah" dari "initramfs/rootfs kita salah", kita pasang kernel pihak ketiga
# yang sudah terbukti boot di citrus, lalu biarkan initramfs pemanen yang
# bekerja: ia menyalin /sys/fs/pstore + dmesg ke ekor partisi `cache`, menulis
# BCB "bootonce-bootloader", lalu reboot. Jadi kalau kernel itu benar-benar
# sampai userspace, HP akan kembali ke fastboot SENDIRI tanpa perlu tombol.
#
# Pemakaian:
#   bash scripts/25-build-harvest.sh \
#        --kernel build/halium/extract/Image \
#        --base   build/stock/magisk_patched-bootstrap.img \
#        --out    build/stock/boot-harvest-halium.img
#
# --kernel boleh berupa Image mentah (magic "ARMd") atau boot.img utuh; kalau
# boot.img, kernelnya diambil otomatis (termasuk kalau masih gzip).
set -uo pipefail
source "$(dirname "$0")/lib.sh"

KERNEL=""; BASE=""; OUT=""; CMDLINE=""; DTB=""
while [ $# -gt 0 ]; do
  case "$1" in
    --kernel) KERNEL="$2"; shift 2 ;;
    --base)   BASE="$2"; shift 2 ;;
    --out)    OUT="$2"; shift 2 ;;
    --cmdline) CMDLINE="$2"; shift 2 ;;
    --dtb)    DTB="$2"; shift 2 ;;
    *) die "argumen tidak dikenal: $1" ;;
  esac
done
[ -n "$KERNEL" ] && [ -n "$BASE" ] && [ -n "$OUT" ] || die "butuh --kernel, --base, --out"
[ -f "$KERNEL" ] || die "kernel tidak ada: $KERNEL"
[ -f "$BASE" ] || die "base tidak ada: $BASE"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IR="$BUILD_DIR/initramfs-harvest"
mkdir -p "$IR" "$(dirname "$OUT")"

step "Ambil kernel mentah"
RAW="$IR/Image"
python3 - "$KERNEL" "$RAW" <<'PY'
import gzip, struct, sys
src, dst = sys.argv[1], sys.argv[2]
d = open(src, 'rb').read()
if d[:8] == b'ANDROID!':
    ks, = struct.unpack('<I', d[8:12])
    ps, = struct.unpack('<I', d[36:40])
    d = d[ps:ps + ks]
    print(f"  kernel diambil dari boot.img: {len(d):,} byte")
if d[:2] == b'\x1f\x8b':
    d = gzip.decompress(d)
    print(f"  gzip dibuka: {len(d):,} byte")
if d[56:60] != b'ARMd':
    raise SystemExit("bukan Image arm64 (magic ARMd tidak ada)")
isz, = struct.unpack('<Q', d[16:24])
print(f"  Image  : {len(d):,} byte, image_size={isz:#x}")
open(dst, 'wb').write(d)
PY

step "Siapkan busybox statis arm64"
BB="$BUILD_DIR/busybox-arm64/bin/busybox"
if [ ! -x "$BB" ]; then
  mkdir -p "$BUILD_DIR/busybox-arm64"
  (
    cd "$BUILD_DIR/busybox-arm64"
    curl -sSLO "https://deb.debian.org/debian/pool/main/b/busybox/busybox-static_1.35.0-4+deb12u1+b1_arm64.deb"
    ar x busybox-static_*_arm64.deb
    tar -xf data.tar.xz ./bin/busybox 2>/dev/null || tar -xf data.tar.xz
  ) || die "gagal mengunduh busybox"
fi
file "$BB" | grep -q aarch64 || die "busybox bukan aarch64: $BB"

step "Build initramfs pemanen"
rm -rf "$IR/root" && mkdir -p "$IR/root"/{bin,sbin,proc,sys,dev,tmp,run}
cp "$ROOT/os/harvest/init" "$IR/root/init"
cp "$BB" "$IR/root/bin/busybox"
chmod +x "$IR/root/init" "$IR/root/bin/busybox"

# reboot2bootloader: syscall reboot(RESTART2,"bootloader"). BCB di `misc`
# tidak dipakai ABL Xiaomi ini, jadi ini satu-satunya cara balik ke fastboot
# tanpa menekan tombol.
docker cp "$ROOT/os/harvest/reboot2bootloader.c" kbuilder:/tmp/r2b.c >/dev/null 2>&1 \
  || die "container kbuilder tidak bisa dipakai untuk compile (docker start kbuilder)"
docker exec kbuilder aarch64-linux-gnu-gcc -static -O2 -o /tmp/r2b /tmp/r2b.c \
  || die "gagal compile reboot2bootloader"
docker cp kbuilder:/tmp/r2b "$IR/root/bin/reboot2bootloader" >/dev/null
chmod +x "$IR/root/bin/reboot2bootloader"
printf '  reboot2bootloader: %s byte\n' "$(stat -f%z "$IR/root/bin/reboot2bootloader" 2>/dev/null || stat -c%s "$IR/root/bin/reboot2bootloader")"

# Symlink applet dibuat di host (tidak bisa menjalankan busybox arm64 di macOS).
for a in sh mount umount mkdir mknod chmod chown cat sed dirname dd wc sync sleep \
         reboot poweroff halt printf echo ls rm find grep tr cut head tail uname \
         date dmesg mdev switch_root; do
  ln -sf busybox "$IR/root/bin/$a"
done
( cd "$IR/root" && find . | cpio -o -H newc 2>/dev/null > "$IR/initramfs.cpio" )
printf '  initramfs: %s\n' "$(du -h "$IR/initramfs.cpio" | cut -f1)"

step "Rakit boot.img"
EXTRA=()
[ -n "$CMDLINE" ] && EXTRA=(--add-cmdline "$CMDLINE")
[ -n "$DTB" ] && EXTRA+=(--dtb "$DTB")
python3 "$ROOT/scripts/kernel/repack-boot.py" --base "$BASE" \
  --kernel "$RAW" --ramdisk "$IR/initramfs.cpio" ${EXTRA[@]+"${EXTRA[@]}"} --out "$OUT"
c_green "Siap: $OUT"
