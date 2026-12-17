#!/usr/bin/env bash
# Uji LAPISAN OS di QEMU — tanpa menyentuh HP sama sekali.
#
# Kenapa ada: setiap kali Citrus OS gagal boot, satu-satunya cara tahu
# penyebabnya adalah flash HP, lihat layar, lalu pulihkan Android. Itu lambat
# dan buta. Tes ini meniru HP sedekat mungkin:
#
#   * GPT dengan partisi fisik yang sama dengan Poco M3: boot, dtbo, vbmeta,
#     misc, logfs, modem, persist, cache, metadata, super, userdata, ...
#   * Di dalam partisi fisik `super` ada metadata LP Android dengan logical
#     partitions system / vendor / product / system_ext (ukuran sama dengan HP)
#   * rootfs Citrus ada di logical `system` (ext4), BUKAN di userdata;
#     userdata dibiarkan utuh persis seperti di HP
#   * initramfs yang sama (os/initramfs/init + lpmap) memetakan `system` lewat
#     dm-linear lalu switch_root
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
SYSTEM_IMG="${SYSTEM_IMG:-$BUILD_DIR/os/system-citrus.img}"
SYSTEM_SPARSE="${SYSTEM_SPARSE:-$BUILD_DIR/os/system-citrus.sparse.img}"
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
[ -f "$SYSTEM_IMG" ] || die "image system belum ada: $SYSTEM_IMG (jalankan: make os-rootfsimg)"
[ -f "$SYSTEM_SPARSE" ] || die "image sparse belum ada: $SYSTEM_SPARSE (jalankan: make os-rootfsimg)"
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
[ -x "$VM/ir/bin/lpmap" ] || die "initramfs lama belum punya lpmap; jalankan: make os-image dulu"
cp "$(dirname "$0")/../os/initramfs/init" "$VM/ir/init"
chmod +x "$VM/ir/init"
# Symlink applet busybox harus relatif. Initramfs lama bisa saja berisi symlink
# absolut ke path build (/ir/bin/busybox) yang tidak ada saat boot.
find "$VM/ir/bin" -type l -lname '/*' 2>/dev/null | while read -r l; do
  ln -sfn busybox "$l"
done

# --- 1b. kernel + modul untuk VM ----------------------------------------------
# Kernel Debian BIASA (bukan `cloud`): hanya build itu yang membawa DRM +
# virtio-gpu, syarat untuk layar/labuh visual di QEMU. Modul dimuat manual oleh
# /vmpre karena init Citrus OS tidak memuat modul (di HP driver sudah menyatu).
step "Siapkan kernel + modul (Debian arm64: DRM, virtio, ext4)"
DEB="$(ls "$VM"/linux-image-*-arm64_*.deb 2>/dev/null | grep -v cloud | head -1)"
[ -n "$DEB" ] || die "paket kernel Debian arm64 belum ada di $VM (lihat docs/10-vm-uji.md)"

# Urutan mengikuti `modprobe --show-depends`. Kernel ini punya VIRTIO=y
# (virtio.ko/virtio_ring.ko menyatu), jadi tidak ada di daftar; VIRTIO_PCI dan
# driver lainnya tetap modul.
MODS="virtio_pci_modern_dev virtio_pci_legacy_dev virtio_pci
virtio_blk crc32c_generic jbd2 mbcache crc16 dax dm-mod ext4
failover net_failover virtio_net
overlay fuse
evdev uinput
drm drm_kms_helper drm_shmem_helper virtio_dma_buf virtio-gpu"

if [ "$(cat "$VM/.kernel" 2>/dev/null)" != "$(basename "$DEB")" ]; then
  docker run --rm --platform linux/amd64 -v "$VM":/vm:ro debian:bookworm bash -c '
set -e
cd /tmp && rm -rf c && dpkg-deb -x /vm/'"$(basename "$DEB")"' c
cat c/boot/vmlinuz-*' > "$VM/vmlinuz.tmp" \
    || die "gagal mengekstrak vmlinuz"
  mv "$VM/vmlinuz.tmp" "$VM/vmlinuz"
  printf '%s\n' "$(basename "$DEB")" > "$VM/.kernel"
