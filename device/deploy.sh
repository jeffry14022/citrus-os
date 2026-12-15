#!/system/bin/sh
# Dijalankan di HP sebagai root oleh scripts/30-deploy.sh
# Argumen: $1 = path tarball rootfs, $2 = opsional "--force"
set -eu
TAR=${1:?path tarball rootfs}
FORCE=${2:-}
BASE=/data/local/ubuntu
CHROOT=$BASE/rootfs
SRC=/data/local/tmp/ubuntu-device

mkdir -p "$BASE/bin" "$BASE/logs" "$CHROOT"

echo "==> pasang script kontrol"
cp -f "$SRC"/bin/*.sh "$BASE/bin/"
chmod 0755 "$BASE"/bin/*.sh

echo "==> siapkan rootfs"
if [ -x "$CHROOT/bin/bash" ] && [ "$FORCE" != "--force" ]; then
  echo "    rootfs sudah ada, dilewati (pakai --force untuk menimpa)"
else
  rm -rf "$CHROOT"
  mkdir -p "$CHROOT"
  tar -xzf "$TAR" -C "$CHROOT"
  echo "    rootfs diekstrak"
fi

echo "==> pasang Magisk module"
MOD=/data/adb/modules/ubuntu-server
mkdir -p "$MOD"
cp -f "$SRC"/magisk/* "$MOD/"
chmod 0755 "$MOD/service.sh"
rm -f "$MOD/disable"
touch "$MOD/update"
chown -R 0:0 "$MOD" 2>/dev/null || true

echo "==> verifikasi"
[ -x "$CHROOT/usr/sbin/sshd" ] && echo "    sshd OK" || echo "    PERINGATAN: sshd tidak ditemukan"
[ -x "$CHROOT/usr/bin/s6-svscan" ] && echo "    s6-svscan OK" || echo "    PERINGATAN: s6-svscan tidak ditemukan"
du -sh "$CHROOT" 2>/dev/null

echo "deploy selesai"
