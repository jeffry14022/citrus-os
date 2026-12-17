# 10 — Meja uji QEMU: menguji Citrus OS tanpa menyentuh HP

Sebelum dokumen ini ada, setiap kegagalan boot berarti: flash HP → lihat layar →
pulihkan Android → tebak penyebab. Satu putaran bisa 10 menit dan hasilnya cuma
satu bit informasi ("hidup" / "tidak").

Sekarang lapisan OS diuji dulu di QEMU. HP hanya dipakai untuk hal yang memang
tidak bisa ditiru mesin: **binary kernel Qualcomm** dan **driver Wi-Fi**.

## Yang ditiru, dan yang tidak

| Bagian | Di QEMU | Keterangan |
|---|---|---|
| Pencarian partisi | **sama** | GPT dengan 14 partisi fisik Poco M3 (`boot`, `dtbo`, `vbmeta`, `vbmeta_system`, `misc`, `devinfo`, `logfs`, `fsg`, `modem`, `persist`, `cache`, `metadata`, `super`, `userdata`); init mencari `PARTNAME=` di sysfs, persis seperti di HP |
| Dynamic partitions | **sama** | partisi fisik `super` berisi geometry + metadata LP v10.2 (`scripts/make-super.py`) dengan logical `system` (3.613.609.984 B), `vendor`, `product`, `system_ext`; `lpmap` memetakan logical `system` lewat `dm-linear` |
| Initramfs | **sama** | `os/initramfs/init` + busybox statis + `lpmap` yang sama |
| Rootfs | **sama** | `build/os/system-citrus.img` (ext4 basis, label `system`) di logical `system`; `build/os/userdata-citrus.img` (ext4 writable, label `userdata`) di partisi fisik `userdata`; init mount system `ro` + overlayfs (upper/work di userdata) + bind `/data` dan `/var/lib/containers` |
| PID 1 / service | **sama** | `os/overlay/usr/sbin/init` → s6 → sshd, chargeguard, ui |
| Container | **sama** | podman + crun + overlay di dalam VM |
| Layar | **beda driver** | `/dev/fb0` dari virtio-gpu; di HP dari driver Qualcomm (program UI-nya sama) |
| Sentuh + keyboard | **beda sumber event** | di VM lewat `/dev/uinput` + `evdev`; di HP dari touchscreen + USB keyboard bila ada (kode pembacanya sama) |
| Kernel | **beda** | kernel arm64 generik Debian 6.1 (punya DRM); kernel Qualcomm tidak bisa boot di mesin `virt` |
| Wi-Fi | **tidak diuji** | butuh driver + firmware + wlan0; service `wifi` akan gagal dengan sopan |

Artinya: kalau QEMU gagal, itu bug **skrip/rootfs** kita dan tidak perlu
menyentuh HP. Kalau QEMU lolos tetapi HP diam, tersangka menyempit ke binary
kernel / DTB / cmdline.

## Pemakaian

```bash
make os-rootfsimg                     # image logical system + userdata (ext4 + sparse)
bash scripts/28-vm-os.sh              # boot, uji, matikan sendiri
bash scripts/28-vm-os.sh --rebuild    # rakit ulang disk VM (setelah rootfs baru)
bash scripts/28-vm-os.sh --disk-only  # hanya rakit disk, tidak boot
WAIT=900 bash scripts/28-vm-os.sh     # batas waktu boot
```

