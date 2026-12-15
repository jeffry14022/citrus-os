#!/bin/sh
# Pasang MetaTrader 5 (x86_64 Windows) di dalam chroot Ubuntu memakai
# box64 + Wine 10 + Xvfb. Dijalankan sebagai root DI DALAM chroot:
#
#   adb shell '/debug_ramdisk/su -c "chroot /data/local/ubuntu/rootfs \
#       /usr/bin/env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
#       /bin/sh -s"' < scripts/mt5/setup.sh
#
# Prasyarat: kernel dengan CONFIG_BINFMT_MISC=y dan handler box64 terdaftar
# (lihat docs/08-kernel-binfmt.md). Tanpa itu Wine tidak bisa membuat proses
# x86_64 tambahan dan installer langsung gagal.
set -eu

W=${W:-/opt/wine-10.0-amd64}
export WINEPREFIX=${WINEPREFIX:-/opt/mt5/prefix}
export WINEDEBUG=${WINEDEBUG:--all}
export DISPLAY=:99
LOG=/var/log/mt5-setup.log

echo "== cek binfmt box64 =="
if ! ls /proc/sys/fs/binfmt_misc/box64 >/dev/null 2>&1; then
  echo "GAGAL: handler binfmt 'box64' belum terdaftar."
  echo "Jalankan dulu: sh /data/local/ubuntu/bin/start.sh (kernel kustom), lihat docs/08."
  exit 1
fi
cat /proc/sys/fs/binfmt_misc/box64

echo "== Xvfb =="
if ! pgrep -f "Xvfb $DISPLAY" >/dev/null 2>&1; then
  nohup Xvfb "$DISPLAY" -screen 0 1280x1024x24 >/var/log/xvfb.log 2>&1 &
  sleep 3
fi
xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && echo "Xvfb siap" || echo "Xvfb gagal"

echo "== inisialisasi prefix Wine (bisa 3-10 menit di box64) =="
mkdir -p "$WINEPREFIX"
box64 "$W/bin/wine64" wineboot -u 2>&1 | tail -5
sleep 3

echo "== unduh installer MT5 =="
cd /opt/mt5
[ -s mt5setup.exe ] || curl -fL --retry 3 -o mt5setup.exe \
  https://download.mql5.com/cdn/web/metaquotes.software.corp/mt5/mt5setup.exe
ls -l mt5setup.exe

echo "== install (mode /auto) =="
box64 "$W/bin/wine64" mt5setup.exe /auto 2>&1 | tail -10
sleep 5

echo "== hasil =="
find "$WINEPREFIX/drive_c" -iname 'terminal64.exe' -o -iname 'terminal.exe' 2>/dev/null | head -5
echo "selesai"
