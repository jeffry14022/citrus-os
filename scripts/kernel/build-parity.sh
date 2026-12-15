#!/usr/bin/env bash
# Bangun kernel dengan config yang DIMINIMALKAN bedanya dari kernel stok.
#
# Latar belakang (lihat docs/08-kernel-binfmt.md):
#   Kernel kustom kita mati sebelum userspace: logo POCO diam, tanpa adb,
#   initramfs debug tidak pernah jalan, dan pstore tidak pernah terisi.
#   Config stok punya empat simbol EFI yang semuanya `y`:
#     CONFIG_EFI, CONFIG_EFI_STUB, CONFIG_EFI_ARMSTUB,
#     CONFIG_EFI_ARMSTUB_DTB_LOADER   <- khusus menerima DTB via jalur EFI
#   Build kita sebelumnya mematikan EFI. Kalau ABL Xiaomi menyerahkan DTB
#   lewat jalur EFI, kernel tanpa EFI stub masuk tanpa DTB dan mati diam-diam.
#
# Skrip ini karena itu:
#   1. mulai dari config stok hasil tangkapan perangkat (build/kernel/device.config),
#   2. hanya mengubah yang benar-benar dibutuhkan Citrus OS (container),
#   3. TIDAK menyentuh EFI/EXFAT/netfilter (biar sama dengan stok),
#   4. memakai GCC 9.4 (aarch64-linux-gnu-gcc): backend berbeda dari clang
#      Ubuntu 10.0.0 yang dua kali gagal boot.
#
#   bash scripts/kernel/build-parity.sh
set -uo pipefail
source "$(dirname "$0")/../lib.sh"

BASE_CFG="${BASE_CFG:-$BUILD_DIR/kernel/device.config}"
CT="${CT:-kbuilder}"
OUT="${OUT:-$BUILD_DIR/kernel}"

[ -f "$BASE_CFG" ] || die "config stok tidak ada: $BASE_CFG"

step "Salin config stok ke container"
docker cp "$BASE_CFG" "$CT:/tmp/device.config" >/dev/null

step "Terapkan perubahan minimal + bangun (GCC 9.4)"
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
  --set-val LITTLE_CPU_MASK 0 --set-val BIG_CPU_MASK 0 \
  --set-str LOCALVERSION "-perf-g1a6087bc0325-dirty"
# LITTLE/BIG_CPU_MASK: simbol baru di tree ini, tanpa nilai default, jadi
# `olddefconfig` berhenti menanyakan. Nilai 0 berarti "tidak dibatasi" —
# kernel/cpu.c memakai cabang #else (cpu_lp_mask = cpu_possible_mask).
#
# Yang sengaja dimatikan karena cacat tree (bukan pilihan):
#   EXFAT_FS       : fs/exfat/xattr.c beda generasi dengan API VFS sendiri
#   XT_TARGET_DSCP/TCPMSS : Makefile menulis xt_DSCP.o, file aslinya xt_dscp.c
#   TOUCHSCREEN_FT8719 : menyertakan firmware sentuh Xiaomi yang tidak ada di
#                        repo publik; membangunnya dengan file kosong berisiko
#                        mengirim firmware palsu ke controller sentuh
#   EFI/EFI_STUB   : TIDAK dimatikan (dulu mati hanya karena llvm-strip)
MA="ARCH=arm64 CC=aarch64-linux-gnu-gcc CROSS_COMPILE=aarch64-linux-gnu- LD=aarch64-linux-gnu-ld AR=aarch64-linux-gnu-ar NM=aarch64-linux-gnu-nm OBJCOPY=aarch64-linux-gnu-objcopy OBJDUMP=aarch64-linux-gnu-objdump STRIP=aarch64-linux-gnu-strip"
make $MA olddefconfig </dev/null
make $MA -j$(nproc) Image
'
rc=$?
[ "$rc" -eq 0 ] || die "build gagal (rc=$rc), lihat build/kernel-build.log"

step "Ambil hasil"
mkdir -p "$OUT"
docker cp "$CT:/k/arch/arm64/boot/Image" "$OUT/Image" >/dev/null
docker cp "$CT:/k/System.map" "$OUT/System.map" >/dev/null
docker cp "$CT:/k/.config" "$OUT/parity.config" >/dev/null
docker cp "$CT:/k/vmlinux" "$OUT/vmlinux" >/dev/null

python3 - "$OUT/Image" <<'PY'
import struct, sys
d = open(sys.argv[1],'rb').read()
code0, code1 = struct.unpack('<2I', d[:8])
text_off, = struct.unpack('<Q', d[8:16])
print(f"  Image    : {len(d):,} byte")
print(f"  code0    : {code0:#010x} {'(EFI/MZ)' if code0==0x91005a4d else ''}")
print(f"  text_off : {text_off:#x}")
print(f"  magic    : {d[56:60]!r}")
PY
c_green "Selesai: $OUT/Image"
