#!/usr/bin/env bash
# Uji apakah kernel kustom bisa BOOT, dengan bukti log — bukan tebak-tebakan.
#
#   bash scripts/18-debug-boot.sh            # build + flash kernel debug, reboot
#   bash scripts/18-debug-boot.sh --collect  # setelah Android pulih: baca log
#
# Initramfs debug (os/debug/init) menulis `dmesg` ke 2 MiB terakhir partisi
# cache (atau userdata) sebagai data mentah, lalu berhenti. Kalau HP diam di
# logo, tahan Volume Bawah + Power untuk masuk fastboot; skrip --collect
# memulihkan Android lalu membaca/menarik log itu.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

IMAGE="${IMAGE:-$BUILD_DIR/kernel/Image}"
BASE_IMG="${BASE_IMG:-$BUILD_DIR/stock/magisk_patched-bootstrap.img}"
OUT_IMG="$BUILD_DIR/os/boot-debug.img"
IR="$BUILD_DIR/os/debug-initramfs"
WORK=/data/local/tmp/citrusdbg
REGION=$((2 * 1024 * 1024))
COLLECT="$BUILD_DIR/kernel/debug-boot.log"

collect() {
  # Kalau HP belum di Android, pulihkan dulu (fastboot harus sudah aktif).
  if ! adb shell true >/dev/null 2>&1; then
    step "Android belum hidup — pulihkan dulu"
    local rf="$BUILD_DIR/stock/magisk_patched-bootstrap.img"
    [ -f "$rf" ] || die "image pemulihan tidak ada: $rf"
    fastboot devices 2>/dev/null | grep -q fastboot || {
      printf '  Menunggu fastboot (tahan Volume Bawah + Power ±12 detik), maks %s detik...\n' "${WAIT_FASTBOOT:-900}"
      local i=0
      while [ "$i" -lt "${WAIT_FASTBOOT:-900}" ]; do
        fastboot devices 2>/dev/null | grep -q fastboot && break
        sleep 2; i=$((i + 2))
      done
      fastboot devices 2>/dev/null | grep -q fastboot || die "HP tidak masuk fastboot"
    }
    fastboot flash boot "$rf" 2>&1 | tail -2
    fastboot reboot >/dev/null 2>&1
    adb wait-for-device
    for _ in $(seq 1 120); do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 3
    done
  fi

  step "Mencari dump di partisi (cache, lalu userdata)"
  local found=0
  for p in cache userdata; do
    local secs off
    secs=$(dev_su "cat /sys/class/block/\$(basename \$(readlink -f /dev/block/by-name/$p))/size 2>/dev/null" | tr -d '\r')
    [ -n "$secs" ] || continue
    off=$(( (secs * 512 - REGION) / 1024 / 1024 ))
    [ "$off" -gt 0 ] || continue
    dev_su "dd if=/dev/block/by-name/$p bs=1M skip=$off count=2 2>/dev/null" > "/tmp/dump-$p.bin"
    if grep -qa "CITRUS-DEBUG-DUMP" "/tmp/dump-$p.bin" 2>/dev/null; then
      awk '/=== CITRUS-DEBUG-DUMP/{p=1} p' "/tmp/dump-$p.bin" | tr -d '\r' > "$COLLECT"
      printf '  dump ditemukan di %s (%s baris)\n' "$p" "$(wc -l < "$COLLECT" | tr -d ' ')"
      found=1
      break
    fi
  done
  [ "$found" -eq 1 ] || { c_red "Tidak ada dump. Kernel mungkin mati sebelum initramfs jalan."; exit 1; }
  step "Penyebab (baris penting terakhir)"
  grep -nE "Kernel panic|Unable to handle|Call trace|Internal error|BUG:|WARNING:|Oops|watchdog|rcu_|hung task|not syncing|failed|error" "$COLLECT" | tail -25
  echo
  echo "  Log lengkap: $COLLECT"
  step "Ekor log"
  tail -30 "$COLLECT"
}

if [ "${1:-}" = "--collect" ]; then
  collect
  exit 0
fi

require_device
[ -f "$IMAGE" ] || die "kernel belum ada: $IMAGE"

step "Build initramfs debug"
mkdir -p "$IR"
docker run --rm --platform linux/arm64 \
  -v "$(cd "$(dirname "$0")/../os/debug" && pwd)":/src:ro -v "$IR":/out debian:bookworm bash -c '
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq busybox-static cpio >/dev/null
rm -rf /ir && mkdir -p /ir/bin /ir/sbin /ir/proc /ir/sys /ir/dev /ir/tmp /ir/run /ir/mnt /ir/newroot
cp /src/init /ir/init
cp /bin/busybox /ir/bin/busybox
/ir/bin/busybox --install -s /ir/bin
chmod +x /ir/init /ir/bin/busybox
cd /ir && find . | cpio -o -H newc 2>/dev/null > /out/initramfs.cpio
'
printf '  initramfs: %s (dengan /proc /sys /dev /tmp)\n' "$(du -h "$IR/initramfs.cpio" | cut -f1)"

step "Repack boot.img (kernel + initramfs debug)"
adb shell "rm -rf $WORK; mkdir -p $WORK"
adb push "$BASE_IMG" "$WORK/base.img" >/dev/null
adb push "$IMAGE" "$WORK/Image" >/dev/null
adb push "$IR/initramfs.cpio" "$WORK/ramdisk-debug.cpio" >/dev/null
adb shell "cd $WORK && cp /data/local/tmp/magiskboot . && \
  ./magiskboot unpack base.img >/dev/null 2>&1 && \
  cp Image kernel && cp ramdisk-debug.cpio ramdisk.cpio && \
  ./magiskboot repack base.img out.img >/dev/null 2>&1 && \
  echo REPACK_OK" | tr -d '\r' | grep -q REPACK_OK || die "repack gagal"
adb pull "$WORK/out.img" "$OUT_IMG" >/dev/null
c_green "Image debug: $OUT_IMG"

step "Flash + reboot"
adb reboot bootloader >/dev/null 2>&1 || true
for _ in $(seq 1 60); do fastboot devices 2>/dev/null | grep -q fastboot && break; sleep 1; done
fastboot flash boot "$OUT_IMG" 2>&1 | tail -2
fastboot reboot >/dev/null 2>&1

printf '\n  Tunggu ±60 detik. Kalau layar diam di logo POCO:\n'
printf '    tahan Volume Bawah + Power ±12 detik -> FASTBOOT\n'
printf '  Lalu jalankan: bash scripts/18-debug-boot.sh --collect\n'
printf '  (skrip akan memulihkan Android dulu, baru membaca log)\n'
