#!/usr/bin/env bash
# Tanam bootstrap root ke ramdisk boot.img, lalu (opsional) flash.
#
# Latar belakang: di MIUI, permintaan `su` dari adb ditolak tanpa dialog kecuali
# kebijakannya sudah ada di database Magisk — dan menulis database butuh root.
# Jalan keluarnya: magiskinit mendukung `overlay.d/*.rc` di ramdisk. File rc itu
# di-inject ke init.rc, sehingga skrip kita dijalankan sebagai root saat boot,
# tanpa aplikasi Magisk dan tanpa dialog.
#
# Skrip ini:
#   1. mendorong rootfs + payload device ke /data/local/tmp (sebagai shell, bukan root)
#   2. menambah overlay.d ke ramdisk image Magisk yang sudah terbukti
#   3. memverifikasi hasil repack (kernel/dtb sama, init tetap magiskinit)
#   4. mem-flash dan reboot, lalu melaporkan hasil bootstrap
#
# Pemakaian:
#   bash scripts/14-boot-bootstrap.sh                 # build + flash
#   bash scripts/14-boot-bootstrap.sh --no-flash      # build saja
#   BASE_IMG=build/stock/magisk_patched-31.1.img bash scripts/14-boot-bootstrap.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"

BASE_IMG="${BASE_IMG:-$BUILD_DIR/stock/magisk_patched-31.1.img}"
OUT_IMG="$BUILD_DIR/stock/magisk_patched-bootstrap.img"
TARBALL="$(ls "$DIST_DIR"/ubuntu-*-arm64-rootfs.tar.gz 2>/dev/null | head -1 || true)"
OVERLAY_DIR="$REPO_ROOT/device/overlay"
WORK="/data/local/tmp/bb"

FLASH=1
for a in "$@"; do
  case "$a" in
    --no-flash) FLASH=0 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

require_device
[ -f "$BASE_IMG" ] || die "Image dasar tidak ada: $BASE_IMG (jalankan: make patch)"
[ -n "$TARBALL" ] || die "Rootfs belum dibuild (jalankan: make rootfs)"
[ -f "$OVERLAY_DIR/ubuntu.rc" ] || die "Hilang: device/overlay/ubuntu.rc"
[ -f "$OVERLAY_DIR/ubuntu-bootstrap.sh" ] || die "Hilang: device/overlay/ubuntu-bootstrap.sh"
need fastboot

step "Payload ke /data/local/tmp (tanpa root)"
adb shell 'rm -rf /data/local/tmp/ubuntu-device; mkdir -p /data/local/tmp/ubuntu-device'
adb push "$REPO_ROOT/device/bin/." "$DEVICE_TMP/ubuntu-device/bin/"             >/dev/null
adb push "$REPO_ROOT/device/deploy.sh" "$DEVICE_TMP/ubuntu-device/deploy.sh"     >/dev/null
adb push "$REPO_ROOT/device/magisk/." "$DEVICE_TMP/ubuntu-device/magisk/"       >/dev/null
adb push "$TARBALL" "$DEVICE_TMP/ubuntu-rootfs.tar.gz" >/dev/null
c_green "payload siap ($(du -h "$TARBALL" | cut -f1) rootfs)"

step "Siapkan workdir di HP"
adb shell "rm -rf $WORK; mkdir -p $WORK/payload; cp /data/local/tmp/magiskboot $WORK/magiskboot 2>/dev/null || true"
adb shell '[ -x /data/local/tmp/magiskboot ]' || die "magiskboot tidak ada di HP (jalankan: make patch)"
adb push "$BASE_IMG" "$WORK/base.img" >/dev/null
adb push "$OVERLAY_DIR/ubuntu.rc"           "$WORK/payload/ubuntu.rc" >/dev/null
adb push "$OVERLAY_DIR/ubuntu-bootstrap.sh" "$WORK/payload/ubuntu-bootstrap.sh" >/dev/null

