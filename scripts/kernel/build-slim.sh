#!/usr/bin/env bash
# Bangun kernel versi "ramping" untuk server headless.
#
# Dua alasan:
#
#  1. UJI HIPOTESIS UKURAN. Kernel stok (34.730.496 byte) bisa boot, kernel kita
#     (36.338.176 byte) tidak. Kalau ABL punya batas ruang untuk kernel, versi
#     yang lebih kecil seharusnya boot. Ini memisahkan "ukurannya terlalu besar"
#     dari "isi kernelnya salah".
#  2. Server headless tidak butuh display, kamera, audio, maupun touchscreen.
#     Mematikannya juga membuat kernel lebih kecil dan lebih sedikit yang bisa
#     gagal saat boot.
#
# Yang dimatikan HANYA subsistem yang tidak dipakai server:
#   DRM/FB/BACKLIGHT  -> tampilan (layar tetap di splash bootloader, tidak apa-apa)
#   INPUT_TOUCHSCREEN -> sentuh
# Yang TIDAK disentuh: USB, UFS/MMC, jaringan, Wi-Fi, filesystem, EFI.
#
# Catatan penting (v1 gagal build): MEDIA_SUPPORT/VIDEO_DEV dan SND TIDAK boleh
# dimatikan. `techpack/camera/config/bengalcamera.conf` meng-`export
# CONFIG_SPECTRA_CAMERA=y` setiap kali CONFIG_ARCH_BENGAL=y, jadi kode kamera
# Qualcomm tetap ikut dibangun walau .config bilang tidak. Tanpa MEDIA_SUPPORT
# ia gagal compile (`media_device_init` hilang, `struct video_device` tanpa
# `entity`). Audio techpack punya pola yang sama. Untuk server, mematikan
# tampilan sudah cukup; kamera/audio dibiarkan (tidak diinisialisasi karena
# tidak ada perangkat keras yang memakainya).
#
#   bash scripts/kernel/build-slim.sh
set -uo pipefail
source "$(dirname "$0")/../lib.sh"

BASE_CFG="${BASE_CFG:-$BUILD_DIR/kernel/device.config}"
CT="${CT:-kbuilder}"
OUT="${OUT:-$BUILD_DIR/kernel-slim}"

[ -f "$BASE_CFG" ] || die "config stok tidak ada: $BASE_CFG"

step "Salin config stok ke container"
docker cp "$BASE_CFG" "$CT:/tmp/device.config" >/dev/null

step "Terapkan perubahan minimal + matikan subsistem tak terpakai, lalu bangun"
docker exec "$CT" bash -c '
set -e
cd /k
cp /tmp/device.config .config
scripts/config --file .config \
  -e BINFMT_MISC \
  -e USER_NS -e PID_NS -e IPC_NS \
  -e SYSVIPC \
  -e CGROUP_PIDS -e CGROUP_DEVICE \
  -e STUNE_ASSIST \
  -d MODULE_SIG_FORCE -d MODULE_SIG_ALL \
  -d LOCALVERSION_AUTO \
  -d EXFAT_FS \
  -d NETFILTER_XT_TARGET_DSCP -d NETFILTER_XT_TARGET_TCPMSS \
  -d TOUCHSCREEN_FT8719 \
  -d INPUT_TOUCHSCREEN \
  -d DRM -d FB -d BACKLIGHT_CLASS_DEVICE \
  --set-val LITTLE_CPU_MASK 0 --set-val BIG_CPU_MASK 0 \
  --set-str LOCALVERSION "-perf-g1a6087bc0325-dirty"
MA="ARCH=arm64 CC=aarch64-linux-gnu-gcc CROSS_COMPILE=aarch64-linux-gnu- LD=aarch64-linux-gnu-ld AR=aarch64-linux-gnu-ar NM=aarch64-linux-gnu-nm OBJCOPY=aarch64-linux-gnu-objcopy OBJDUMP=aarch64-linux-gnu-objdump STRIP=aarch64-linux-gnu-strip"
make $MA olddefconfig </dev/null
make $MA -j$(nproc) Image
'
rc=$?
[ "$rc" -eq 0 ] || die "build gagal (rc=$rc)"

step "Ambil hasil"
mkdir -p "$OUT"
docker cp "$CT:/k/arch/arm64/boot/Image" "$OUT/Image" >/dev/null
docker cp "$CT:/k/System.map" "$OUT/System.map" >/dev/null
docker cp "$CT:/k/.config" "$OUT/slim.config" >/dev/null
docker cp "$CT:/k/vmlinux" "$OUT/vmlinux" >/dev/null

python3 - "$OUT/Image" "$BUILD_DIR/kernel/Image" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
try:
    ref = len(open(sys.argv[2], 'rb').read())
except OSError:
    ref = 0
code0, = struct.unpack('<I', d[:4])
isz, = struct.unpack('<Q', d[24:32])
print(f"  Image    : {len(d):,} byte")
print(f"  image_size: {isz:#x} ({isz:,})")
print(f"  code0    : {code0:#010x} {'(EFI/MZ)' if code0 == 0x91005a4d else ''}")
print(f"  magic    : {d[56:60]!r}")
if ref:
    print(f"  vs parity: {len(d) - ref:+,} byte (parity {ref:,})")
    print(f"  lebih kecil dari kernel stok (34.730.496 byte)? {len(d) < 34730496}")
PY
c_green "Selesai: $OUT/Image"