Disk VM dirakit oleh `scripts/28-vm-os.sh` di dalam container privileged:
GPT 14 partisi fisik (ukuran `boot`/`userdata` dari `fastboot getvar`;
ukuran logical dari `dynamic_partitions_op_list` ROM resmi), `persist`/`cache`/
`userdata` di-format ext4, lalu `system-citrus.sparse.img` diubah jadi raw oleh
`scripts/sparse-to-raw.py`, disuntik service uji `vmtest`/`vmnet`, dan ditulis
ke logical `system`. `scripts/make-super.py --disk disk.img --super-offset ...
--system system.raw` menulis geometry LP di offset 4096 + backup 8192, metadata
slot 0 di 12288 + backup 77824, dan logical `system` mulai sector 2048 (1 MiB).
`userdata` di-format dengan isi awal minimal (`overlay/upper`, `overlay/work`,
`containers`, dan penanda `resized` agar first-boot `resize2fs` ~50 GB tidak
memperlambat setiap uji); init me-mount-nya dan memakai overlayfs di atas
logical `system` yang read-only.

Hasil bisa dibaca langsung di terminal; log lengkap di `build/vm/serial.log`.

## Bukti pertama: symlink busybox yang menunjuk path build

Percobaan pertama di meja uji ini langsung menemukan bug yang **juga** membuat
HP mati:

```
[    3.807487] Run /init as init process
/init: line 50: mount: not found
/init: line 51: mount: not found
/init: line 55: mount: not found
[   22.454385] citrus: GAGAL: partisi userdata tidak ditemukan
```

Penyebabnya: `busybox --install -s /ir/bin` (dijalankan di dalam Docker) membuat
symlink **absolut** ke `/ir/bin/busybox`. Saat initramfs diekstrak di HP, path
itu tidak ada, jadi seluruh applet (`mount`, `sed`, `dd`, …) mati — hanya
`/bin/busybox` sendiri yang jalan. Init tidak bisa `mount -t proc`, sysfs kosong,
partisi tidak ditemukan, lalu (dengan `die()` lama yang `exec sh` tanpa console)
kernel panic dan HP restart berulang.

Perbaikannya dua lapis:

1. `os/build-bootimg.sh` mengubah semua symlink jadi **relatif** (`busybox`)
   dan memverifikasinya dengan `scripts/kernel/cpio-check.py` (gagal build kalau
   ada target menggantung).
2. `os/initramfs/init` menyembuhkan diri: kalau `mount` tidak ada di PATH, ia
   membuat ulang symlink dari `busybox --list` sebelum melakukan apa pun.

## Layar: bukti visual, bukan cuma log

Kernel VM dibuat menampilkan log yang sama ke layar. Caranya: cmdline memakai
dua console — `console=tty0 console=ttyAMA0` — sehingga printk pergi ke layar
(fbcon) **dan** ke serial. Urutannya penting: `ttyAMA0` ditulis terakhir supaya
`/dev/console` tetap serial dan skrip uji tetap bisa membaca log.

Driver layar QEMU adalah `virtio-gpu`, yang di kernel Debian berupa modul. `/vmpre`
memuatnya, mknod `/dev/tty0`, lalu menulis spanduk pembuka. Di QEMU tidak ada
jendela, jadi gambar diambil dengan perintah monitor `screendump`:

```
os/vm/run-qemu          # boot qemu + ambil /vm/shots/tNNN.ppm tiap 4 detik
scripts/ppm2png.py      # (dijalankan otomatis) PPM -> PNG, perkecil 2x
build/vm/shots/*.png    # hasil: bisa dibuka / dibaca langsung
```

Sesudah userspace hidup, service `ui` (`os/overlay/etc/s6/services/ui/run`)
menjalankan `citrus-ui` (`os/ui/citrus-ui.c`): program libc statis yang
menggambar langsung ke `/dev/fb0` — hostname, kernel, IP, status SSH, jumlah
service, versi podman, uptime, dan jam. Tidak ada X/Wayland; di HP program yang
sama dipakai bila driver framebuffer tersedia (`/dev/fb0` atau
`/dev/graphics/fb0`), dan diam dengan sopan kalau tidak ada.

`vmtest` membuktikan layar bukan hanya "ada node": ia mencetak
`CITRUS-VM-FB0`, menjalankan `citrus-ui --once`, lalu mencetak `CITRUS-UI-OK`.
Screenshot-nya yang menjadi bukti akhir — dibaca manusia (atau agen) sebagai
gambar, bukan teks.

