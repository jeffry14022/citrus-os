#!/usr/bin/env bash
# Uji LAPISAN OS di QEMU — tanpa menyentuh HP sama sekali.
#
# Kenapa ada: setiap kali Citrus OS gagal boot, satu-satunya cara tahu
# penyebabnya adalah flash HP, lihat layar, lalu pulihkan Android. Itu lambat
# dan buta. Tes ini meniru HP sedekat mungkin:
#
#   * GPT dengan partisi BERNAMA userdata / cache / persist
#     -> init kita mencari partisi lewat `PARTNAME=` di sysfs, sama seperti di HP
#   * image rootfs yang sama (build/os/userdata-citrus.img, /citrus/rootfs)
#   * initramfs yang sama (os/initramfs/init + busybox statis)
#   * PID 1 s6 + service sshd/chargeguard yang sama
#
# Bedanya hanya kernel: QEMU `virt` tidak bisa menjalankan kernel Qualcomm
# (kernel stok pun diam di virt), jadi dipakai kernel arm64 generik Debian.
# Artinya tes ini memverifikasi SEMUA lapisan OS, bukan binary kernel kita —
# kernel tetap diuji di HP.
#
# CATATAN PENTING: semua berkas besar disimpan di VOLUME Docker, bukan di folder
# build/. Bind-mount macOS (virtiofs) membuat berkas hasil salinan di host
# terlihat lebih pendek di dalam container (pernah terjadi: image 1,9 GB terbaca
# 64 MB sehingga dd gagal "No space left on device").
#
#   bash scripts/28-vm-os.sh              # boot + uji + mati sendiri
#   bash scripts/28-vm-os.sh --rebuild    # rakit ulang disk VM
#   bash scripts/28-vm-os.sh --disk-only  # hanya rakit disk, tidak boot
#   WAIT=900 bash scripts/28-vm-os.sh     # batas waktu boot (detik)
set -uo pipefail
source "$(dirname "$0")/lib.sh"

VM="$BUILD_DIR/vm"
KERNEL="${KERNEL:-$VM/vmlinuz}"
USERDATA="${USERDATA:-$BUILD_DIR/os/userdata-citrus.img}"
IR_SRC="$BUILD_DIR/os/initramfs/initramfs.cpio"
VOL="${VOL:-citrus-vm}"
LOG="$VM/serial.log"
QIMG="${QIMG:-citrus-qemu}"
WAIT="${WAIT:-600}"

REBUILD=0
DISK_ONLY=0
for a in "$@"; do
  case "$a" in
    --rebuild) REBUILD=1 ;;
    --disk-only) DISK_ONLY=1 ;;
    *) die "Argumen tidak dikenal: $a" ;;
  esac
done

mkdir -p "$VM"
need docker
[ -f "$KERNEL" ] || die "kernel VM belum ada: $KERNEL (lihat docs/10-vm-uji.md)"
[ -f "$USERDATA" ] || die "image rootfs belum ada: $USERDATA (jalankan: make os-image)"
[ -f "$IR_SRC" ] || die "initramfs lama belum ada: $IR_SRC (jalankan: make os-image)"

docker volume create "$VOL" >/dev/null || die "gagal membuat volume $VOL"

# --- 1. initramfs: pakai init TERBARU dari repo --------------------------------
# busybox diambil dari initramfs hasil build (tidak perlu Docker lagi), lalu
# init ditimpa versi di repo, lalu diarsipkan ulang sebagai cpio newc.
step "Rakit initramfs dari os/initramfs/init"
rm -rf "$VM/ir"
mkdir -p "$VM/ir"
( cd "$VM/ir" && cpio -id --quiet < "$IR_SRC" ) || die "gagal membuka initramfs lama"
[ -x "$VM/ir/bin/busybox" ] || die "busybox tidak ada di initramfs lama"
cp "$(dirname "$0")/../os/initramfs/init" "$VM/ir/init"
chmod +x "$VM/ir/init"
( cd "$VM/ir" && find . -print | cpio -o --format newc --quiet ) > "$VM/initramfs.cpio" \
  || die "gagal membuat initramfs.cpio"
printf '  initramfs: %s\n' "$(du -h "$VM/initramfs.cpio" | cut -f1)"

