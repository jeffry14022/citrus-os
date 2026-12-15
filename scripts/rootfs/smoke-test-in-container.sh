#!/usr/bin/env bash
# Dijalankan DI DALAM container arm64: boot rootfs dan buktikan sshd melayani.
set -euo pipefail

T=$(ls -1t /work/build/dist/ubuntu-*-arm64-rootfs.tar.gz | head -1)
R=/r
rm -rf "$R" && mkdir -p "$R"
tar -xzf "$T" -C "$R"

mkdir -p "$R/proc" "$R/sys" "$R/dev/pts"
mount -t proc proc "$R/proc"
mount -t sysfs sysfs "$R/sys"
mount --bind /dev "$R/dev"
mount -t devpts devpts "$R/dev/pts"
printf 'nameserver 1.1.1.1\n' > "$R/etc/resolv.conf"

# Persis seperti /data/local/ubuntu/bin/start.sh di HP.
chroot "$R" /opt/server/boot.sh &
BOOT_PID=$!
sleep 6

echo "--- status s6 ---"
chroot "$R" /usr/bin/s6-svstat /etc/s6/services/sshd || true

echo "--- port 22 ---"
chroot "$R" /bin/netstat -tln 2>/dev/null | grep ':22' || echo "(netstat tidak melihat :22)"

echo "--- banner sshd ---"
BANNER=$( (exec 3<>/dev/tcp/127.0.0.1/22; head -c 8 <&3) 2>/dev/null || true )
echo "banner: ${BANNER:-<kosong>}"

case "$BANNER" in
  SSH-2.0*) echo "SMOKE TEST OK" ;;
  *)        echo "GAGAL: sshd tidak menjawab di port 22"; kill "$BOOT_PID" 2>/dev/null || true; exit 1 ;;
esac

echo "--- selftest (server sedang hidup) ---"
chroot "$R" /usr/bin/env -i \
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  /bin/sh -s < /work/scripts/rootfs/selftest-inside.sh || true
echo "SELFTEST SELESAI"

kill "$BOOT_PID" 2>/dev/null || true
sleep 1
