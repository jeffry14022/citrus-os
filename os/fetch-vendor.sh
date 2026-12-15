#!/usr/bin/env bash
# Ambil modul kernel + firmware Wi-Fi dari HP (Android masih jalan) ke
# build/os/vendor.tar.gz. Dibutuhkan karena partisi "vendor" adalah logical
# (dm-*) di dalam super, jadi tidak bisa di-mount oleh Citrus OS.
#
#   bash os/fetch-vendor.sh
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

OUT="$BUILD_DIR/os/vendor.tar.gz"
require_device
mkdir -p "$BUILD_DIR/os"

step "Ambil /vendor/lib/modules + /vendor/firmware + firmware Wi-Fi"
cat > /tmp/fetch-vendor.sh <<'EOS'
#!/system/bin/sh
set -u
cd /
tar czf /data/local/tmp/vendor.tar.gz \
  vendor/lib/modules vendor/firmware \
  vendor/firmware_mnt/image/wlanmdsp.mbn \
  vendor/firmware_mnt/image/bdwlan.*
echo "tar_rc=$?"
ls -lh /data/local/tmp/vendor.tar.gz
EOS
adb push /tmp/fetch-vendor.sh /data/local/tmp/fetch-vendor.sh >/dev/null
adb shell '/debug_ramdisk/su -c "sh /data/local/tmp/fetch-vendor.sh"' 2>&1 | tr -d '\r' | tail -3
adb pull /data/local/tmp/vendor.tar.gz "$OUT" >/dev/null
adb shell '/debug_ramdisk/su -c "rm -f /data/local/tmp/vendor.tar.gz"' || true

step "Isi"
tar tzf "$OUT" | sed -n '1,5p'
printf '  jumlah : %s file\n  ukuran : %s\n' "$(tar tzf "$OUT" | wc -l | tr -d ' ')" "$(du -h "$OUT" | cut -f1)"
