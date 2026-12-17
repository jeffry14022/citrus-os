#!/usr/bin/env bash
# Build rootfs Citrus OS (Debian bookworm minimal, arm64) di dalam Docker.
#
#   bash os/build.sh                 # hasil: build/os/rootfs.tar.gz
#   WIFI_SSID=rumah WIFI_PASS=rahasia bash os/build.sh
#
# Rootfs ini dipakai os/mkimage.sh untuk membuat ext4 partisi logical `system`
# (build/os/system-citrus.img), yang di-mount initramfs Citrus OS sebagai `/`.
# Tidak ada systemd; init = s6-svscan.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
KIT="$(cd "$ROOT/.." && pwd)"
BUILD="$KIT/build/os"
DIST="$KIT/build/dist"
OUT="$DIST/citrus-os-rootfs.tar.gz"
IMG="citrus-os-builder"
WIFI_SSID="${WIFI_SSID:-}"
WIFI_PASS="${WIFI_PASS:-}"
SSH_PUBKEY="${SSH_PUBKEY:-$HOME/.ssh/id_ed25519_poco.pub}"

mkdir -p "$BUILD" "$DIST"

step() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }

step "Siapkan kunci SSH"
if [ ! -f "$SSH_PUBKEY" ]; then
  echo "Kunci $SSH_PUBKEY tidak ada. Membuat kunci baru di $BUILD/ssh/ ..."
  mkdir -p "$BUILD/ssh"
  ssh-keygen -t ed25519 -N '' -C citrus-os -f "$BUILD/ssh/id_ed25519" >/dev/null
  SSH_PUBKEY="$BUILD/ssh/id_ed25519.pub"
  echo "Simpan kunci privatnya: $BUILD/ssh/id_ed25519"
fi

step "Build di Docker (dibutuhkan Docker Desktop / engine arm64)"
if [ "${1:-}" = "--fresh" ]; then
  docker rm -f "$IMG" >/dev/null 2>&1 || true
fi
if docker inspect "$IMG" >/dev/null 2>&1; then
  docker start "$IMG" >/dev/null 2>&1 || true
  # chroot butuh /proc sendiri -> container harus privileged. Container lama
  # (dibuat sebelum aturan ini) di-upgrade tanpa kehilangan isi /rootfs.
  if ! docker exec "$IMG" sh -c 'mkdir -p /tmp/.mnttest && mount -t proc proc /tmp/.mnttest 2>/dev/null && umount /tmp/.mnttest' >/dev/null 2>&1; then
    echo "  container lama tanpa hak mount -> dibuat ulang privileged (rootfs dipertahankan)"
    docker commit "$IMG" citrus-os-builder-tmp >/dev/null
    docker rm -f "$IMG" >/dev/null
    docker run -d --name "$IMG" --privileged --platform linux/arm64 citrus-os-builder-tmp sleep infinity >/dev/null
    docker rmi citrus-os-builder-tmp >/dev/null 2>&1 || true
  fi
  echo "  container $IMG dipakai ulang (pakai --fresh untuk mulai dari nol)"
else
  docker run -d --name "$IMG" --privileged --platform linux/arm64 debian:bookworm sleep infinity >/dev/null
fi

docker exec "$IMG" bash -c "apt-get update -qq && apt-get install -y -qq debootstrap >/dev/null"

if docker exec "$IMG" test -f /rootfs/etc/debian_version 2>/dev/null; then
  echo "  rootfs sudah ada, debootstrap dilewati"
else
step "debootstrap Debian bookworm arm64 (minbase)"
docker exec "$IMG" bash -c "
set -e
debootstrap --arch=arm64 --variant=minbase --include=ca-certificates bookworm /rootfs http://deb.debian.org/debian >/tmp/debootstrap.log 2>&1
echo 'debootstrap selesai'
"
fi