![log kernel + init di layar](img/vm-boot.png)

![layar awal Citrus OS](img/vm-ui.png)

## Sentuh, keyboard layar, dan terminal

`citrus-ui` membaca `/dev/input/event*` langsung (evdev, tanpa libinput) dan
mendukung dua jenis perangkat: touchscreen absolut (`ABS_MT_POSITION_X/Y`,
`ABS_X/Y`, `BTN_TOUCH`/`BTN_LEFT`) dan keyboard USB biasa (`KEY_*`). Di VM,
kernel Debian tidak punya `CONFIG_UEVENT_HELPER`, jadi node `/dev/input/eventN`
untuk perangkat uji dibuat manual dari sysfs oleh `citrus-ui --tap`; modul
`evdev` dan `uinput` ikut dimuat `/vmpre` (di HP keduanya menyatu di kernel).

`--tap` tidak menebak waktu. Setelah membuat perangkat `uinput`, ia menunggu
`/run/citrus-ui.state` menunjukkan `inputseq` naik (UI sudah membuka
`/dev/input/eventN` perangkat itu), baru mengirim event; perangkat ditahan
hidup sampai `taps` di state ikut naik, karena event yang dikirim sebelum fd
dibuka hilang dan event yang masih antre bisa terbuang saat perangkat
di-disconnect. Batas tunggu 30 detik per langkah, dan `--tap` keluar non-nol
kalau UI tidak memprosesnya.

Alur yang diuji `vmtest` (resolusi VM 1280x800, skala `S=3`):

| Aksi | Koordinat | Bukti |
|---|---|---|
| Tap tile WADAH di dock kiri | 69,334 | `/run/citrus-ui.state` → `view=terminal title=WADAH term=alive` |
| Tap tombol SPASI keyboard layar | 685,771 | `keys=1` (PTY bash menerima karakter) |
| Tap KEMBALI | 1202,13 | `view=desktop` |
| Tap tile SETELAN | 69,459 | `view=settings` |

`ui_write_state()` menulis ringkasan ke `/run/citrus-ui.state`; file itu hanya
alat bantu uji, bukan pengganti screenshot. Terminal di dalam UI adalah PTY
sungguhan (`bash --norc -i`) dengan emulator ANSI sederhana; `docker`/`podman`
di dalamnya menjalankan perintah yang sama seperti lewat SSH. Keyboard layar
memiliki baris QWERTY + simbol (`?123`), SHIFT, CTRL, TAB, SPASI, ENTER,
HAPUS.

## Apa yang dicetak service uji

Service `vmtest` (hanya ada di VM, lihat `os/vm/vmtest/run`) mencetak ke console
serial:

```
########## CITRUS-VM-MULAI ##########
uname   : Linux 6.1.0-58-arm64
hostname: citrusos
pid1    : s6-svscan
rootfs  : overlay overlay
base    : /dev/block/mapper/system ext4
data    : /dev/block/vda14 ext4
overlay : lowerdir=/system upperdir=/data/overlay/upper workdir=/data/overlay/work
CITRUS-OVERLAY-OK
CITRUS-USERDATA-WRITE-OK
services: chargeguard sshd ui vmnet vmtest wifi
docker  : podman version 4.3.1
podman  : podman version 4.3.1
storage : overlay
net     : eth0=10.0.2.15/24
fb      : /dev/fb0
sshd    : LISTEN
cgroup  : cgroup@/sys/fs/cgroup/cpu cgroup@/sys/fs/cgroup/memory ...
CITRUS-VM-FB0
CITRUS-UI-OK
CITRUS-UI-DUMP-OK (3072016 byte)
--- uji sentuh + keyboard layar ---
CITRUS-TOUCH-TERM-OK
CITRUS-KEYBOARD-OK
CITRUS-TOUCH-BACK-OK
CITRUS-TOUCH-SETELAN-OK
--- uji container (podman, network=host) ---
CITRUS-CONTAINER-OK
--- uji shim docker ---
CITRUS-DOCKER-SHIM-OK
--- uji volume tetap ---
CITRUS-VOLUME-OK
--- uji build image ---
CITRUS-BUILD-OK
CITRUS-BUILD-RUN-OK
########## CITRUS-VM-SELESAI ##########
```

