#!/usr/bin/env bash
# Bikin boot.img Citrus OS: kernel kustom + initramfs sendiri (busybox + init),
# TANPA Magisk. Hasil: build/os/boot-citrusos.img
#
#   bash os/build-initramfs.sh              # bikin image saja
#   bash os/build-initramfs.sh --flash       # bikin + flash + reboot
#
# Peringatan: image ini TIDAK menjalankan Android. /data harus sudah dihapus
# (fastboot -w) dan rootfs Citrus OS sudah ada di /data/citrus/rootfs.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

IMAGE="${IMAGE:-$BUILD_DIR/kernel/Image}"
# Base = image yang AVB-nya sudah dinetralkan Magisk. Kalau memakai boot.img
# stok, symptom-nya bisa "your device is corrupt" saat boot Citrus. Ramdisk
# base tetap dibuang; kita ganti dengan initramfs sendiri.
BASE_IMG="${BASE_IMG:-$BUILD_DIR/stock/magisk_patched-bootstrap.img}"
OUT_IMG="$BUILD_DIR/os/boot-citrusos.img"
IR="$BUILD_DIR/os/initramfs"
WORK=/data/local/tmp/citrusos

FLASH=0
for a in "$@"; do
  case "$a" in
    --flash) FLASH=1 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

require_device
[ -f "$IMAGE" ] || die "kernel belum ada: $IMAGE (jalankan: make kernel)"
[ -f "$BASE_IMG" ] || die "boot.img stok tidak ada: $BASE_IMG"

step "Build initramfs (busybox statis)"
mkdir -p "$IR"
docker run --rm --platform linux/arm64 \
  -v "$(cd "$(dirname "$0")/initramfs" && pwd)":/src:ro \
  -v "$IR":/out debian:bookworm bash -c '
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq busybox-static cpio >/dev/null
rm -rf /ir && mkdir -p /ir/bin /ir/sbin /ir/proc /ir/sys /ir/dev /ir/tmp /ir/run /ir/mnt /ir/newroot
cp /src/init /ir/init
cp /bin/busybox /ir/bin/busybox
# Pasang SEMUA applet busybox sebagai symlink: init memakai basename, dirname,
# sed, mount (--bind/--move), switch_root, sleep, dsb. Daftar manual pernah
# ketinggalan applet dan init gagal di tengah jalan.
/ir/bin/busybox --install -s /ir/bin
chmod +x /ir/init /ir/bin/busybox
cd /ir && find . | cpio -o -H newc 2>/dev/null > /out/initramfs.cpio
ls -l /out/initramfs.cpio
'
printf '  initramfs: %s\n' "$(du -h "$IR/initramfs.cpio" | cut -f1)"

step "Repack boot.img (kernel + initramfs kita)"
adb shell "rm -rf $WORK; mkdir -p $WORK"
adb push "$BASE_IMG" "$WORK/base.img" >/dev/null
adb push "$IMAGE" "$WORK/Image" >/dev/null
# Nama BERBEDA dari ramdisk.cpio: "magiskboot unpack" akan menimpa file itu
# dengan ramdisk milik base.img. Dulu initramfs kita ter-push ke nama yang sama
# lalu hilang saat unpack, dan image hasilnya berisi ramdisk Magisk (13 file).
adb push "$IR/initramfs.cpio" "$WORK/ramdisk-new.cpio" >/dev/null

REP="$(adb shell "cd $WORK && cp /data/local/tmp/magiskboot . && \
  ./magiskboot unpack base.img >/dev/null 2>&1 || echo UNPACK_FAIL; \
  echo DT_SHA=\$(sha1sum dtb | cut -c1-40); \
  cp Image kernel && cp ramdisk-new.cpio ramdisk.cpio && \
  ./magiskboot repack base.img out.img >/dev/null 2>&1 || echo REPACK_FAIL; \
  echo SIZE=\$(stat -c %s out.img)" 2>&1 | tr -d '\r')"
printf '%s\n' "$REP" | sed 's/^/  /'
printf '%s' "$REP" | grep -q UNPACK_FAIL && die "unpack gagal"
printf '%s' "$REP" | grep -q REPACK_FAIL && die "repack gagal"

step "Verifikasi"
VER="$(adb shell "cd $WORK && rm -rf chk && mkdir chk && cd chk && \
  cp ../out.img . && ../magiskboot unpack out.img >/dev/null 2>&1 || echo UNPACK2_FAIL; \
  echo K_SHA=\$(sha1sum kernel | cut -c1-40); \
  echo R_SHA=\$(sha1sum ramdisk.cpio | cut -c1-40); \
  echo D_SHA=\$(sha1sum dtb | cut -c1-40)" 2>&1 | tr -d '\r')"
printf '%s\n' "$VER" | sed 's/^/  /'

K_LOCAL="$(shasum -a 1 "$IMAGE" | cut -c1-40)"
K_DEV="$(printf '%s\n' "$VER" | sed -n 's/^K_SHA=//p')"
R_LOCAL="$(shasum -a 1 "$IR/initramfs.cpio" | cut -c1-40)"
R_DEV="$(printf '%s\n' "$VER" | sed -n 's/^R_SHA=//p')"
D_BASE="$(printf '%s\n' "$REP" | sed -n 's/^DT_SHA=//p')"
D_NEW="$(printf '%s\n' "$VER" | sed -n 's/^D_SHA=//p')"

[ "$K_LOCAL" = "$K_DEV" ] || die "kernel di image tidak cocok"
[ "$R_LOCAL" = "$R_DEV" ] || die "ramdisk di image tidak cocok"
[ "$D_BASE" = "$D_NEW" ] || die "dtb berubah"
c_green "kernel + initramfs benar, dtb utuh."

mkdir -p "$(dirname "$OUT_IMG")"
adb pull "$WORK/out.img" "$OUT_IMG" >/dev/null
adb shell "rm -rf $WORK" >/dev/null 2>&1 || true
c_green "Image: $OUT_IMG ($(du -h "$OUT_IMG" | cut -f1))"

if [ "$FLASH" -eq 0 ]; then
  echo
  c_dim "Flash manual: bash scripts/13-flash-boot.sh $OUT_IMG"
  c_dim "Pulihkan Android: bash scripts/13-flash-boot.sh build/stock/magisk_patched-bootstrap.img"
  exit 0
fi

step "Flash + reboot ke Citrus OS"
adb reboot bootloader
for _ in $(seq 1 30); do fastboot devices | grep -q fastboot && break; sleep 2; done
fastboot devices | grep -q fastboot || die "HP tidak masuk fastboot."
fastboot flash boot "$OUT_IMG"
fastboot reboot
c_green "Terflash. Cek SSH setelah ±60 detik: ssh root@<ip-hp>"
