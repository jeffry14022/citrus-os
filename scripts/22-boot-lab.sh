#!/usr/bin/env bash
# Lab uji-boot berantai: SATU tekan tombol, beberapa kernel diuji berurutan.
#
# Idenya: setiap kali Android hidup, kita bisa masuk fastboot lagi lewat
# `adb reboot bootloader` — tanpa tombol. Jadi urutannya:
#
#   1. tunggu fastboot (kalau HP masih hang: Volume Bawah + Power ±12 detik)
#   2. flash image pemulihan -> Android hidup -> baca jejak uji-boot di `cache`
#   3. untuk setiap kandidat: reboot ke fastboot -> flash -> tunggu adb
#      - hidup  -> catat uname -r, lanjut ke kandidat berikutnya
#      - mati   -> cetak instruksi tombol, pulihkan Android, berhenti
#
# Kandidat bawaan dipilih supaya setiap langkah memisahkan satu variabel:
#   control : kernel STOK yang sudah terbukti boot, dikemas oleh repack-boot.py
#             (kalau ini gagal, alat pengemas/partisi kita yang salah — bukan kernel)
#   chisa   : kernel kustom pihak ketiga (4.19.95) yang dirilis untuk citrus
#             (kalau ini hidup, berarti kernel kustom memang bisa boot di HP ini)
#   ours    : kernel hasil build kita (GCC 9.4 + EFI)
#
# Pemakaian:
#   bash scripts/22-boot-lab.sh                       # control lalu chisa
#   LAB="control chisa ours" bash scripts/22-boot-lab.sh
#   LAB=ours bash scripts/22-boot-lab.sh
#   WAIT_FASTBOOT=7200 bash scripts/22-boot-lab.sh    # tunggu 2 jam
set -uo pipefail
source "$(dirname "$0")/lib.sh"

RECOVERY="$BUILD_DIR/stock/magisk_patched-bootstrap.img"
TIMEOUT="${TIMEOUT:-150}"
WAIT_FASTBOOT="${WAIT_FASTBOOT:-3600}"
LAB="${LAB:-control chisa}"

img_for() {
  case "$1" in
    control) printf '%s' "$BUILD_DIR/stock/boot-stockkernel-host.img" ;;
    chisa)   printf '%s' "$BUILD_DIR/stock/boot-chisa.img" ;;
    ours)    printf '%s' "$BUILD_DIR/stock/magisk_kernel-custom.img" ;;
    *)       printf '%s' "$1" ;;
  esac
}

need fastboot
need adb
[ -f "$RECOVERY" ] || die "image pemulihan tidak ada: $RECOVERY"
for name in $LAB; do
  f="$(img_for "$name")"
  [ -f "$f" ] || die "kandidat '$name' tidak ada: $f"
done

wait_fastboot() {
  local limit=$1 i=0
  while [ "$i" -lt "$limit" ]; do
    fastboot devices 2>/dev/null | grep -q fastboot && return 0
    sleep 1; i=$((i + 1))
  done
  return 1
}

# Jangan pakai `adb wait-for-device`: pada HP yang bootloop perintah itu bisa
# menggantung selamanya (adb sempat muncul lalu hilang) dan skrip tidak pernah
# sampai ke tahap pemulihan. Polling dengan batas waktu lebih jujur.
android_alive() {
  local i left=$TIMEOUT
  while [ "$left" -gt 0 ]; do
    if adb devices | awk 'NR>1 && $2=="device"' | grep -q .; then
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && return 0
    fi
    sleep 3; left=$((left - 3))
  done
  return 1
}

flash_boot() {
  fastboot flash boot "$1" 2>&1 | tail -2 | sed 's/^/  /'
  fastboot reboot >/dev/null 2>&1
}

# Kembali ke fastboot tanpa tombol: dari Android lewat adb, atau tunggu tombol.
to_fastboot() {
  if adb shell true >/dev/null 2>&1; then
    step "Android hidup -> reboot ke fastboot lewat adb"
    adb reboot bootloader >/dev/null 2>&1
    wait_fastboot 90 && return 0
  fi
  printf '\n  Tahan Volume Bawah + Power ±12 detik sampai layar FASTBOOT muncul.\n'
  printf '  Menunggu fastboot maks %s detik...\n\n' "$WAIT_FASTBOOT"
  wait_fastboot "$WAIT_FASTBOOT"
}

hasil=""
simpan() { hasil="$hasil\n  $1 : $2"; }

# --- 0. ke fastboot ---------------------------------------------------------
step "Tahap 0: menuju fastboot"
if [ -n "$(fastboot devices 2>/dev/null)" ]; then
  c_green "sudah di fastboot"
elif to_fastboot; then
  c_green "fastboot siap"
else
  die "HP tidak masuk fastboot"
fi

# --- 1. pulihkan Android + baca jejak --------------------------------------
step "Tahap 1: pulihkan Android (image yang terbukti boot)"
flash_boot "$RECOVERY"
if android_alive; then
  c_green "Android hidup"
else
  die "Android pun tidak hidup setelah flash image stok — cek kabel/partisi"
fi
bash "$(dirname "$0")/21-read-boot-dump.sh" || c_dim "jejak uji-boot tidak terbaca"

# --- 2. uji kandidat -------------------------------------------------------
for name in $LAB; do
  f="$(img_for "$name")"
  step "Uji '$name' ($(basename "$f"))"
  to_fastboot || die "tidak masuk fastboot untuk kandidat $name"
  flash_boot "$f"
  if android_alive; then
    ver="$(dev_su 'uname -r' 2>/dev/null | tr -d '\r')"
    c_green "'$name' HIDUP — uname -r: ${ver:-tidak terbaca}"
    simpan "$name" "HIDUP ($ver)"
  else
    c_red "'$name' TIDAK sampai Android."
    simpan "$name" "MATI"
    step "Pemulihan otomatis"
    if to_fastboot; then
      flash_boot "$RECOVERY"
      if android_alive; then
        c_green "Android pulih"
        step "Panen log kernel yang gagal (pstore)"
        bash "$(dirname "$0")/23-read-pstore.sh" --save || c_dim "pstore tidak terbaca"
      else
        c_red "Android belum pulih; ulangi manual"
      fi
    fi
    break
  fi
done

printf '\n%b\n' "$hasil"
c_dim "Jejak uji-boot: bash scripts/21-read-boot-dump.sh --full"