fi

WANT_MODS="$(basename "$DEB")|$MODS"
if [ "$(cat "$VM/modules/.mods" 2>/dev/null)" != "$WANT_MODS" ]; then
  rm -rf "$VM/modules"
  mkdir -p "$VM/modules"
  docker run --rm --platform linux/amd64 -e MODS="$MODS" -v "$VM":/vm:ro debian:bookworm bash -c '
set -e
cd /tmp && rm -rf c && dpkg-deb -x /vm/'"$(basename "$DEB")"' c
M=$(echo c/lib/modules/*)
mkdir -p out
for m in $MODS; do
  f=$(find "$M/kernel" -name "$m.ko" | head -1)
  if [ -z "$f" ]; then echo "modul tidak ada: $m" >&2; exit 1; fi
  cp "$f" "out/$(basename "$f")"
done
echo "$(basename "$M")" > out/.ver
tar cf - -C out .
' | tar xf - -C "$VM/modules" || die "gagal mengekstrak modul kernel"
  printf '%s\n' "$WANT_MODS" > "$VM/modules/.mods"
fi
printf '  kernel VM: %s (modul %s, %s berkas)\n' "$(basename "$KERNEL")" \
  "$(cat "$VM/modules/.ver" 2>/dev/null)" "$(ls "$VM/modules"/*.ko | wc -l | tr -d ' ')"
mkdir -p "$VM/ir/modules"
cat > "$VM/ir/vmpre" <<'VMPRE'
#!/bin/busybox sh
# HANYA untuk uji QEMU: muat driver yang di HP sudah menyatu di kernel, lalu
# jalankan init Citrus OS yang sama persis.
BB=/bin/busybox
# Urutan diambil dari /modules/order (dibuat scripts/28-vm-os.sh): virtio_ring
# sebelum virtio (virtio_break_device), drm sebelum drm_kms_helper, dm-mod
# sebelum lpmap memetakan logical system, ext4 sebelum init me-mount system.
for m in $(cat /modules/order 2>/dev/null); do
  [ -f "/modules/$m.ko" ] || continue
  $BB insmod "/modules/$m.ko" 2>/dev/null || echo "vmpre: gagal memuat $m" > /dev/kmsg
done

# Bukti visual: /dev/tty0 belum tentu ada (devtmpfs tidak dipakai), buat sendiri
# lalu tulis spanduk. Setelah fbcon terpasang, tulisan ini tampil di layar.
# Hanya ASCII: font konsol kernel tidak punya em dash.
$BB mknod /dev/tty0 c 4 0 2>/dev/null
$BB sleep 1
[ -w /dev/tty0 ] && printf '\nCITRUS OS - UJI QEMU\nkernel: %s\nmenyerahkan ke init...\n' \
  "$($BB uname -r)" > /dev/tty0 2>/dev/null
exec /init
VMPRE
chmod +x "$VM/ir/vmpre"
cp "$VM/modules"/*.ko "$VM/ir/modules/"
for m in $MODS; do echo "$m"; done > "$VM/ir/modules/order"

( cd "$VM/ir" && find . -print | cpio -o --format newc --quiet ) > "$VM/initramfs.cpio" \
  || die "gagal membuat initramfs.cpio"
python3 "$(dirname "$0")/kernel/cpio-check.py" "$VM/initramfs.cpio" \
  || die "initramfs VM masih menyimpan symlink menggantung"
printf '  initramfs: %s\n' "$(du -h "$VM/initramfs.cpio" | cut -f1)"

# --- 2. salin kernel + initramfs ke volume ------------------------------------
step "Sinkronkan kernel + initramfs ke volume $VOL"
tar cf - -C "$VM" initramfs.cpio vmlinuz \
  | docker run --rm -i -v "$VOL":/vm debian:bookworm bash -c \
      'cd /vm && tar xf -' || die "gagal menyalin ke volume"

# --- 3. disk VM: GPT + super LP persis layout Poco M3 -------------------------
WANT_SHA="$(shasum -a 256 "$SYSTEM_SPARSE" | cut -d' ' -f1)"
ADA_SHA="$(docker run --rm -v "$VOL":/vm debian:bookworm cat /vm/system.sha 2>/dev/null || true)"
if [ "$REBUILD" -eq 1 ] || [ "$WANT_SHA" != "$ADA_SHA" ]; then
  step "Rakit disk VM (GPT Poco M3 + super LP: system/vendor/product/system_ext)"
  # Image sparse dikirim lewat stdin (tar) karena bind-mount macOS bermasalah
  # untuk berkas besar. scripts/ di-mount read-only (kecil) untuk make-super.py
  # dan sparse-to-raw.py.
  tar cf - -C "$(dirname "$SYSTEM_SPARSE")" "$(basename "$SYSTEM_SPARSE")" \
           -C "$(cd "$(dirname "$0")/../os" && pwd)" vm \
    | docker run --rm -i --privileged -v "$VOL":/vm \
        -v "$(cd "$(dirname "$0")" && pwd)":/scripts:ro \
        debian:bookworm bash -c '
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq gdisk e2fsprogs util-linux python3 >/dev/null
losetup -D 2>/dev/null || true
mkdir -p /work /mnt/sys && cd /work && tar xf -
IMG="$(ls -S *.sparse.img | head -1)"
echo "  image  : $IMG ($(stat -c%s "$IMG") byte, sparse)"

# Partisi fisik meniru Poco M3. boot/userdata dari getvar HP; ukuran logical
# dari dynamic_partitions_op_list ROM resmi; sisanya ukuran umum bengal.
NAMES=(boot dtbo vbmeta vbmeta_system misc devinfo logfs fsg modem persist cache metadata super userdata)
SIZES=(134217728 8388608 8388608 8388608 1048576 1048576 8388608 4194304 134217728 33554432 134217728 16777216 8589934592 50582138880)
TOTAL=0
ARGS=""
for i in "${!NAMES[@]}"; do
  s="${SIZES[$i]}"
  TOTAL=$((TOTAL + s))
  n=$((i + 1))
  ARGS="$ARGS -n $n:0:+$((s / 512)) -c $n:${NAMES[$i]} -t $n:8300"
done
rm -f disk.img
truncate -s $((TOTAL + 4194304)) disk.img
sgdisk --clear $ARGS disk.img >/dev/null
echo "  gpt    : ${#NAMES[@]} partisi fisik"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
  printf "    %2d %-14s start sector %s\n" "$n" "${NAMES[$((n-1))]}" "$(sgdisk -i $n disk.img | sed -n "s/^First sector: *\([0-9][0-9]*\).*/\1/p")"
done
SUPER_START=$(sgdisk -i 13 disk.img | sed -n "s/^First sector: *\([0-9][0-9]*\).*/\1/p")
case "$SUPER_START" in ""|*[!0-9]*) echo "gagal membaca offset super: [$SUPER_START]"; exit 1;; esac

