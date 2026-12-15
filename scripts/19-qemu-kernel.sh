#!/usr/bin/env bash
# Uji OFFLINE: apakah Image kernel benar-benar mengeksekusi kode?
#
# Menjalankan Image di QEMU (mesin `virt`, emulasi CPU Cortex-A53) dengan
# argumen yang sama untuk kernel stok dan kernel kita. Kalau kernel stok
# mencetak pesan boot dan kernel kita tidak, masalahnya ada di binary kernel
# (toolchain/patch), bukan di partisi/slot/DTB HP.
#
#   bash scripts/19-qemu-kernel.sh
set -uo pipefail
source "$(dirname "$0")/lib.sh"

QDIR="$BUILD_DIR/os/qemu"
SECS="${SECS:-40}"
mkdir -p "$QDIR"

[ -f "$QDIR/Image" ] || die "tidak ada $QDIR/Image"
[ -f "$QDIR/Image-stock" ] || die "tidak ada $QDIR/Image-stock"

# --platform linux/amd64 wajib: image debian:bookworm di mesin ini tersimpan
# sebagai varian arm64, dan menjalankan qemu di dalam emulasi arm64 membuat
# `apt-get install` butuh belasan menit. QEMU sendiri sudah mengemulasi CPU.
docker run --rm --platform linux/amd64 -v "$QDIR":/q debian:bookworm bash -c '
set -u
apt-get update -qq >/dev/null 2>&1
apt-get install -y -qq qemu-system-arm >/dev/null 2>&1 || { echo "gagal pasang qemu"; exit 1; }
echo "qemu: $(qemu-system-aarch64 --version | head -1)"
for k in Image-stock Image; do
  echo
  echo "########## $k ##########"
  timeout '"$SECS"' qemu-system-aarch64 \
    -M virt -cpu cortex-a53 -m 2048 -smp 4 -nographic \
    -no-reboot -kernel "/q/$k" \
    -append "console=ttyAMA0 earlycon keep_bootcon" 2>&1 | head -60
  echo "########## akhir $k (rc=$?) ##########"
done
'
