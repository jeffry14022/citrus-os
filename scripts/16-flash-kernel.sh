#!/usr/bin/env bash
# Tanam kernel kustom (Image) ke boot.img yang sudah berisi Magisk + bootstrap,
# verifikasi isi image, lalu flash + reboot.
#
# Pemakaian:
#   bash scripts/16-flash-kernel.sh                 # pakai build/kernel/Image
#   bash scripts/16-flash-kernel.sh --no-flash      # bikin image saja
#   IMAGE=/path/Image bash scripts/16-flash-kernel.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"

IMAGE="${IMAGE:-$BUILD_DIR/kernel/Image}"
BASE_IMG="${BASE_IMG:-$BUILD_DIR/stock/magisk_patched-bootstrap.img}"
OUT_IMG="$BUILD_DIR/stock/magisk_kernel-custom.img"
WORK=/data/local/tmp/kk

FLASH=1
for a in "$@"; do
  case "$a" in
    --no-flash) FLASH=0 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

require_device
[ -f "$IMAGE" ] || die "Image tidak ada: $IMAGE (jalankan: bash scripts/15-build-kernel.sh)"
[ -f "$BASE_IMG" ] || die "boot.img dasar tidak ada: $BASE_IMG"
need fastboot

step "Cek kernel"
# Header ARM64 Image: magic "ARM\x64" (41 52 4d 64) di offset 0x38, bukan di
# awal file. Yang di awal adalah instruksi branch.
# Jangan pakai grep -q di ujung pipe: ia menutup pipe lebih awal, dd kena
# SIGPIPE, dan "set -o pipefail" menganggapnya gagal walau magic-nya benar.
magic=$(dd if="$IMAGE" bs=1 skip=56 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
[ "$magic" = "41524d64" ] || die "Bukan ARM64 Image (magic di offset 0x38 tidak ada)"
printf '  file   : %s\n  ukuran : %s\n' "$IMAGE" "$(du -h "$IMAGE" | cut -f1)"

step "Rain workdir di HP"
adb shell "rm -rf $WORK; mkdir -p $WORK"
adb shell '[ -x /data/local/tmp/magiskboot ]' || die "magiskboot tidak ada di /data/local/tmp"
adb push "$BASE_IMG" "$WORK/base.img" >/dev/null
adb push "$IMAGE" "$WORK/Image" >/dev/null

step "Ganti kernel + repack"
REP="$(adb shell "cd $WORK && \
  cp /data/local/tmp/magiskboot . && \
  ./magiskboot unpack base.img >/dev/null 2>&1 || echo UNPACK_FAIL; \
  echo DT_SHA=\$(sha1sum dtb | cut -c1-40); \
  echo RD_SHA=\$(sha1sum ramdisk.cpio | cut -c1-40); \
  cp Image kernel && \
  ./magiskboot repack base.img out.img >/dev/null 2>&1 || echo REPACK_FAIL; \
  echo SIZE=\$(stat -c %s out.img)" 2>&1 | tr -d '\r')"
printf '%s\n' "$REP" | sed 's/^/  /'
printf '%s' "$REP" | grep -q UNPACK_FAIL && die "unpack gagal"
printf '%s' "$REP" | grep -q REPACK_FAIL && die "repack gagal"

step "Verifikasi image hasil"
VER="$(adb shell "cd $WORK && rm -rf chk && mkdir chk && cd chk && \
  cp ../out.img . && ../magiskboot unpack out.img >/dev/null 2>&1 || echo UNPACK2_FAIL; \
  echo K_MAGIC=\$(dd if=kernel bs=1 skip=56 count=4 2>/dev/null | od -An -tx1 | tr -d ' '); \
  echo K_SHA=\$(sha1sum kernel | cut -c1-40); \
  echo D_SHA=\$(sha1sum dtb | cut -c1-40)" 2>&1 | tr -d '\r')"
printf '%s\n' "$VER" | sed 's/^/  /'
K_SHA_LOCAL="$(shasum -a 1 "$IMAGE" | cut -c1-40)"
K_SHA_DEV="$(printf '%s\n' "$VER" | sed -n 's/^K_SHA=//p')"
[ "$K_SHA_LOCAL" = "$K_SHA_DEV" ] || die "kernel di image tidak sama dengan Image lokal ($K_SHA_LOCAL vs $K_SHA_DEV)"
case "$VER" in *'K_MAGIC=41524d64'*) : ;; *) die "kernel di image bukan ARM64 Image" ;; esac
D_BASE="$(printf '%s\n' "$REP" | sed -n 's/^DT_SHA=//p')"
D_NEW="$(printf '%s\n' "$VER" | sed -n 's/^D_SHA=//p')"
[ "$D_BASE" = "$D_NEW" ] || die "dtb berubah ($D_BASE vs $D_NEW)"
c_green "kernel diganti, dtb & ramdisk tidak berubah."

step "Tarik image"
adb pull "$WORK/out.img" "$OUT_IMG" >/dev/null
SHA="$(shasum -a 256 "$OUT_IMG" | cut -d' ' -f1)"
printf 'sha256=%s\nbase=%s\nkernel=%s\n' "$SHA" "$(basename "$BASE_IMG")" "$K_SHA_LOCAL" > "$OUT_IMG.verified"
c_green "Image: $OUT_IMG ($(du -h "$OUT_IMG" | cut -f1))"

if [ "$FLASH" -eq 0 ]; then
  step "Selesai (tanpa flash)"
  c_dim "Flash manual: bash scripts/13-flash-boot.sh $OUT_IMG"
  exit 0
fi

step "Flash + reboot"
adb reboot bootloader
for _ in $(seq 1 30); do
  fastboot devices | grep -q fastboot && break
  sleep 2
done
fastboot devices | grep -q fastboot || die "HP tidak masuk fastboot."
fastboot flash boot "$OUT_IMG"
fastboot reboot
adb wait-for-device
for _ in $(seq 1 100); do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 3
done

step "Verifikasi setelah boot"
dev_su 'uname -r; zcat /proc/config.gz | grep -E "^CONFIG_(BINFMT_MISC|USER_NS)="' | tr -d '\r'
dev_su 'ls /proc/sys/fs/binfmt_misc/ 2>/dev/null; cat /proc/sys/fs/binfmt_misc/box64 2>/dev/null' | tr -d '\r'
dev_su 'pidof s6-svscan; netstat -tln 2>/dev/null | grep LISTEN | grep -E ":22 "' | tr -d '\r'
