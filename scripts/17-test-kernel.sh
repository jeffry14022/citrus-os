#!/usr/bin/env bash
# Uji-boot kernel kandidat dengan jaring pengaman.
#
# Alur:
#   1. flash boot.img kandidat (kernel + ramdisk yang sudah diuji isinya)
#   2. tunggu adb hidup (Android boot) sampai TIMEOUT detik
#   3. kalau hidup  -> verifikasi cepat (uname -r, config, modul Wi-Fi) lalu beres
#   4. kalau mati    -> cetak instruksi tombol, tunggu fastboot, lalu PULIHKAN
#                      Android otomatis dengan build/stock/magisk_patched-bootstrap.img
#
# Pemakaian:
#   bash scripts/17-test-kernel.sh                       # pakai build/stock/magisk_kernel-custom.img
#   IMG=path/to/boot.img bash scripts/17-test-kernel.sh
#   TIMEOUT=180 bash scripts/17-test-kernel.sh
#   bash scripts/17-test-kernel.sh --recover             # hanya pulihkan Android
set -uo pipefail
source "$(dirname "$0")/lib.sh"

# --recover: HP sedang hang, kita hanya perlu kembali ke Android.
RECOVER_ONLY=0
[ "${1:-}" = "--recover" ] && RECOVER_ONLY=1

IMG="${IMG:-$BUILD_DIR/stock/magisk_kernel-custom.img}"
RECOVERY="$BUILD_DIR/stock/magisk_patched-bootstrap.img"
TIMEOUT="${TIMEOUT:-150}"
WAIT_FASTBOOT="${WAIT_FASTBOOT:-600}"

[ -f "$IMG" ] || die "boot image tidak ada: $IMG"
[ -f "$RECOVERY" ] || die "image pemulihan tidak ada: $RECOVERY"
need fastboot
need adb

wait_fastboot() {
  local limit=$1 i=0
  while [ "$i" -lt "$limit" ]; do
    fastboot devices 2>/dev/null | grep -q fastboot && return 0
    sleep 1; i=$((i + 1))
  done
  return 1
}

flash() {
  fastboot flash boot "$1" 2>&1 | tail -3
  fastboot reboot >/dev/null 2>&1
}

recover() {
  step "PEMULIHAN: kembali ke Android"
  c_red "Kernel kandidat tidak sampai menghidupkan adb."
  printf '\n  Tahan Volume Bawah + Power ±12 detik sampai layar FASTBOOT muncul.\n'
  printf '  Menunggu fastboot maks %s detik...\n\n' "$WAIT_FASTBOOT"
  wait_fastboot "$WAIT_FASTBOOT" || die "HP tidak masuk fastboot; coba cabut-pasang kabel lalu ulangi"
  step "Flash balik image yang terbukti boot"
  flash "$RECOVERY"
  adb wait-for-device
  for _ in $(seq 1 120); do
    [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 3
  done
  c_green "Android pulih. Kernel kandidat gagal boot — periksa log build."
  exit 1
}

if [ "$RECOVER_ONLY" -eq 1 ]; then
  step "Mode pemulihan saja"
  if adb shell true >/dev/null 2>&1; then
    c_green "Android sudah hidup; tidak ada yang perlu dipulihkan."
    exit 0
  fi
  recover
fi

step "Flash kandidat"
if adb shell true >/dev/null 2>&1; then
  adb reboot bootloader >/dev/null 2>&1 || true
fi
wait_fastboot 60 || die "tidak masuk fastboot"
flash "$IMG"

step "Tunggu Android hidup (maks ${TIMEOUT}s)"
ok=0
for _ in $(seq 1 "$TIMEOUT"); do
  if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then ok=1; break; fi
  sleep 1
done
[ "$ok" -eq 1 ] || recover

step "Kernel berjalan"
printf '  uname : %s\n' "$(adb shell uname -r 2>/dev/null | tr -d '\r')"
printf '  build : %s\n' "$(adb shell 'cat /proc/version' 2>/dev/null | tr -d '\r' | cut -c1-110)"
step "Cek fitur container"
dev_su 'zcat /proc/config.gz | grep -E "^CONFIG_(BINFMT_MISC|PID_NS|USER_NS|NET_NS|IPC_NS|CGROUP_PIDS|OVERLAY_FS)="' | tr -d '\r'
step "Cek modul vendor (vermagic/MODVERSIONS)"
dev_su 'dmesg | grep -iE "disagrees about version|Unknown symbol|module verification failed|qca_cld3" | tail -8' | tr -d '\r'
step "Wi-Fi"
dev_su 'ip -br addr show wlan0 2>/dev/null || echo "  wlan0 belum ada"' | tr -d '\r'
c_green "Kandidat BOOT. Siap lanjut."
