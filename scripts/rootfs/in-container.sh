#!/usr/bin/env bash
# Dijalankan DI DALAM container arm64 (bukan di Mac, bukan di HP).
# Menyiapkan rootfs di filesystem container sendiri (/tmp/rootfs) agar setuid &
# kepemilikan file benar; baru tarball akhirnya ditulis ke /work/build/dist.
set -euo pipefail

: "${UBUNTU_BASE_FILE:?}"
: "${ADMIN_USER:?}"
: "${ADMIN_PASSWORD:?}"
: "${SERVER_HOST:?}"
: "${TZ_NAME:?}"
: "${UBUNTU_VERSION:?}"

ROOT=/tmp/rootfs
TARBALL="/work/build/cache/${UBUNTU_BASE_FILE}"
OUT="/work/build/dist/ubuntu-${UBUNTU_VERSION}-arm64-rootfs.tar.gz"

cleanup() {
  set +e
  for m in dev/pts dev proc sys; do
    mountpoint -q "$ROOT/$m" && umount -l "$ROOT/$m"
  done
}
trap cleanup EXIT

echo "==> Ekstrak base image"
rm -rf "$ROOT"
mkdir -p "$ROOT"
tar -xzf "$TARBALL" -C "$ROOT"

echo "==> Siapkan mount untuk chroot"
mkdir -p "$ROOT/proc" "$ROOT/sys" "$ROOT/dev" "$ROOT/dev/pts" "$ROOT/run"
mount -t proc proc "$ROOT/proc"
mount -t sysfs sysfs "$ROOT/sys"
mount --bind /dev "$ROOT/dev"
mount -t devpts devpts "$ROOT/dev/pts"

cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"
# Jangan biarkan apt memulai daemon saat install (tidak ada init di chroot).
printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"
chmod 0755 "$ROOT/usr/sbin/policy-rc.d"

echo "==> Masuk chroot & pasang paket"
# Payload harus disalin ke dalam rootfs: setelah chroot, /work (mount macOS) tidak terlihat.
cp -a /work/scripts/rootfs/payload "$ROOT/tmp/payload"
cp /work/scripts/rootfs/setup-chroot.sh "$ROOT/tmp/setup-chroot.sh"
chmod 0755 "$ROOT/tmp/setup-chroot.sh"
chroot "$ROOT" /usr/bin/env -i \
  HOME=/root \
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  DEBIAN_FRONTEND=noninteractive \
  ADMIN_USER="$ADMIN_USER" \
  ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  SERVER_HOST="$SERVER_HOST" \
  TZ_NAME="$TZ_NAME" \
  UBUNTU_VERSION="$UBUNTU_VERSION" \
  /bin/bash /tmp/setup-chroot.sh

echo "==> Bersihkan"
rm -f "$ROOT/tmp/setup-chroot.sh" "$ROOT/usr/sbin/policy-rc.d"
rm -rf "$ROOT/var/lib/apt/lists"/* "$ROOT/var/cache/apt"/* "$ROOT/tmp"/* "$ROOT/var/tmp"/*
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"

cleanup
trap - EXIT

echo "==> Tulis tarball"
mkdir -p /work/build/dist
tar -C "$ROOT" --numeric-owner -czf "$OUT.tmp" .
mv "$OUT.tmp" "$OUT"
sha256sum "$OUT" | tee "$OUT.sha256"
du -h "$OUT"