# --- 2. salin kernel + initramfs ke volume ------------------------------------
step "Sinkronkan kernel + initramfs ke volume $VOL"
tar cf - -C "$VM" initramfs.cpio vmlinuz \
  | docker run --rm -i -v "$VOL":/vm debian:bookworm bash -c \
      'cd /vm && tar xf -' || die "gagal menyalin ke volume"

# --- 3. disk VM: GPT bernama seperti partisi HP -------------------------------
WANT_SHA="$(shasum -a 256 "$USERDATA" | cut -d' ' -f1)"
ADA_SHA="$(docker run --rm -v "$VOL":/vm debian:bookworm cat /vm/userdata.sha 2>/dev/null || true)"
if [ "$REBUILD" -eq 1 ] || [ "$WANT_SHA" != "$ADA_SHA" ]; then
  step "Rakit disk VM (GPT: userdata + cache + persist) + service uji"
  # Image rootfs masuk lewat stdin (tar), bukan bind-mount: bind-mount macOS
  # bisa menampilkan berkas lebih pendek daripada aslinya.
  tar cf - -C "$(dirname "$USERDATA")" "$(basename "$USERDATA")" \
           -C "$(cd "$(dirname "$0")/../os" && pwd)" vm \
    | docker run --rm -i --privileged -v "$VOL":/vm debian:bookworm bash -c '
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq gdisk e2fsprogs util-linux >/dev/null
# Loop device itu objek kernel bersama antar-container. Container yang mati
# meninggalkan /dev/loopN terpasang ke berkas yang sudah terhapus; kalau dipakai
# ulang, setiap tulisan gagal "No space left on device". Bersihkan dulu.
losetup -D 2>/dev/null || true
mkdir -p /work && cd /work && tar xf -
IMG="$(basename "$(ls -S *.img | head -1)")"
echo "  sumber : $IMG ($(stat -c%s "$IMG") byte)"
SECT=$(( $(stat -c%s "$IMG") / 512 ))
rm -f disk.img
START1=2048
END1=$(( START1 + SECT - 1 ))
START2=$(( END1 + 1 )); END2=$(( START2 + 262144 - 1 ))   # cache 128 MiB
START3=$(( END2 + 1 )); END3=$(( START3 + 65536 - 1 ))    # persist 32 MiB
truncate -s $(( (END3 + 2048) * 512 )) disk.img
sgdisk --clear \
  -n 1:$START1:$END1 -c 1:userdata -t 1:8300 \
  -n 2:$START2:$END2 -c 2:cache    -t 2:8300 \
  -n 3:$START3:$END3 -c 3:persist  -t 3:8300 disk.img >/dev/null
LOOP=$(losetup -Pf --show disk.img)
# Container tidak menjalankan udev, jadi node /dev/loopXpN tidak muncul sendiri
# (dan node sisa container lama bisa menunjuk berkas yang sudah dihapus ->
# tulisan gagal "No space left on device"). Buat ulang dari sysfs.
BASE=$(basename "$LOOP")
for n in 1 2 3; do
  D="$BASE"p$n
  MM=$(cat "/sys/class/block/$D/dev")
  rm -f "/dev/$D"
  mknod "/dev/$D" b "${MM%%:*}" "${MM##*:}"
done
echo "  loop   : $LOOP (p1 $(cat /sys/class/block/${BASE}p1/size) sektor)"
dd if="$IMG" of=${LOOP}p1 bs=4M conv=notrunc status=none
mkfs.ext4 -q -F -L cache   ${LOOP}p2
mkfs.ext4 -q -F -L persist ${LOOP}p3
mkdir -p /mnt/u
mount ${LOOP}p1 /mnt/u
R=/mnt/u/citrus/rootfs
[ -x "$R/sbin/init" ] || { echo "rootfs tidak ada di image"; exit 1; }
for s in vmtest vmnet; do
  mkdir -p "$R/etc/s6/services/$s"
  cp "/work/vm/$s/run" "$R/etc/s6/services/$s/run"
  chmod +x "$R/etc/s6/services/$s/run"