# Format cache + persist (modul ext4 dimuat init)
LOOP=$(losetup -Pf --show disk.img)
BASE=$(basename "$LOOP")
for n in $(seq 1 14); do
  D="$BASE"p$n
  MM=$(cat "/sys/class/block/$D/dev")
  rm -f "/dev/$D"
  mknod "/dev/$D" b "${MM%%:*}" "${MM##*:}"
done
mkfs.ext4 -q -F -L persist ${LOOP}p10
mkfs.ext4 -q -F -L cache   ${LOOP}p11
# userdata = area writable Citrus (overlay upper/work + /data). Di HP ini
# partisi fisik yang sama; di VM diformat penuh supaya ukurannya realistis.
mkfs.ext4 -q -F -L userdata ${LOOP}p14
mkdir -p /mnt/data
mount ${LOOP}p14 /mnt/data
mkdir -p /mnt/data/overlay/upper /mnt/data/overlay/work /mnt/data/containers
# Tandai sudah di-resize supaya first-boot PID 1 tidak menjalankan resize2fs
# pada userdata 50 GB di setiap uji.
mkdir -p /mnt/data/overlay/upper/var/lib/citrus
touch /mnt/data/overlay/upper/var/lib/citrus/resized
umount /mnt/data
losetup -d "$LOOP"

