#!/usr/bin/env bash
# Ambil bukti kenapa kernel kustom hang: log panic tersimpan (pstore/ramoops)
# + config kernel stok yang asli. Dijalankan setelah Android hidup kembali.
set -uo pipefail
cd "$(dirname "$0")/../.."

echo "== menunggu adb =="
adb wait-for-device
for i in $(seq 1 120); do
  b=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
  [ "$b" = "1" ] && break
  sleep 3
done
echo "boot_completed=${b:-?}"

SU='adb shell /debug_ramdisk/su -c'

echo "== config stok =="
adb shell 'zcat /proc/config.gz' 2>/dev/null | tr -d '\r' > build/kernel/device.config
wc -l build/kernel/device.config
grep -c '^CONFIG_' build/kernel/device.config

echo "== isi /sys/fs/pstore =="
adb shell 'ls -la /sys/fs/pstore/ 2>/dev/null' | tr -d '\r'

echo "== console-ramoops (ekor) =="
adb shell '/debug_ramdisk/su -c "cat /sys/fs/pstore/console-ramoops 2>/dev/null || cat /sys/fs/pstore/console-ramoops-0 2>/dev/null"' 2>/dev/null | tr -d '\r' > build/kernel/pstore-last.log
wc -l build/kernel/pstore-last.log
tail -60 build/kernel/pstore-last.log
