#!/usr/bin/env bash
# DEPRECATED (v1 chroot): kirim rootfs Citrus OS ke /data lewat su/Magisk.
# Untuk boot Citrus v2 (logical `system`), pakai os/mkimage.sh + os/flash.sh.
#
#   bash os/deploy.sh              # ke /data/citrus/rootfs (butuh su/Magisk)
#   DEST=/mnt/media_rw/XXXX bash os/deploy.sh   # ke SD card
#
# Rootfs hanya bisa dipakai kalau /data tidak terenkripsi (fastboot -w) atau
# rootfs diletakkan di SD card. Lihat os/README.md.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

TAR="$BUILD_DIR/dist/citrus-os-rootfs.tar.gz"
DEST="${DEST:-/data/citrus/rootfs}"

require_device
[ -f "$TAR" ] || die "rootfs belum dibuild: $TAR (jalankan: make os)"

step "Kirim rootfs ($(du -h "$TAR" | cut -f1))"
adb push "$TAR" /data/local/tmp/citrus-os.tar.gz >/dev/null

step "Ekstrak ke $DEST"
adb shell "/debug_ramdisk/su -c \"mkdir -p '$DEST' && tar xzf /data/local/tmp/citrus-os.tar.gz -C '$DEST' && rm -f /data/local/tmp/citrus-os.tar.gz && echo 'rootfs terpasang'\""

step "Cek isi"
adb shell "/debug_ramdisk/su -c \"ls '$DEST' | head -12; echo ---; ls '$DEST/sbin/init' '$DEST/usr/sbin/sshd' 2>&1\""
