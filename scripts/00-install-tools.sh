#!/usr/bin/env bash
# Pasang alat yang dibutuhkan di macOS: adb + fastboot, plus cek Docker.
# Urutan: Homebrew dulu, kalau gagal pakai paket resmi Google (tanpa brew).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

install_from_google() {
  local opt="$HOME/.local/opt" bin="$HOME/.local/bin"
  local zip="$CACHE_DIR/platform-tools-latest-darwin.zip"
  mkdir -p "$opt" "$bin" "$CACHE_DIR"

  step "Unduh platform-tools resmi Google (~10 MB)"
  curl -fL --retry 3 --progress-bar -o "$zip.part" \
    "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"
  mv "$zip.part" "$zip"

  step "Pasang ke $opt/platform-tools"
  rm -rf "$opt/platform-tools"
  unzip -q "$zip" -d "$opt"
  ln -sf "$opt/platform-tools/adb"      "$bin/adb"
  ln -sf "$opt/platform-tools/fastboot" "$bin/fastboot"

  c_green "Terpasang di $bin (sudah ada di PATH)."
}

# Android SDK yang sudah ada di mesin ini (mis. dari Android Studio / flutter).
link_existing_sdk() {
  local bin="$HOME/.local/bin"
  local candidates=(
    "${ANDROID_HOME:-}/platform-tools"
    "${ANDROID_SDK_ROOT:-}/platform-tools"
    "$HOME/Library/Android/sdk/platform-tools"
    "/usr/local/share/android-sdk/platform-tools"
    "/usr/local/share/android-commandlinetools/platform-tools"
  )
  local d
  for d in "${candidates[@]}"; do
    [ -n "$d" ] && [ -x "$d/adb" ] || continue
    mkdir -p "$bin"
    ln -sf "$d/adb" "$bin/adb"
    [ -x "$d/fastboot" ] && ln -sf "$d/fastboot" "$bin/fastboot"
    c_green "Pakai SDK yang sudah ada: $d"
    return 0
  done
  return 1
}

step "Cari adb yang sudah terpasang"
if command -v adb >/dev/null 2>&1; then
  c_green "Sudah ada: $(command -v adb)"
  link_existing_sdk >/dev/null 2>&1 || true
else
  step "Cari Android SDK lokal"
  if ! link_existing_sdk; then
    step "Cek Homebrew"
    if command -v brew >/dev/null 2>&1; then
      if ! brew install android-platform-tools; then
        c_red "Homebrew gagal (biasanya dl.google.com diblokir). Coba unduh langsung."
        install_from_google || c_red "Unduhan Google juga gagal — lihat catatan di bawah."
      fi
    else
      install_from_google || c_red "Unduhan Google gagal — lihat catatan di bawah."
    fi
  fi
fi

if ! command -v adb >/dev/null 2>&1; then
  cat <<'EOF'

  adb belum bisa dipasang otomatis. Pilihan manual:
    1) Android Studio → SDK Manager → SDK Tools → Android SDK Platform-Tools
       lalu: ln -sf ~/Library/Android/sdk/platform-tools/adb ~/.local/bin/adb
    2) Pakai Mac lain / laptop Windows yang punya adb, atau kabel + adb bawaan
       alat lain (mis. platform-tools dari zip Android SDK offline).
  Detail: docs/00-persiapan.md bagian "Kalau adb tidak bisa diunduh".
EOF
  exit 1
fi

step "Versi terpasang"
adb version | head -2
fastboot --version | head -1

step "Cek Docker (dipakai untuk build rootfs)"
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  c_green "Docker aktif: $(docker info --format '{{.ServerVersion}}')"
else
  c_red "Docker belum jalan / belum terpasang."
  c_dim "Install Docker Desktop: brew install --cask docker, lalu buka aplikasinya."
fi

step "Ringkasan"
printf '  adb      : %s\n' "$(command -v adb || echo belum)"
printf '  fastboot : %s\n' "$(command -v fastboot || echo belum)"
printf '  docker   : %s\n' "$(command -v docker || echo belum)"

c_dim "Catatan: Mi Unlock Tool hanya tersedia untuk Windows (atau VM Windows)."
c_dim "Kalau bootloader sudah unlocked, bagian itu boleh dilewati."