# Decode sparse system -> file raw (tetap sparse), suntik service uji VM
python3 /scripts/sparse-to-raw.py "$IMG" /work/system.raw
mount -o loop /work/system.raw /mnt/sys
R=/mnt/sys
[ -x "$R/sbin/init" ] || { echo "rootfs tidak ada di system image"; exit 1; }
for s in vmtest vmnet; do
  mkdir -p "$R/etc/s6/services/$s"
  cp "/work/vm/$s/run" "$R/etc/s6/services/$s/run"
  chmod +x "$R/etc/s6/services/$s/run"
done
# Marker first-boot resize sengaja ditaruh di overlay upper userdata (bukan di
# system), karena system sekarang hanya basis read-only.
umount /mnt/sys

# Tulis metadata LP + isi logical system ke partisi fisik super
python3 /scripts/make-super.py --disk /work/disk.img \
  --super-offset $((SUPER_START * 512)) --system /work/system.raw

mv disk.img /vm/disk.img
sha256sum "$IMG" | cut -d" " -f1 > /vm/system.sha
echo "  disk   : $(du -h /vm/disk.img | cut -f1) (logis $(( (TOTAL + 4194304) / 1073741824 )) GiB, sparse)"
'
  [ "${PIPESTATUS[0]:-0}" -eq 0 ] || die "perakitan disk VM gagal"
  c_green "Disk VM siap"
else
  step "Disk VM sudah sesuai system image (pakai --rebuild untuk memaksa)"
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
# Port SSH bebas: 2222 sering tertinggal dipakai container qemu lama.
SSH_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("",0));p=s.getsockname()[1];s.close();print(p)')
c_dim "  SSH ke VM: ssh -p $SSH_PORT -i ~/.ssh/id_ed25519_poco root@127.0.0.1"
c_dim "  Layar    : screenshot otomatis -> $VM/shots/"
: > "$LOG"
# Uji SSH dari host sambil QEMU berjalan: "sshd listen" hanya membuktikan
# socket ada; login sungguhan membuktikan kunci, shell, dan PAM bekerja.
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519_poco}"
rm -f "$VM/ssh.out" "$VM/ssh.ok"
(
  for _ in $(seq 1 150); do
    if ssh -p "$SSH_PORT" -i "$SSH_KEY" -o StrictHostKeyChecking=no \
         -o UserKnownHostsFile=/dev/null -o BatchMode=yes \
         -o ConnectTimeout=5 -o LogLevel=ERROR root@127.0.0.1 \
         'uname -sr; cat /etc/hostname' > "$VM/ssh.out" 2>&1; then
      : > "$VM/ssh.ok"
      break
    fi
    sleep 2
  done
) &
SSH_WAITER=$!
docker run --rm --platform linux/amd64 -p "$SSH_PORT":22 \
  -v "$VOL":/vm -v "$(cd "$(dirname "$0")/../os/vm" && pwd)":/qm:ro \
  -e WAIT="$WAIT" "$QIMG" /qm/run-qemu \
  2>&1 | tee "$LOG" | grep -aE "CITRUS|citrus:|Run /|vmpre|s6-|sshd|podman|docker|ERROR|GAGAL|Kernel panic|switch_root|uname|hostname|pid1|rootfs|services|net |cgroup|fb0|fbcon|virtio-gpu|drm" || true
wait "$SSH_WAITER" 2>/dev/null || true
kill "$SSH_WAITER" 2>/dev/null || true
if [ -f "$VM/ssh.ok" ]; then
  printf 'CITRUS-SSH-OK\n' >> "$LOG"
  printf '  ssh     : %s\n' "$(tr '\n' ' ' < "$VM/ssh.out")"
else
  printf 'CITRUS-SSH-GAGAL\n' >> "$LOG"
  c_red "  ssh     : login dari host GAGAL"
fi

