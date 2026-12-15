#!/usr/bin/env bash
# Smoke test: jalankan rootfs di container arm64 dan pastikan sshd benar-benar listen.
# Ini meniru apa yang dilakukan Magisk di HP (chroot + mount + boot.sh), tanpa HP.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

need docker

TARBALL="$(ls -1t "$DIST_DIR"/ubuntu-*-arm64-rootfs.tar.gz 2>/dev/null | head -1 || true)"
[ -n "$TARBALL" ] || die "Rootfs belum dibuild. Jalankan: make rootfs"
c_dim "Menguji: $TARBALL"

step "Boot rootfs di container & tes SSH"
docker run --rm --privileged --platform linux/arm64 \
  -v "$REPO_ROOT:/work" \
  ubuntu:24.04 \
  bash /work/scripts/rootfs/smoke-test-in-container.sh

c_green "Rootfs bisa boot & melayani SSH."