step "Tambah overlay.d ke ramdisk + verifikasi"
REPORT="$(adb shell "cd $WORK && \
  ./magiskboot unpack base.img >/dev/null 2>&1 || echo BASE_UNPACK_FAIL; \
  echo BASE_K=\$(sha1sum kernel | cut -c1-40); \
  echo BASE_D=\$(sha1sum dtb 2>/dev/null | cut -c1-40); \
  ./magiskboot cpio ramdisk.cpio 'add 0755 overlay.d/sbin/ubuntu-bootstrap.sh payload/ubuntu-bootstrap.sh' >/dev/null || echo ADD1_FAIL; \
  ./magiskboot cpio ramdisk.cpio 'add 0644 overlay.d/ubuntu.rc payload/ubuntu.rc' >/dev/null || echo ADD2_FAIL; \
  ./magiskboot cpio ramdisk.cpio 'exists overlay.d/ubuntu.rc' >/dev/null 2>&1 && echo RC_ENTRY=ok || echo RC_ENTRY=miss; \
  ./magiskboot cpio ramdisk.cpio 'exists overlay.d/sbin/ubuntu-bootstrap.sh' >/dev/null 2>&1 && echo SCRIPT_ENTRY=ok || echo SCRIPT_ENTRY=miss; \
  ./magiskboot repack base.img out.img >/dev/null 2>&1 || echo REPACK_FAIL; \
  rm -rf chk && mkdir chk && cd chk && cp ../out.img . && ../magiskboot unpack out.img >/dev/null 2>&1; \
  echo NEW_K=\$(sha1sum kernel | cut -c1-40); \
  echo NEW_D=\$(sha1sum dtb 2>/dev/null | cut -c1-40); \
  echo SIZE=\$(stat -c %s ../out.img)" 2>&1 | tr -d '\r')"
printf '%s\n' "$REPORT" | sed 's/^/  /'

printf '%s' "$REPORT" | grep -q 'RC_ENTRY=ok'     || die "overlay.d/ubuntu.rc tidak masuk ke ramdisk"
printf '%s' "$REPORT" | grep -q 'SCRIPT_ENTRY=ok' || die "skrip bootstrap tidak masuk ke ramdisk"
printf '%s' "$REPORT" | grep -q 'REPACK_FAIL'     && die "repack gagal"

getf() { printf '%s\n' "$REPORT" | sed -n "s/^$1=//p" | head -1; }
[ "$(getf BASE_K)" = "$(getf NEW_K)" ] || die "kernel berubah setelah repack"
[ "$(getf BASE_D)" = "$(getf NEW_D)" ] || die "dtb berubah setelah repack"
c_green "kernel & dtb identik, overlay masuk."

step "Tarik image"
adb pull "$WORK/out.img" "$OUT_IMG" >/dev/null
SHA="$(shasum -a 256 "$OUT_IMG" | cut -d' ' -f1)"
printf 'sha256=%s\nbase=%s\noverlay=ubuntu.rc,ubuntu-bootstrap.sh\n' "$SHA" "$(basename "$BASE_IMG")" > "$OUT_IMG.verified"
c_green "Image: $OUT_IMG ($(du -h "$OUT_IMG" | cut -f1))"

if [ "$FLASH" -eq 0 ]; then
  step "Selesai (tanpa flash)"
  c_dim "Flash manual: bash scripts/13-flash-boot.sh $OUT_IMG"
  exit 0
fi

step "Flash"
adb reboot bootloader
for _ in $(seq 1 30); do
  fastboot devices | grep -q fastboot && break
  sleep 2
done
fastboot devices | grep -q fastboot || die "HP tidak masuk fastboot."
SLOT="$(fastboot getvar current-slot 2>&1 | grep -oE 'current-slot: *[ab]' | awk '{print $NF}' || true)"
if [ -n "${SLOT:-}" ]; then
  fastboot flash "boot_$SLOT" "$OUT_IMG"
else
  fastboot flash boot "$OUT_IMG"
fi
fastboot reboot
adb wait-for-device

step "Tunggu sistem siap & bootstrap berjalan"
for _ in $(seq 1 100); do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 3
done
# bootstrap berjalan di sys.boot_completed; beri waktu deploy rootfs (bisa 1-3 menit)
for _ in $(seq 1 60); do
  dev_su 'grep -q "bootstrap selesai" /data/local/tmp/ubuntu-bootstrap.log 2>/dev/null' && break
  sleep 3
done
dev_su 'tail -n 25 /data/local/tmp/ubuntu-bootstrap.log' | tr -d '\r' || true

step "Cek root & server"
if has_root; then
  c_green "su untuk adb shell sudah aktif."
else
  c_red "su belum aktif — cek log bootstrap di atas."
fi
dev_su 'pidof s6-svscan; netstat -tln 2>/dev/null | grep -E ":22 " || true' | tr -d '\r' || true