# --- 5b. ambil screenshot dari volume ----------------------------------------
# Dikompres: screenshot mentah 1280x800 PPM ~3 MB per berkas dan streaming
# 90 MB lewat Docker Desktop bisa tersendat. PNG-nya dibuat di host.
rm -rf "$VM/shots"
docker run --rm -v "$VOL":/vm debian:bookworm \
  bash -c 'cd /vm && tar czf - shots 2>/dev/null' \
  | tar xzf - -C "$VM" 2>/dev/null || true
if ls "$VM"/shots/*.ppm >/dev/null 2>&1; then
  python3 "$(dirname "$0")/ppm2png.py" --scale 2 "$VM"/shots/*.ppm >/dev/null || true
  printf '  layar    : %s tangkapan (%s)\n' \
    "$(ls "$VM"/shots/*.png | wc -l | tr -d ' ')" "$(du -sh "$VM/shots" | cut -f1)"
fi

# --- 6. kesimpulan ----------------------------------------------------------
step "Kesimpulan"
python3 - "$LOG" "$VM/shots" <<'PY'
import os
import sys
d = open(sys.argv[1], errors="replace").read()
shots = sorted(f for f in os.listdir(sys.argv[2]) if f.endswith(".png")) \
    if os.path.isdir(sys.argv[2]) else []
init_ok = ("Run /init as init process" in d) or ("Run /vmpre as init process" in d)
cek = [
    ("initramfs dijalankan", "X"),
    ("init menemukan partisi super", "citrus: super="),
    ("init memetakan logical system", "citrus: system=/dev/block/mapper/system"),
    ("switch_root berjalan", "switch_root ke Citrus OS"),
    ("PID 1 = s6", "pid1    : s6-svscan"),
    ("rootfs overlayfs", "CITRUS-OVERLAY-OK"),
    ("basis system ter-mount", "base    : /dev/block/mapper/system"),
    ("tulisan masuk userdata", "CITRUS-USERDATA-WRITE-OK"),
    ("sshd listen", "sshd    : LISTEN"),
    ("SSH login dari host", "CITRUS-SSH-OK"),
    ("shim docker jalan", "CITRUS-DOCKER-SHIM-OK"),
    ("volume container tetap", "CITRUS-VOLUME-OK"),
    ("build image jalan", "CITRUS-BUILD-OK"),
    ("image hasil build jalan", "CITRUS-BUILD-RUN-OK"),
    ("container podman jalan", "CITRUS-CONTAINER-OK"),
    ("framebuffer ada", "CITRUS-VM-FB0"),
    ("layar awal tergambar", "CITRUS-UI-OK"),
    ("layar bisa dibaca ulang", "CITRUS-UI-DUMP-OK"),
    ("sentuh buka terminal", "CITRUS-TOUCH-TERM-OK"),
    ("keyboard layar mengetik", "CITRUS-KEYBOARD-OK"),
    ("tombol kembali", "CITRUS-TOUCH-BACK-OK"),
    ("sentuh buka setelan", "CITRUS-TOUCH-SETELAN-OK"),
    ("tangkapan layar ada", "X" if shots else "TIDAK ADA"),
    ("VM selesai", "CITRUS-VM-SELESAI"),
]
gagal = 0
for nama, pola in cek:
    if pola == "X":
        ok = init_ok
    elif pola == "TIDAK ADA":
        ok = False
    else:
        ok = pola in d
    if not ok:
        gagal += 1
    print(f"  {'OK  ' if ok else 'GAGAL'} {nama}")
for l in d.splitlines():
    if "citrus: GAGAL" in l or "Kernel panic" in l:
        print("  !", l.strip()[:160])
if shots:
    print(f"\n  Layar: {len(shots)} tangkapan -> {sys.argv[2]}")
    print(f"  Contoh: {', '.join(shots[:4])} ... {shots[-1]}")
if "CITRUS-VM-SELESAI" in d and gagal == 0:
    print("\n  SIMPULAN: lapisan OS + layar + sentuh bekerja (boot -> s6 -> sshd -> podman run/volume/build -> UI + keyboard).")
else:
    print(f"\n  SIMPULAN: BELUM lengkap. Baca log: {sys.argv[1]}")
PY
