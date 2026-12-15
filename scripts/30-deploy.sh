#!/usr/bin/env bash
# Kirim rootfs + script + Magisk module ke HP.
# Pemakaian: bash scripts/30-deploy.sh [--force] [--no-start]
set -euo pipefail
source "$(dirname "$0")/lib.sh"

FORCE=""
NO_START=0
for arg in "$@"; do
  case "$arg" in
    --force)    FORCE="--force" ;;
    --no-start) NO_START=1 ;;
    *) die "Argumen tidak dikenal: $arg" ;;
  esac
done

require_device
[ "$(device_codename)" = "citrus" ] || die "Device bukan citrus. Berhenti demi keamanan."
has_root || die "Root (Magisk) belum aktif. Lihat docs/02-root-magisk.md."

TARBALL="$(ls -1t "$DIST_DIR"/ubuntu-*-arm64-rootfs.tar.gz 2>/dev/null | head -1 || true)"
[ -n "$TARBALL" ] || die "Rootfs belum dibuild. Jalankan: make rootfs"

step "Rootfs: $TARBALL ($(du -h "$TARBALL" | cut -f1))"
c_dim "Transfer bisa 5-10 menit lewat USB 2.0. Jangan cabut kabel."

adb push "$TARBALL" "$DEVICE_TMP/ubuntu-rootfs.tar.gz"

step "Kirim script kontrol + Magisk module"
adb shell "rm -rf $DEVICE_TMP/ubuntu-device && mkdir -p $DEVICE_TMP/ubuntu-device"
adb push "$REPO_ROOT/device/." "$DEVICE_TMP/ubuntu-device/"

step "Ekstrak & pasang di HP (butuh beberapa menit)"
dev_su "sh $DEVICE_TMP/ubuntu-device/deploy.sh $DEVICE_TMP/ubuntu-rootfs.tar.gz $FORCE"

if [ "$NO_START" -eq 0 ]; then
  step "Nyalakan server"
  dev_su "$DEVICE_DIR/bin/start.sh"
fi

step "Bersihkan file sementara di HP"
adb shell "rm -f $DEVICE_TMP/ubuntu-rootfs.tar.gz"

c_green "Deploy selesai."
c_dim "Cek dari Mac: make verify"