step "Salin overlay"
# Debian bookworm memakai merged-usr: /sbin, /bin, /lib adalah symlink ke
# /usr/*. docker cp menolak menimpa symlink itu dengan direktori, jadi overlay
# diekstrak lewat tar di dalam container (init ada di usr/sbin/init, dan
# /sbin/init tetap valid karena symlink).
tar -C "$ROOT/overlay" -cf - . | docker exec -i "$IMG" tar -C /rootfs -xf -
# Git tidak menyimpan bit executable secara andal antar-platform: normalisasi.
docker exec "$IMG" bash -c 'chmod 755 /rootfs/usr/sbin/init /rootfs/usr/local/bin/docker; chmod 755 /rootfs/etc/s6/services/*/run; chmod 755 /rootfs/etc/s6/services/*/finish 2>/dev/null; true'
# Kunci SSH (authorized_keys root)
docker exec "$IMG" mkdir -p /rootfs/root/.ssh
docker cp "$SSH_PUBKEY" "$IMG:/rootfs/root/.ssh/authorized_keys"
docker exec "$IMG" chmod 700 /rootfs/root/.ssh /rootfs/root/.ssh/authorized_keys

step "Bangun layar awal (citrus-ui)"
# gcc hanya dipasang di container builder, tidak masuk rootfs. Rootfs memakai
# libc statis supaya program jalan tanpa pustaka tambahan.
docker cp "$ROOT/ui/citrus-ui.c" "$IMG:/tmp/citrus-ui.c"
docker exec "$IMG" bash -c '
set -e
if ! command -v gcc >/dev/null 2>&1; then
  apt-get install -y -qq --no-install-recommends gcc libc6-dev >/dev/null
fi
mkdir -p /rootfs/usr/local/bin
gcc -O2 -static -s -o /rootfs/usr/local/bin/citrus-ui /tmp/citrus-ui.c
rm -f /tmp/citrus-ui.c
chmod 755 /rootfs/usr/local/bin/citrus-ui
'
docker exec "$IMG" sh -c 'ls -l /rootfs/usr/local/bin/citrus-ui'

step "Konfigurasi paket di dalam rootfs"
docker exec "$IMG" bash -c "
set -e
export DEBIAN_FRONTEND=noninteractive
mkdir -p /rootfs/dev /rootfs/proc /rootfs/sys /rootfs/dev/pts
mount -t proc proc /rootfs/proc
mount --bind /dev /rootfs/dev
mount --bind /dev/pts /rootfs/dev/pts
mount --bind /sys /rootfs/sys
# DNS harus ada SEBELUM apt: kalau tidak, semua paket 'Unable to locate'.
printf 'nameserver 1.1.1.1\\nnameserver 9.9.9.9\\n' > /rootfs/etc/resolv.conf
chroot /rootfs bash -c '
set -e
apt-get update -qq
# Nama paket Debian: wpasupplicant (bukan wpa_supplicant), dan berkas
# /etc/containers/* berasal dari golang-github-containers-common.
apt-get install -y -qq --no-install-recommends \
  openssh-server s6 iproute2 iputils-ping curl wget ca-certificates nano less htop procps \
  kmod locales tzdata rsync file \
  busybox-static \
  wpasupplicant isc-dhcp-client iw rfkill wireless-regdb \
  podman crun conmon uidmap slirp4netns fuse-overlayfs golang-github-containers-common \
  buildah containernetworking-plugins >/tmp/apt.log 2>&1
