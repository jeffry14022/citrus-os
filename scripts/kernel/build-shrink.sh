#!/usr/bin/env bash
# Bangun kernel "server" yang JAUH lebih kecil dari kernel stok.
#
# Kenapa: kernel kita (36.338.176 byte) membuat HP diam di logo POCO tanpa
# restart, sedangkan kernel stok (34.730.496) dan chisa (29.559.296) setidaknya
# sampai memunculkan perilaku lain. Diam total itu ciri ABL gagal memuat /
# meng-decompress kernel, bukan kernel yang macet (kernel yang macet akan
# direset watchdog). Jadi ukuran adalah tersangka utama.
#
# Yang dimatikan (server headless tidak memakainya sama sekali):
#   techpack/display  (DRM/SDE/DSI)   -> tampilan
#   techpack/camera   (Spectra)       -> kamera
#   techpack/audio    (ASoC/QDSP)     -> audio
#   KALLSYMS_ALL                      -> simbol debug (hemat ~1 MB)
#
# Catatan: tiga techpack itu TIDAK bisa dimatikan lewat .config saja, karena
# `CONFIG_ARCH_BENGAL=y` membuat Makefile-nya meng-include file config yang
# meng-`export CONFIG_SPECTRA_CAMERA=y` / `CONFIG_DRM_MSM=y` (dan kawan-kawan)
# sebelum Kconfig sempat menolak. Karena itu file config techpack-nya di-comment
# dulu (backup di /k/.conf-bak).
#
#   bash scripts/kernel/build-shrink.sh
set -uo pipefail
source "$(dirname "$0")/../lib.sh"

BASE_CFG="${BASE_CFG:-$BUILD_DIR/kernel/device.config}"
CT="${CT:-kbuilder}"
OUT="${OUT:-$BUILD_DIR/kernel-shrink}"

[ -f "$BASE_CFG" ] || die "config stok tidak ada: $BASE_CFG"
docker cp "$BASE_CFG" "$CT:/tmp/device.config" >/dev/null

step "Matikan techpack display/camera/audio di dalam tree (sekali saja)"
docker exec "$CT" bash -c '
set -e
cd /k
mkdir -p .conf-bak
for f in techpack/display/config/bengaldisp.conf \
         techpack/camera/config/bengalcamera.conf \
         techpack/audio/config/bengalauto.conf; do
  [ -f "$f" ] || { echo "  (tidak ada: $f)"; continue; }
  [ -f ".conf-bak/$(basename "$f")" ] || cp "$f" ".conf-bak/$(basename "$f")"
  # comment semua baris yang mengaktifkan simbol
  sed -i -E "s/^(export )?CONFIG_/# \\1CONFIG_/" "$f"
  echo "  dimatikan: $f"
done
'

step "Terapkan config server + bangun (GCC 9.4)"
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
  -d TOUCHSCREEN_FT8719 -d INPUT_TOUCHSCREEN \
  -d DRM -d FB -d BACKLIGHT_CLASS_DEVICE \
  -d SND -d SOUND -d SND_SOC \
  -d MEDIA_SUPPORT -d MEDIA_CONTROLLER -d VIDEO_DEV \
  -d KALLSYMS_ALL \
  --set-val LITTLE_CPU_MASK 0 --set-val BIG_CPU_MASK 0 \
  --set-str LOCALVERSION "-perf-g1a6087bc0325-dirty"
MA="ARCH=arm64 CC=aarch64-linux-gnu-gcc CROSS_COMPILE=aarch64-linux-gnu- LD=aarch64-linux-gnu-ld AR=aarch64-linux-gnu-ar NM=aarch64-linux-gnu-nm OBJCOPY=aarch64-linux-gnu-objcopy OBJDUMP=aarch64-linux-gnu-objdump STRIP=aarch64-linux-gnu-strip"
make $MA olddefconfig </dev/null
make $MA -j$(nproc) Image
'
rc=$?
[ "$rc" -eq 0 ] || die "build gagal (rc=$rc) — lihat build/kernel-build-shrink.log"

step "Ambil hasil"
mkdir -p "$OUT"
docker cp "$CT:/k/arch/arm64/boot/Image" "$OUT/Image" >/dev/null
docker cp "$CT:/k/System.map" "$OUT/System.map" >/dev/null
docker cp "$CT:/k/.config" "$OUT/shrink.config" >/dev/null

python3 - "$OUT/Image" "build/kernel/Image" <<'PY'
import gzip, struct, sys
d = open(sys.argv[1], 'rb').read()
isz, = struct.unpack('<Q', d[16:24])
gz = len(gzip.compress(d, 9, mtime=0))
ref = len(open(sys.argv[2], 'rb').read()) if len(sys.argv) > 2 else 0
print(f"  Image      : {len(d):,} byte  (image_size {isz:#x})")
print(f"  gzip       : {gz:,} byte")
print(f"  stok       : 34,730,496 byte | kernel lama kita: {ref:,}")
print(f"  < stok?    : {len(d) < 34730496}   < chisa (29.559.296)? {len(d) < 29559296}")
PY
c_green "Selesai: $OUT/Image"
