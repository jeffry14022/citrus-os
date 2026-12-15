#!/system/bin/sh
# Hentikan Ubuntu dengan rapi lalu lepas mount.
set -u
BASE=/data/local/ubuntu
CHROOT=$BASE/rootfs

if pidof s6-svscan >/dev/null 2>&1; then
  chroot "$CHROOT" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    /opt/server/shutdown.sh 2>/dev/null || true
  sleep 3
fi

if pidof s6-svscan >/dev/null 2>&1; then
  pkill -f s6-svscan 2>/dev/null
  sleep 1
  pkill -9 -f 's6-svscan' 2>/dev/null
fi

for m in dev/pts dev proc sys; do
  umount -l "$CHROOT/$m" 2>/dev/null
done

echo "Ubuntu dihentikan."