done
# Lewati resize2fs/e2fsck first-boot: partisi = ukuran fs, dan kita mau boot cepat.
mkdir -p "$R/var/lib/citrus"
touch "$R/var/lib/citrus/resized"
umount /mnt/u
losetup -d "$LOOP"
mv disk.img /vm/disk.img
sha256sum "$IMG" | cut -d" " -f1 > /vm/userdata.sha
echo "  disk   : $(du -h /vm/disk.img | cut -f1)"
'
  [ "${PIPESTATUS[0]:-0}" -eq 0 ] || die "perakitan disk VM gagal"
  c_green "Disk VM siap"
else
  step "Disk VM sudah sesuai image rootfs (pakai --rebuild untuk memaksa)"
fi

[ "$DISK_ONLY" -eq 1 ] && exit 0

# --- 4. image QEMU (sekali saja, lalu dipakai ulang) --------------------------
# Dibangun lewat container + commit, bukan `docker build`: buildkit di mesin ini
# sempat menggantung tanpa keluaran. Cara ini juga memperlihatkan progres.
if ! docker image inspect "$QIMG" >/dev/null 2>&1; then
  step "Siapkan image Docker $QIMG (qemu-system-arm, sekali)"
  CID=$(docker run -d --name citrus-qemu-build debian:bookworm sleep infinity) \
    || die "gagal membuat container build"
  docker exec citrus-qemu-build bash -c '
    apt-get update -qq &&
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq qemu-system-arm >/dev/null &&
    rm -rf /var/lib/apt/lists/*
  ' || { docker rm -f citrus-qemu-build >/dev/null; die "gagal memasang qemu"; }
  docker commit citrus-qemu-build "$QIMG" >/dev/null
  docker rm -f citrus-qemu-build >/dev/null
  c_green "Image $QIMG siap"
fi

# --- 5. boot ----------------------------------------------------------------
step "Boot QEMU (virt, Cortex-A53, 2 GB, 4 core) — maks ${WAIT}s"
: > "$LOG"
docker run --rm --platform linux/amd64 -p 2222:2222 -v "$VOL":/vm "$QIMG" \
  timeout "$WAIT" qemu-system-aarch64 \
    -M virt -cpu cortex-a53 -m 2048 -smp 4 -nographic -no-reboot \
    -kernel /vm/vmlinuz -initrd /vm/initramfs.cpio \
    -append "console=ttyAMA0 rdinit=/init loglevel=7" \
    -drive file=/vm/disk.img,format=raw,if=virtio,cache=writeback \
    -netdev user,id=n0,hostfwd=tcp:0.0.0.0:2222-:22 \
    -device virtio-net-pci,netdev=n0 \
    2>&1 | tee "$LOG" | grep -E "CITRUS|citrus:|Run /init|s6-|sshd|podman|docker|ERROR|GAGAL|Kernel panic|switch_root|uname|hostname|pid1|rootfs|services|net |cgroup" || true

# --- 6. kesimpulan ----------------------------------------------------------
step "Kesimpulan"
python3 - "$LOG" <<'PY'
import sys
d = open(sys.argv[1], errors="replace").read()
cek = [
    ("initramfs dijalankan", "Run /init as init process"),
    ("init menemukan userdata", "citrus: userdata="),
    ("switch_root berjalan", "switch_root ke Citrus OS"),
    ("PID 1 = s6", "pid1    : s6-svscan"),
    ("rootfs ter-mount", "rootfs  : /dev/vd"),
    ("sshd listen", "sshd    : LISTEN"),
    ("shim docker jalan", "CITRUS-DOCKER-SHIM-OK"),
    ("container podman jalan", "CITRUS-CONTAINER-OK"),
    ("VM selesai", "CITRUS-VM-SELESAI"),
]
gagal = 0
for nama, pola in cek:
    ok = pola in d
    if not ok:
        gagal += 1
    print(f"  {'OK  ' if ok else 'GAGAL'} {nama}")
for l in d.splitlines():
    if "citrus: GAGAL" in l or "Kernel panic" in l:
        print("  !", l.strip()[:160])
if "CITRUS-VM-SELESAI" in d and gagal == 0:
    print("\n  SIMPULAN: lapisan OS (initramfs -> rootfs -> s6 -> sshd -> podman) bekerja.")
else:
    print(f"\n  SIMPULAN: BELUM lengkap. Baca log: {sys.argv[1]}")
PY