`scripts/28-vm-os.sh` membaca log itu dan mencetak tabel OK/GAGAL, sehingga satu
perintah menjawab: initramfs jalan? overlayfs system+userdata ter-mount? tulisan
root benar-benar masuk `userdata`? s6 hidup? sshd listen?
podman bisa menarik image, menyimpan data di volume, dan membangun image
sendiri (`docker build` → shim → `podman build` → buildah)?

Uji `docker build` memakai `--network host` (opsi ini diteruskan shim ke
`podman build`) karena buildah di kernel VM generik gagal membuat bridge CNI
tanpa modul netfilter. Marker `CITRUS-BUILD-RUN-OK` berasal dari container hasil
build yang dijalankan, jadi tidak bisa tertipu oleh baris perintah `RUN` di
log build yang gagal.

## SSH dari host

QEMU meneruskan sebuah port host acak (dicetak saat boot, mis. `56326`) ke port
22 di VM:

```bash
ssh -p 56326 -i ~/.ssh/id_ed25519_poco root@127.0.0.1
```

Jadi bug di service bisa dijelajahi interaktif, bukan cuma dari log.

`scripts/28-vm-os.sh` tidak berhenti di "sshd listen": selama QEMU hidup ia
mencoba login sungguhan dengan kunci itu (`BatchMode`, `uname -sr` +
`/etc/hostname`) dan menandai `CITRUS-SSH-OK`. Jadi tabel kesimpulan membedakan
"socket ada" dari "bisa dipakai".

## Kernel VM

`build/vm/vmlinuz` diambil dari paket Debian **arm64 biasa**
(`linux-image-arm64`), bukan `linux-image-cloud-arm64`: build cloud tidak
membawa DRM/virtio-gpu sama sekali, sehingga layar tidak akan pernah hidup.
Build biasa juga punya `CONFIG_VT`, `CONFIG_FB`, `CONFIG_FRAMEBUFFER_CONSOLE`,
dan `CONFIG_DRM_FBDEV_EMULATION=y`.

Konsekuensinya `ext4`, `dm-mod`, dan `dax` di kernel itu **modul** (di HP
semuanya menyatu di kernel 4.19), jadi `/vmpre` harus memuatnya sebelum init
memetakan logical `system` dan me-mount-nya. Modul yang dimuat, berurutan:

```
virtio_pci_modern_dev virtio_pci_legacy_dev virtio_pci
virtio_blk crc32c_generic jbd2 mbcache crc16 dax dm-mod ext4
failover net_failover virtio_net
overlay fuse
evdev uinput
drm drm_kms_helper drm_shmem_helper virtio_dma_buf virtio-gpu
```

`dax` harus mendahului `dm-mod` karena `dm_mod.ko` Debian 6.1 mereferensikan
simbol DAX (`dax_synchronous`, `put_dax`, …); tanpa itu `dm_mod` gagal dimuat
dengan `Unknown symbol` dan `/dev/mapper/control` tidak ada. Target `linear`
sendiri sudah menyatu di `dm-mod.ko` (file `linear.ko` di kernel itu adalah MD
linear, bukan device-mapper). Urutan `dm-mod` sebelum `ext4` juga penting:
tanpa `dm_mod`, `/dev/block/mapper/system` tidak bisa dibuat.

Bukti boot dari logical `system` di log serial:

