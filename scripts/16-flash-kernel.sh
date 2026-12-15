#!/usr/bin/env bash
# Tanam kernel kustom (Image) ke boot.img, verifikasi isinya, lalu flash.
#
# Pengemasan dilakukan DI HOST (scripts/kernel/repack-boot.py), jadi HP hanya
# dipakai untuk `fastboot flash boot` saja. Ini penting karena HP sering dalam
# kondisi hang (kerapatan: tidak ada adb) saat kita justru ingin mengujinya.
#
# Pemakaian:
#   bash scripts/16-flash-kernel.sh                 # pakai build/kernel/Image
#   bash scripts/16-flash-kernel.sh --no-flash      # bikin image saja
#   IMAGE=/path/Image bash scripts/16-flash-kernel.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"

IMAGE="${IMAGE:-$BUILD_DIR/kernel/Image}"
BASE_IMG="${BASE_IMG:-$BUILD_DIR/stock/magisk_patched-bootstrap.img}"
OUT_IMG="${OUT_IMG:-$BUILD_DIR/stock/magisk_kernel-custom.img}"
REPACK="$(dirname "$0")/kernel/repack-boot.py"

FLASH=1
for a in "$@"; do
  case "$a" in
    --no-flash) FLASH=0 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

[ -f "$IMAGE" ] || die "Image tidak ada: $IMAGE (jalankan: bash scripts/kernel/build-parity.sh)"
[ -f "$BASE_IMG" ] || die "boot.img dasar tidak ada: $BASE_IMG"

step "Cek kernel"
# Header ARM64 Image: magic "ARM\x64" (41 52 4d 64) di offset 0x38, bukan di
# awal file. Yang di awal adalah instruksi branch.
# Jangan pakai grep -q di ujung pipe: ia menutup pipe lebih awal, dd kena
# SIGPIPE, dan "set -o pipefail" menganggapnya gagal walau magic-nya benar.
magic=$(dd if="$IMAGE" bs=1 skip=56 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
[ "$magic" = "41524d64" ] || die "Bukan ARM64 Image (magic di offset 0x38 tidak ada)"
printf '  file   : %s\n  ukuran : %s\n' "$IMAGE" "$(du -h "$IMAGE" | cut -f1)"

step "Rakit boot.img di host"
python3 "$REPACK" --base "$BASE_IMG" --kernel "$IMAGE" --out "$OUT_IMG" | sed 's/^/  /'

step "Verifikasi hasil"
python3 - "$BASE_IMG" "$OUT_IMG" "$IMAGE" <<'PY'
import gzip, hashlib, importlib.util, struct, sys
base_p, out_p, img_p = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("rb", "scripts/kernel/repack-boot.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
base = m.BootImage(open(base_p, "rb").read())
out = m.BootImage(open(out_p, "rb").read())
raw = open(img_p, "rb").read()

k = out.kernel
if k[:2] == b"\x1f\x8b":
    k = gzip.decompress(k)
ok = True
def check(name, cond, extra=""):
    global ok
    print(f"  {name:<22}: {'OK' if cond else 'SALAH'} {extra}")
    ok = ok and cond

check("kernel == Image", hashlib.sha1(k).hexdigest() == hashlib.sha1(raw).hexdigest())
check("magic ARMd", k[56:60] == b"ARMd", f"{k[56:60]!r}")
check("ramdisk tak berubah", out.ramdisk == base.ramdisk)
check("dtb tak berubah", out.dtb == base.dtb)
check("second tak berubah", out.second == base.second)
check("vbmeta AVB utuh", out.vbmeta == base.vbmeta and len(out.vbmeta) > 0)
check("footer AVB utuh", out.footer == base.footer)
check("padding nol", out.tail_zeros and base.tail_zeros)
check("cmdline tak berubah", out.cmdline == base.cmdline)
check("ukuran partisi sama", len(out.raw) == len(base.raw))
code0, = struct.unpack("<I", k[:4])
print(f"  entry code0           : {code0:#010x}"
      f"{' (jalur EFI/MZ)' if code0 == 0x91005a4d else ' (jalur booti biasa)'}")
sys.exit(0 if ok else 1)
PY
c_green "kernel diganti; ramdisk, dtb, dan blok AVB tidak berubah."

SHA="$(shasum -a 256 "$OUT_IMG" | cut -d' ' -f1)"
printf 'sha256=%s\nbase=%s\nkernel=%s\n' \
  "$SHA" "$(basename "$BASE_IMG")" "$(shasum -a 1 "$IMAGE" | cut -d' ' -f1)" > "$OUT_IMG.verified"
c_green "Image: $OUT_IMG ($(du -h "$OUT_IMG" | cut -f1))"

if [ "$FLASH" -eq 0 ]; then
  step "Selesai (tanpa flash)"
  c_dim "Flash manual: bash scripts/13-flash-boot.sh $OUT_IMG"
  exit 0
fi

step "Menuju fastboot"
if adb shell true >/dev/null 2>&1; then
  adb reboot bootloader >/dev/null 2>&1 || true
fi
if ! fastboot devices 2>/dev/null | grep -q fastboot; then
  printf '  HP belum di fastboot. Tahan Volume Bawah + Power ±12 detik.\n'
  for _ in $(seq 1 150); do
    fastboot devices 2>/dev/null | grep -q fastboot && break
    sleep 2
  done
fi
fastboot devices 2>/dev/null | grep -q fastboot || die "HP tidak masuk fastboot"

step "Flash boot"
fastboot flash boot "$OUT_IMG" 2>&1 | tail -3
fastboot reboot >/dev/null 2>&1 || true

step "Tunggu Android hidup (maks 150 detik)"
if adb wait-for-device 2>/dev/null; then
  for _ in $(seq 1 50); do
    [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 3
  done
  if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then
    c_green "Android hidup dengan kernel baru."
    step "Cek konfigurasi di perangkat"
    dev_su 'uname -r; zcat /proc/config.gz | grep -E "^CONFIG_(BINFMT_MISC|USER_NS|PID_NS|IPC_NS|SYSVIPC|CGROUP_PIDS|CGROUP_DEVICE)="' | tr -d '\r'
    dev_su 'ls /proc/sys/fs/binfmt_misc/ 2>/dev/null' | tr -d '\r'
    exit 0
  fi
fi

c_red "Tidak sampai Android. Pemulihan: bash scripts/17-test-kernel.sh --recover"
