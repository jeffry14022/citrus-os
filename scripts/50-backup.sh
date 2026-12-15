#!/usr/bin/env bash
# Backup rootfs (state server) ke /sdcard lalu tarik ke Mac.
# Server dihentikan sebentar supaya tarball konsisten.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

require_device
has_root || die "Butuh root."

STAMP="$(date +%Y%m%d-%H%M%S)"
NAME="ubuntu-backup-$STAMP.tar.gz"

step "Hentikan server sementara"
dev_su "$DEVICE_DIR/bin/stop.sh" || true

step "Buat arsip di HP"
dev_su "tar -czf /sdcard/Download/$NAME -C /data/local ubuntu"

step "Tarik ke Mac"
mkdir -p "$BUILD_DIR/backups"
adb pull "/sdcard/Download/$NAME" "$BUILD_DIR/backups/$NAME"
c_green "Backup: $BUILD_DIR/backups/$NAME ($(du -h "$BUILD_DIR/backups/$NAME" | cut -f1))"

step "Nyalakan lagi"
dev_su "$DEVICE_DIR/bin/start.sh" || true

step "Hapus arsip di /sdcard"
adb shell "rm -f /sdcard/Download/$NAME"

c_dim "Restore: push balik file, extract ke /data/local, lalu make start"
