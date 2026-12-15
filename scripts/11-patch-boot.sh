#!/usr/bin/env bash
# Patch boot.img dengan Magisk TANPA membuka aplikasi Magisk di HP.
# Memakai boot_patch.sh resmi dari APK Magisk, dijalankan di HP lewat adb (tanpa root).
# Pemakaian: bash scripts/11-patch-boot.sh [boot.img]
set -euo pipefail
source "$(dirname "$0")/lib.sh"

BOOT="${1:-$BUILD_DIR/stock/boot.img}"
MAGISK_DIR="$BUILD_DIR/magisk"
PATCH_DIR="$MAGISK_DIR/patch"
AXE="$MAGISK_DIR/x"

[ -f "$BOOT" ] || die "boot.img tidak ada: $BOOT (jalankan make rom dulu)"
require_device
[ "$(device_codename)" = "citrus" ] || die "Device bukan citrus. Berhenti."

step "Siapkan APK Magisk"
if [ ! -f "$MAGISK_DIR/magisk.apk" ]; then
  mkdir -p "$MAGISK_DIR"
  APK_URL="$(curl -fsSL https://api.github.com/repos/topjohnwu/Magisk/releases/latest \
    | grep -oE 'https://[^"]*\.apk' | head -1)"
  [ -n "$APK_URL" ] || die "Tidak bisa menemukan APK Magisk di GitHub."
  c_dim "Unduh: $APK_URL"
  curl -fL --progress-bar -o "$MAGISK_DIR/magisk.apk" "$APK_URL"
fi
MAGISK_VER="$(unzip -p "$MAGISK_DIR/magisk.apk" assets/util_functions.sh 2>/dev/null \
  | sed -n "s/^MAGISK_VER=['\"]\([^'\"]*\)['\"].*/\1/p" | head -1 || true)"
c_dim "Magisk: ${MAGISK_VER:-unknown}"

step "Ekstrak komponen"
rm -rf "$AXE"
unzip -o -q "$MAGISK_DIR/magisk.apk" -d "$AXE" 'assets/boot_patch.sh' 'assets/util_functions.sh' 'lib/arm64-v8a/*'

step "Susun direktori kerja"
rm -rf "$PATCH_DIR"
mkdir -p "$PATCH_DIR"
cp "$AXE/assets/boot_patch.sh" "$AXE/assets/util_functions.sh" "$PATCH_DIR/"
cp "$AXE/lib/arm64-v8a/libmagiskboot.so" "$PATCH_DIR/magiskboot"
cp "$AXE/lib/arm64-v8a/libmagiskinit.so" "$PATCH_DIR/magiskinit"
cp "$AXE/lib/arm64-v8a/libmagisk.so"     "$PATCH_DIR/magisk"
cp "$AXE/lib/arm64-v8a/libinit-ld.so"    "$PATCH_DIR/init-ld"
cp "$BOOT" "$PATCH_DIR/boot.img"
chmod 0755 "$PATCH_DIR"/*
printf '  %-16s %s\n' "boot.img" "$(du -h "$BOOT" | cut -f1)"

step "Kirim ke HP"
adb shell "rm -rf $DEVICE_TMP/magisk-patch && mkdir -p $DEVICE_TMP/magisk-patch"
adb push "$PATCH_DIR/." "$DEVICE_TMP/magisk-patch/" >/dev/null
c_green "Terkirim ke $DEVICE_TMP/magisk-patch"

step "Patch di HP (tanpa root, tanpa UI)"
if ! adb shell "cd $DEVICE_TMP/magisk-patch && BOOTMODE=false sh boot_patch.sh boot.img"; then
  die "boot_patch.sh gagal. Output di atas biasanya menyebut penyebabnya."
fi

step "Ambil hasil"
mkdir -p "$BUILD_DIR/stock"
OUT="$BUILD_DIR/stock/magisk_patched-${MAGISK_VER:-custom}.img"
adb pull "$DEVICE_TMP/magisk-patch/new-boot.img" "$OUT" >/dev/null

step "Verifikasi hasil patch"
# Ramdisk di dalam boot.img terkompresi, jadi 'strings' tidak bisa dipakai.
# Cara benar: unpack lagi di HP, ekstrak 'init' dari ramdisk, bandingkan dengan magiskinit asli.
REF_SHA="$(shasum -a 256 "$AXE/lib/arm64-v8a/libmagiskinit.so" | cut -d' ' -f1)"
VFY="$DEVICE_TMP/magisk-verify"
adb shell "rm -rf $VFY && mkdir -p $VFY"
adb push "$AXE/lib/arm64-v8a/libmagiskboot.so"  "$VFY/magiskboot" >/dev/null
adb push "$AXE/lib/arm64-v8a/libmagiskinit.so"  "$VFY/magiskinit-ref" >/dev/null
adb push "$OUT" "$VFY/new-boot.img" >/dev/null
GET_SHA="$(adb shell "cd $VFY && chmod 755 magiskboot magiskinit-ref \
  && ./magiskboot unpack new-boot.img >/dev/null 2>&1 \
  && ./magiskboot cpio ramdisk.cpio 'extract init init.check' >/dev/null 2>&1 \
  && sha256sum init.check | cut -d' ' -f1" | tr -d '\r')"
adb shell "rm -rf $VFY"

if [ "$GET_SHA" = "$REF_SHA" ] && [ -n "$GET_SHA" ]; then
  c_green "Valid: 'init' di ramdisk = magiskinit ${MAGISK_VER:-} (sha256 ${REF_SHA:0:12}…)"
  printf 'sha256=%s\nref_magiskinit=%s\nmagisk=%s\n' \
    "$(shasum -a 256 "$OUT" | cut -d' ' -f1)" "$REF_SHA" "${MAGISK_VER:-unknown}" \
    > "$OUT.verified"
else
  c_red "Verifikasi GAGAL — 'init' di ramdisk bukan magiskinit."
  c_dim "didapat : ${GET_SHA:-<kosong>}"
  c_dim "harusnya: $REF_SHA"
  c_red "Jangan flash image ini."
  exit 1
fi
adb shell "rm -rf $DEVICE_TMP/magisk-patch"

step "Hasil"
printf '  image  : %s\n' "$OUT"
printf '  ukuran : %s\n' "$(du -h "$OUT" | cut -f1)"
printf '  sha256 : %s\n' "$(shasum -a 256 "$OUT" | cut -d' ' -f1)"
c_dim "Langkah berikutnya: make flash-boot IMG=$OUT"