```
citrus: super=/dev/block/vda13 userdata=/dev/block/vda14 persist=/dev/block/vda10
citrus: system=/dev/block/mapper/system mapped system -> /dev/block/mapper/system (1 extent, underlying 254:13)
citrus: basis system ter-mount read-only
citrus: overlay: lower=/mnt/system upper=/mnt/data/overlay/upper
citrus: switch_root ke Citrus OS
```

`overlay` dan `fuse` ikut dimuat karena di HP keduanya menyatu di kernel Android
(overlayfs untuk rootfs + podman, fuse untuk penyimpanan emulasi). Di Debian
keduanya modul, dan tanpa itu overlay rootfs / podman gagal ("fuse: device not
found").

Satu detail lain yang baru ketahuan di VM: di `/sys` (sysfs) tidak bisa membuat
direktori, jadi init memasang **tmpfs** di `/sys/fs/cgroup` lebih dulu — sama
seperti init Android — lalu memasang controller v1 di bawahnya
(`cpu`, `memory`, …). Kalau tidak ada satu pun yang bisa dipasang, dipakai
cgroup2. Di VM sekarang hasilnya v1, jadi podman berjalan dengan pengaturan
cgroup yang sama seperti nanti di HP.

Urutan itu bukan hiasan: `ext4` harus ada sebelum `/init` mencari partisi, dan
`drm` sebelum `drm_kms_helper`/`virtio-gpu`. Daftar diambil dari
`modprobe --show-depends`, bukan tebakan (kernel ini punya `CONFIG_VIRTIO=y`,
jadi `virtio.ko`/`virtio_ring.ko` tidak ada sebagai modul).

`scripts/28-vm-os.sh` mengekstrak kernel + modul itu otomatis dari paket .deb
yang tersimpan di `build/vm/`:

```bash
docker run --rm -v "$PWD/build/vm":/vm --platform linux/amd64 debian:bookworm bash -c '
apt-get update -qq; dpkg --add-architecture arm64; apt-get update -qq
P=$(apt-cache depends linux-image-arm64 | sed -n "s/.*Depends: //p" | head -1 | tr -d " ")
cd /vm && apt-get download "$P"'
```

## Batas kejujuran

QEMU tidak membuktikan kernel kita boot. Yang dibuktikan: **userspace Citrus OS
lengkap dan benar**, termasuk layar awal.

Untuk boot dari logical `system` + `userdata`, QEMU membuktikan parser LP
metadata (`lpmap`), pemetaan `dm-linear`, mount ext4 basis read-only, format
userdata ext4, overlayfs di atas keduanya, bind `/data` + `/var/lib/containers`,
dan tulisan root yang mendarat di `userdata` — untuk metadata yang dihasilkan
`make-super.py` dengan format yang sama seperti Android. Yang belum dibuktikan
di HP adalah jalur **fastbootd** untuk `fastboot flash system` ke metadata
`super` stok, `fastboot flash userdata`, dan perilaku `dm-linear` + overlayfs
pada kernel 4.19 asli; itu tetap diuji di perangkat setelah tersedia.

Soal layar di HP: `citrus-ui` butuh `/dev/fb0` (atau `/dev/graphics/fb0`), dan
node itu hanya ada kalau kernel punya driver DRM + `CONFIG_DRM_FBDEV_EMULATION`.
Config kernel yang sekarang dipakai untuk uji HP (`build/kernel-clang/clang.config`)
belum menyalakannya (`# CONFIG_DRM_FBDEV_EMULATION is not set`, dan `VT`/fbcon
mati) — jadi di HP layar bisa tetap gelap walau sistem hidup dan SSH jalan.
Itu pekerjaan kernel terpisah, bukan bug init/rootfs: di QEMU, dengan driver
virtio-gpu, layar yang sama terbukti tergambar, dan screenshot-nya disimpan.

Untuk kernel, satu-satunya alat ukur tetap HP, dan di sana pembeda hasilnya
sudah dicatat di `docs/09-boot-uji.md` (ABL menolak < 15 s, mati, atau jejak
`CITRUS-BOOT` di ekor `cache`).
