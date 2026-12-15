#!/bin/sh
# Pasang Podman + crun di chroot Ubuntu, lalu bungkus supaya perintah `docker`
# tetap bisa dipakai. Dijalankan sebagai root DI DALAM chroot:
#
#   adb shell '/debug_ramdisk/su -c "chroot /data/local/ubuntu/rootfs \
#       /usr/bin/env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
#       /bin/sh -s"' < scripts/17-podman-setup.sh
#
# Kenapa Podman, bukan dockerd: containerd/dockerd 20.10+ memanggil waitid
# P_PIDFD dan menolak kernel 4.19 ("failed to ensure the kernel supports
# pidfd"). crun tidak memakai pidfd, jadi hanya butuh namespace PID/IPC dan
# cgroup yang tersedia. Kernel kustom (docs/08) menyalakan PID_NS, IPC_NS,
# SYSVIPC, CGROUP_PIDS.
set -eu

echo "== pasang paket =="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq podman crun podman-docker >/tmp/podman-install.log 2>&1
podman --version
crun --version | head -1

echo "== /dev/shm =="
mkdir -p /dev/shm
mountpoint -q /dev/shm || mount -t tmpfs -o size=512m tmpfs /dev/shm

# Android memakai cgroup v1 dengan controller tersebar di /dev/*. Podman butuh
# pohon cgroup v1 di /sys/fs/cgroup. Jangan diubah global (Android juga pakai),
# jadi dibungkus private mount namespace.
cat > /usr/local/bin/podman-cg <<'EOS'
#!/bin/sh
exec unshare -m --propagation private /bin/sh -c '
mount -t tmpfs tmpfs /sys/fs/cgroup 2>/dev/null
for pair in cpu:/dev/cpuctl memory:/dev/memcg blkio:/dev/blkio cpuset:/dev/cpuset; do
  c=${pair%%:*}; src=${pair##*:}
  [ -d "$src" ] || continue
  mkdir -p /sys/fs/cgroup/$c
  mount --bind "$src" /sys/fs/cgroup/$c 2>/dev/null || true
done
exec podman --cgroup-manager=cgroupfs --security-opt label=disable "$@"
' sh "$@"
EOS
chmod +x /usr/local/bin/podman-cg

cat > /usr/local/bin/docker <<'EOS'
#!/bin/sh
exec /usr/local/bin/podman-cg "$@"
EOS
chmod +x /usr/local/bin/docker

echo "== cek =="
/usr/local/bin/docker --version

echo "== uji container (host network, tanpa bridge) =="
timeout 300 /usr/local/bin/docker run --rm --network host \
  docker.io/library/alpine:3.20 sh -c 'uname -m; cat /etc/alpine-release; echo halo-dari-container' \
  2>&1 | tail -8

echo "== selesai =="
