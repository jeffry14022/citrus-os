#!/usr/bin/env bash
# Ambil boot.img + vbmeta.img dari ROM fastboot resmi Xiaomi.
# Pemakaian: bash scripts/12-extract-rom.sh <citrus_...tar.gz | .zip>
set -euo pipefail
source "$(dirname "$0")/lib.sh"

ROM="${1:-}"
[ -n "$ROM" ] || die "Pemakaian: bash scripts/12-extract-rom.sh <file-ROM-fastboot>"
[ -f "$ROM" ] || die "File tidak ditemukan: $ROM"

STOCK="$BUILD_DIR/stock"
mkdir -p "$STOCK"

case "$ROM" in
  *.tgz|*.tar.gz|*.tar) KIND=tar ;;
  *.zip)                KIND=zip ;;
  *) die "Format tidak dikenal. ROM fastboot Xiaomi biasanya .tar.gz atau .zip" ;;
esac

LIST="$(mktemp)"
trap 'rm -f "$LIST"' EXIT

case "$KIND" in
  tar) tar -tzf "$ROM" > "$LIST" ;;
  zip) unzip -Z1 "$ROM" > "$LIST" ;;
esac

step "Inspeksi ROM: $(basename "$ROM")"
printf '  entri di arsip : %s\n' "$(wc -l < "$LIST" | tr -d ' ')"

# Recovery ROM Xiaomi menyimpan isinya dengan nama generik (boot.img, META-INF/...),
# jadi nama file arsip ikut dipakai sebagai bukti codename.
WHOLE="$LIST"
printf '%s\n' "$(basename "$ROM")" >> "$WHOLE"

if grep -qiE '(^|/)(lime|limee|lemon|juice|courbet|gram|curtana|excalibur)' "$WHOLE"; then
  c_red "PERINGATAN: arsip ini terlihat untuk codename selain citrus."
  die "Jangan lanjut — salah ROM bisa brick permanen."
fi
if grep -qi 'citrus' "$WHOLE"; then
  c_green "Codename citrus terdeteksi (nama file atau isi arsip)."
else
  c_red "PERINGATAN: tidak ada kata 'citrus' sama sekali. Pastikan ini memang ROM Poco M3."
  c_dim "Kalau nama file sudah benar, cek lagi bagian 'Verify' di halaman unduhan."
fi

extract_entry() {
  local entry="$1" out="$2"
  [ -n "$entry" ] || die "Entri $out tidak ada di dalam ROM"
  case "$KIND" in
    tar) tar -xzOf "$ROM" "$entry" > "$out" ;;
    zip) unzip -p  "$ROM" "$entry" > "$out" ;;
  esac
  [ -s "$out" ] || die "Gagal mengekstrak $entry"
  printf '  %-12s: %8s  sha256=%s\n' "$(basename "$out")" \
    "$(du -h "$out" | cut -f1)" "$(shasum -a 256 "$out" | cut -d' ' -f1)"
}

step "Ekstrak partisi"
find_entry() {
  local e=""
  for pat in "$@"; do
    e="$(grep -E "$pat" "$LIST" | head -1 || true)"
    [ -n "$e" ] && { printf '%s' "$e"; return 0; }
  done
  printf ''
}

# Fastboot ROM: images/boot.img · Recovery ROM: boot.img di root atau firmware-update/
BOOT_ENTRY="$(find_entry '(^|/)images/boot\.img$' '^boot\.img$' '(^|/)firmware-update/boot\.img$')"
VBMETA_ENTRY="$(find_entry '(^|/)images/vbmeta\.img$' '(^|/)firmware-update/vbmeta\.img$' '^vbmeta\.img$')"
DTBO_ENTRY="$(find_entry '(^|/)images/dtbo\.img$' '(^|/)firmware-update/dtbo\.img$' '^dtbo\.img$')"

[ -n "$BOOT_ENTRY" ] || die "boot.img tidak ditemukan di arsip ini. Pastikan file ROM utuh."
c_dim "boot.img diambil dari: $BOOT_ENTRY"

extract_entry "$BOOT_ENTRY"   "$STOCK/boot.img"
[ -n "$VBMETA_ENTRY" ] && extract_entry "$VBMETA_ENTRY" "$STOCK/vbmeta.img"
[ -n "$DTBO_ENTRY" ]   && extract_entry "$DTBO_ENTRY"   "$STOCK/dtbo.img"

ROM_STEM="$(basename "$ROM" | sed -E 's/\.(zip|tgz|tar\.gz|tar)$//I')"
VERSION_ROM="$(printf '%s' "$ROM_STEM" | grep -oE 'V[0-9][A-Za-z0-9.]*' | head -1 | sed 's/\.*$//' || true)"

norm_ver() { printf '%s' "$1" | tr -d '\r' | tr '[:lower:]' '[:upper:]' | sed 's/^V//; s/\.*$//'; }

step "Bandingkan dengan HP"
if command -v adb >/dev/null && adb get-state >/dev/null 2>&1; then
  DEV_INCR="$(adb shell getprop ro.build.version.incremental | tr -d '\r')"
  DEV_MIUI="$(adb shell getprop ro.miui.ui.version.name | tr -d '\r')"
  DEV_ANDROID="$(adb shell getprop ro.build.version.release | tr -d '\r')"
  printf '  HP   : MIUI %s, incremental %s, Android %s\n' "$DEV_MIUI" "$DEV_INCR" "$DEV_ANDROID"
  printf '  ROM  : %s\n' "${VERSION_ROM:-<tidak terbaca dari nama file>}"
  if [ -n "${VERSION_ROM:-}" ] && [ -n "$DEV_INCR" ] \
     && [ "$(norm_ver "$VERSION_ROM")" != "$(norm_ver "$DEV_INCR")" ]; then
    c_red "PERINGATAN: versi ROM != versi yang terpasang."
    c_dim "boot.img harus dari versi yang SAMA persis dengan yang ada di HP."
    c_dim "Kalau tidak yakin, pakai ROM fastboot dengan versi identik."
  else
    c_green "Versi cocok (atau tidak bisa dibandingkan)."
  fi
else
  c_dim "HP tidak terdeteksi (adb). Lewati pembandingan versi."
fi

step "Manifest"
{
  echo "rom=$ROM"
  echo "date=$(date)"
  echo "version_rom=${VERSION_ROM:-unknown}"
  echo "boot_sha256=$(shasum -a 256 "$STOCK/boot.img" | cut -d' ' -f1)"
} > "$STOCK/manifest.txt"
cat "$STOCK/manifest.txt" | sed 's/^/  /'

c_green "Selesai. boot.img siap dipatch Magisk: $STOCK/boot.img"
c_dim "Langkah: push ke HP → Magisk → Install → Select and Patch a File → tarik hasilnya."
c_dim "Lalu: make flash-boot IMG=build/stock/magisk_patched-xxxx.img"