ln -sf /usr/share/zoneinfo/Asia/Jakarta /etc/localtime
echo citrusos > /etc/hostname
# Kernel ini tanpa devtmpfs: node device diisi oleh mdev (busybox) lewat
# helper hotplug kernel, bukan udev.
ln -sf /bin/busybox /usr/sbin/mdev
printf \"127.0.0.1 localhost citrusos\\n::1 localhost citrusos\\n\" > /etc/hosts
printf \"nameserver 1.1.1.1\\nnameserver 9.9.9.9\\n\" > /etc/resolv.conf
mkdir -p /var/lib/containers /run/sshd /var/log/s6
ssh-keygen -A >/dev/null
# Jangan dikunci: sebagian PAM menolak akun terkunci walau login pakai kunci.
# Password acak + PasswordAuthentication no = tetap hanya kunci yang bisa masuk.
echo \"root:\$(head -c 32 /dev/urandom | base64 | tr -d /=+)\" | chpasswd
apt-get clean
rm -rf /var/lib/apt/lists/*
'
umount /rootfs/sys /rootfs/dev/pts /rootfs/dev /rootfs/proc 2>/dev/null || true
"

step "Konfigurasi Wi-Fi"
# Kredensial bisa dari env atau ~/.citrus-wifi (supaya tidak masuk riwayat shell):
#   ssid=namawifi
#   psk=rahasia
#   ip=192.168.18.50/24     (opsional, statis)
#   gw=192.168.18.1         (opsional)
SRC_CONF="$HOME/.citrus-wifi"
if [ -f "$SRC_CONF" ]; then
  [ -n "$WIFI_SSID" ] || WIFI_SSID="$(sed -n 's/^ssid=//p' "$SRC_CONF" | head -1)"
  [ -n "$WIFI_PASS" ] || WIFI_PASS="$(sed -n 's/^psk=//p' "$SRC_CONF" | head -1)"
  IP_LINE="$(sed -n 's/^ip=//p' "$SRC_CONF" | head -1)"
  GW_LINE="$(sed -n 's/^gw=//p' "$SRC_CONF" | head -1)"
else
  IP_LINE=""
  GW_LINE=""
fi

if [ -n "$WIFI_SSID" ]; then
  {
    printf 'ssid=%s\npsk=%s\n' "$WIFI_SSID" "$WIFI_PASS"
    [ -n "$IP_LINE" ] && printf 'ip=%s\n' "$IP_LINE"
    [ -n "$GW_LINE" ] && printf 'gw=%s\n' "$GW_LINE"
  } > "$BUILD/wifi.conf"
  docker cp "$BUILD/wifi.conf" "$IMG:/rootfs/etc/citrus/wifi.conf"
  docker exec "$IMG" chmod 600 /rootfs/etc/citrus/wifi.conf
  rm -f "$BUILD/wifi.conf"
  # Jangan cetak SSID: riwayat terminal dan log build bisa ikut tersimpan.
  echo "Wi-Fi terpasang dari ~/.citrus-wifi${IP_LINE:+ (statis)}"
else
  echo "PERINGATAN: Wi-Fi belum diisi. Buat ~/.citrus-wifi atau set WIFI_SSID/WIFI_PASS."
  echo "Tanpa Wi-Fi, Citrus OS tidak bisa diakses lewat jaringan."
fi

step "Lepas mount chroot"
# Wajib: /proc dan /sys yang masih ter-mount akan ikut ter-tar (bukan isi rootfs,
# dan ukurannya besar). Umount rekursif, lalu pastikan sudah bersih.
docker exec "$IMG" bash -c '
for d in /rootfs/dev/pts /rootfs/dev /rootfs/sys /rootfs/proc; do
  mountpoint -q "$d" && umount -l "$d" 2>/dev/null || true
done
grep -E " /rootfs/(proc|sys|dev)" /proc/mounts && { echo "  mount masih ada, umount gagal"; exit 1; } || echo "  bersih"
'

step "Pack rootfs"
docker exec "$IMG" bash -c 'rm -f /tmp/rootfs.tar.gz'
docker exec "$IMG" tar -C /rootfs --exclude='./proc/*' --exclude='./sys/*' --exclude='./dev/*' \
  -czf /tmp/rootfs.tar.gz .
docker cp "$IMG:/tmp/rootfs.tar.gz" "$OUT"
# Container builder TIDAK dihapus: rootfs hasil debootstrap di dalamnya dipakai
# ulang (build berikutnya melewati debootstrap dan hanya mengulang overlay +
# paket, jauh lebih cepat). Hentikan saja supaya tidak makan CPU.
# Untuk mulai dari nol: bash os/build.sh --fresh
docker exec "$IMG" rm -f /tmp/rootfs.tar.gz
docker stop "$IMG" >/dev/null 2>&1 || true

printf '\n  rootfs : %s (%s)\n' "$OUT" "$(du -h "$OUT" | cut -f1)"
printf '  isi    : %s file\n' "$(tar tzf "$OUT" | wc -l | tr -d ' ')"
printf '\nLangkah berikutnya:\n  make os-rootfsimg   # image logical system (/)\n  make vm             # uji QEMU (GPT Poco M3 + super LP)\n  make os-flash       # flash system + boot ke HP (userdata utuh)\n'
