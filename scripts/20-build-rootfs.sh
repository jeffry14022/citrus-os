#!/usr/bin/env bash
# Build rootfs Ubuntu arm64 untuk Poco M3.
# Rootfs dibangun di dalam container arm64 (emulasi Docker Desktop),
# jadi paket yang terpasang benar-benar arm64 dan bisa langsung di-chroot di HP.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

need docker
mkdir -p "$CACHE_DIR" "$DIST_DIR"

INDEX="https://cdimage.ubuntu.com/ubuntu-base/releases/${UBUNTU_VERSION}/release/"

step "Cari rilis Ubuntu Base ${UBUNTU_VERSION} arm64"
BASE_FILE="${UBUNTU_BASE_FILE:-}"
if [ -z "$BASE_FILE" ]; then
  BASE_FILE="$(curl -fsSL "$INDEX" \
    | grep -oE "ubuntu-base-[0-9.]+-base-arm64\.tar\.gz" \
    | sort -u | sort -V | tail -1)"
fi
[ -n "$BASE_FILE" ] || die "Tidak menemukan base image arm64 di $INDEX"
c_dim "Base image: $BASE_FILE"

TARBALL="$CACHE_DIR/$BASE_FILE"
if [ ! -f "$TARBALL" ]; then
  step "Unduh base image (~30 MB)"
  curl -fL --retry 3 --progress-bar -o "$TARBALL.part" "$INDEX$BASE_FILE"
  mv "$TARBALL.part" "$TARBALL"
else
  c_dim "Sudah ada di cache: $TARBALL"
fi

step "Verifikasi checksum"
if curl -fsSL -o "$CACHE_DIR/SHA256SUMS" "$INDEX/SHA256SUMS"; then
  ( cd "$CACHE_DIR" && grep " \*\?$BASE_FILE\$" SHA256SUMS | shasum -a 256 -c - ) \
    || die "Checksum tidak cocok. Hapus $TARBALL lalu ulangi."
  c_green "Checksum OK."
else
  c_red "Tidak bisa mengambil SHA256SUMS, lanjut tanpa verifikasi."
fi

# Password admin dibuat acak sekali, disimpan lokal (0600), dipakai ulang saat rebuild.
CRED_FILE="$BUILD_DIR/admin-credentials.txt"
if [ -f "$CRED_FILE" ]; then
  ADMIN_PASSWORD="$(awk -F= '/^password=/{print $2}' "$CRED_FILE")"
else
  # openssl menghasilkan string pendek, jadi tidak ada pipe yang ditutup lebih awal
  # (hindari SIGPIPE + pipefail).
  ADMIN_PASSWORD="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-20)"
fi
umask 077
printf 'user=%s\npassword=%s\nhost=%s\n' "$ADMIN_USER" "$ADMIN_PASSWORD" "$SERVER_HOST" > "$CRED_FILE"

step "Build rootfs di container arm64 (10-20 menit pertama kali)"
docker run --rm --privileged --platform linux/arm64 \
  -v "$REPO_ROOT:/work" \
  -e UBUNTU_BASE_FILE="$BASE_FILE" \
  -e ADMIN_USER="$ADMIN_USER" \
  -e ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  -e SERVER_HOST="$SERVER_HOST" \
  -e TZ_NAME="$TZ_NAME" \
  -e UBUNTU_VERSION="$UBUNTU_VERSION" \
  ubuntu:24.04 \
  bash /work/scripts/rootfs/in-container.sh

OUT="$(ls -1t "$DIST_DIR"/ubuntu-*-arm64-rootfs.tar.gz 2>/dev/null | head -1 || true)"
[ -n "$OUT" ] || die "Build selesai tapi tarball tidak ditemukan di $DIST_DIR"

step "Selesai"
printf '  rootfs  : %s (%s)\n' "$OUT" "$(du -h "$OUT" | cut -f1)"
printf '  user    : %s\n' "$ADMIN_USER"
printf '  password: %s\n' "$ADMIN_PASSWORD"
c_dim "Kredensial tersimpan di $CRED_FILE (mode 0600)."
c_dim "Langkah berikutnya: make deploy"
