#!/usr/bin/env bash
# Build kernel Poco M3 (bengal 4.19.157) dengan clang-10, hasil: build/kernel/Image
#
#   bash scripts/15-build-kernel.sh
#   KSRC=/path/ke/kernel bash scripts/15-build-kernel.sh   # sumber lain
#
# Konfigurasi diambil dari /proc/config.gz HP ini (kernel/device.config di kit),
# lalu BINFMT_MISC / USER_NS / PID_NS / IPC_NS / SYSVIPC / CGROUP_PIDS dinyalakan
# dan MODULE_SIG dimatikan supaya modul vendor tetap bisa dimuat.
#
# GCC 9 gagal di tahap vDSO ("ld: bad -plugin-opt option"), jadi dipakai clang-10
# di dalam image Docker citrus-kernel-builder (lihat Dockerfile.builder).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

KSRC="${KSRC:-$HOME/Developer/kernel/bengal}"
CFG="${CFG:-$(cd "$(dirname "$0")" && pwd)/kernel/device.config}"
OUT="${OUT:-$HOME/Developer/kernel/out-bengal}"
IMAGE_OUT="$BUILD_DIR/kernel/Image"
JOBS="${JOBS:-4}"
IMAGE="citrus-kernel-builder"

[ -d "$KSRC/arch/arm64" ] || die "Sumber kernel tidak ada: $KSRC"
[ -f "$CFG" ] || die "device.config tidak ada: $CFG"
need docker
docker image inspect "$IMAGE" >/dev/null 2>&1 || \
  die "Image $IMAGE belum ada. Buat dengan: docker build -t $IMAGE -f $(cd "$(dirname "$0")" && pwd)/kernel/Dockerfile.builder $(cd "$(dirname "$0")" && pwd)/kernel"

mkdir -p "$OUT" "$BUILD_DIR/kernel"
[ -f "$OUT/.config" ] || cp "$CFG" "$OUT/.config"

# Patch source (tiga cacat di tree vendor Xiaomi, lihat docs/08):
#  1. guard deinit audio salah logika ("!LIME || !CITRUS" -> "LIME || CITRUS")
#  2. cam_req_mgr/Makefile lupa -I ke direktori sendiri, padahal
#     cam_utils/cam_trace.h meng-include "cam_req_mgr_core.h"
#  3. EFI stub butuh llvm-strip baru -> EFI dimatikan lewat config
sed -i.bak 's/#if !defined(CONFIG_MACH_XIAOMI_LIME) || !defined(CONFIG_MACH_POCO_CITRUS)/#if defined(CONFIG_MACH_XIAOMI_LIME) || defined(CONFIG_MACH_POCO_CITRUS)/' \
  "$KSRC/techpack/audio/asoc/codecs/wcd-mbhc-v2.c" 2>/dev/null || true

CAM_MK="$KSRC/techpack/camera/drivers/cam_req_mgr/Makefile"
grep -q 'drivers/cam_req_mgr$' "$CAM_MK" 2>/dev/null || \
  sed -i.bak 's|^ccflags-y += -I$(srctree)/techpack/camera/drivers/cam_utils$|&\nccflags-y += -I$(srctree)/techpack/camera/drivers/cam_req_mgr|' "$CAM_MK" 2>/dev/null || true

step "Kompilasi kernel (clang-10)"
docker run --rm -v "$KSRC":/kernel -v "$OUT":/out -w /kernel "$IMAGE" bash -c "
set -e
export PATH=/usr/lib/llvm-10/bin:\$PATH
scripts/config --file /out/.config \
  -e BINFMT_MISC -e USER_NS -e PID_NS -e IPC_NS -e SYSVIPC -e STUNE_ASSIST \
  -e CGROUP_PIDS -e CGROUP_DEVICE -e CGROUP_FREEZER -e MEMCG \
  -d EXFAT_FS -d EFI -d EFI_STUB -d NETFILTER_XT_TARGET_DSCP \
  --set-val LITTLE_CPU_MASK 0 --set-val BIG_CPU_MASK 0 \
  -d MODULE_SIG -d MODULE_SIG_FORCE -d MODULE_SIG_ALL \
  -d LOCALVERSION_AUTO -d LTO_CLANG \
  --set-str LOCALVERSION '-perf-g1a6087bc0325-dirty'
make_args='O=/out ARCH=arm64 CC=clang-10 CLANG_TRIPLE=aarch64-linux-gnu-
  CROSS_COMPILE=aarch64-linux-gnu- LD=ld.lld-10 AR=llvm-ar-10 NM=llvm-nm-10
  OBJCOPY=llvm-objcopy-10 OBJDUMP=llvm-objdump-10 STRIP=llvm-strip-10'
make \$make_args olddefconfig >/dev/null
grep -E '^CONFIG_(BINFMT_MISC|USER_NS|PID_NS|IPC_NS|SYSVIPC|CGROUP_PIDS|MEMCG|MODULE_SIG|LOCALVERSION)=' /out/.config
make \$make_args -j$JOBS Image
" 2>&1 | tail -30

[ -f "$OUT/arch/arm64/boot/Image" ] || die "Image tidak terbentuk, lihat log di atas"
cp "$OUT/arch/arm64/boot/Image" "$IMAGE_OUT"

step "Hasil"
printf '  image   : %s\n  ukuran  : %s\n  release : %s\n' \
  "$IMAGE_OUT" "$(du -h "$IMAGE_OUT" | cut -f1)" "$(cat "$OUT/include/config/kernel.release" 2>/dev/null || echo '?')"
echo
echo "Flash dengan: bash scripts/16-flash-kernel.sh"
