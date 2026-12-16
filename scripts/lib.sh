#!/usr/bin/env bash
# Helper bersama untuk semua script. `source` file ini, jangan dieksekusi.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$REPO_ROOT/build"
CACHE_DIR="$BUILD_DIR/cache"
DIST_DIR="$BUILD_DIR/dist"

UBUNTU_VERSION="${UBUNTU_VERSION:-24.04}"
ADMIN_USER="${ADMIN_USER:-admin}"
SERVER_HOST="${SERVER_HOST:-ubuntuserver}"
TZ_NAME="${TZ_NAME:-Asia/Jakarta}"

DEVICE_DIR="/data/local/ubuntu"
DEVICE_TMP="/data/local/tmp"

c_red()   { printf '\033[31m%s\033[0m\n' "$*"; }
c_green() { printf '\033[32m%s\033[0m\n' "$*"; }
c_blue()  { printf '\033[36m%s\033[0m\n' "$*"; }
c_dim()   { printf '\033[2m%s\033[0m\n' "$*"; }
c_yellow() { printf '\033[33m%s\033[0m\n' "$*"; }

die() { c_red "ERROR: $*"; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

need() {
  command -v "$1" >/dev/null 2>&1 || die "'$1' tidak ditemukan. Jalankan: make tools"
}

require_device() {
  need adb
  local n
  n="$(adb devices | awk 'NR>1 && $2=="device"' | wc -l | tr -d ' ')"
  [ "$n" -ge 1 ] || die "Tidak ada HP terdeteksi. Cek kabel USB, USB debugging, dan 'adb devices'."
}

# Magisk (Android 10+, 2SI) menaruh `su` di /debug_ramdisk dan TIDAK menambahkannya
# ke PATH milik `adb shell` — jadi `adb shell "su -c ..."` gagal dengan
# "inaccessible or not found" walau Magisk aktif. Cari biner su sekali, lalu pakai itu.
SU_BIN=""
su_bin() {
  [ -n "$SU_BIN" ] && { printf '%s' "$SU_BIN"; return 0; }
  local c
  for c in /debug_ramdisk/su /sbin/su /system/bin/su /system/xbin/su; do
    if adb shell "[ -x $c ]" >/dev/null 2>&1; then
      SU_BIN="$c"; printf '%s' "$c"; return 0
    fi
  done
  SU_BIN=su; printf 'su'
}

# Jalankan perintah sebagai root di HP (Magisk su).
dev_su() {
  local s; s="$(su_bin)"
  adb shell "$s -c \"$1\""
}

device_codename() {
  adb shell getprop ro.product.device | tr -d '\r'
}

# Sukses hanya jika root (Magisk) benar-benar berfungsi.
# Dibatasi 15 detik: kalau prompt "Superuser request" muncul di layar dan belum
# disetujui, `su` bisa menggantung lama dan membuat skrip terlihat macet.
has_root() {
  local f="$BUILD_DIR/.root_probe" pid i s
  s="$(su_bin)"
  mkdir -p "$BUILD_DIR"
  : > "$f"
  ( adb shell "$s -c id" 2>/dev/null | tr -d '\r' > "$f" ) &
  pid=$!
  for i in $(seq 1 15); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    c_dim "su tidak menjawab dalam 15 detik — kemungkinan prompt izin menunggu di layar HP."
  fi
  wait "$pid" 2>/dev/null || true
  grep -q 'uid=0' "$f" 2>/dev/null
}
