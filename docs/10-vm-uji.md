# 10 — Meja uji QEMU: menguji Citrus OS tanpa menyentuh HP

Sebelum dokumen ini ada, setiap kegagalan boot berarti: flash HP → lihat layar →
pulihkan Android → tebak penyebab. Satu putaran bisa 10 menit dan hasilnya cuma
satu bit informasi ("hidup" / "tidak").

Sekarang lapisan OS diuji dulu di QEMU. HP hanya dipakai untuk hal yang memang
tidak bisa ditiru mesin: **binary kernel Qualcomm** dan **driver Wi-Fi**.

## Yang ditiru, dan yang tidak

| Bagian | Di QEMU | Keterangan |
|---|---|---|
| Pencarian partisi | **sama** | disk GPT dengan partisi bernama `userdata`, `cache`, `persist`; init mencari `PARTNAME=` di sysfs, persis seperti di HP |
| Initramfs | **sama** | `os/initramfs/init` + busybox statis yang sama |
| Rootfs | **sama** | `build/os/userdata-citrus.img` (ext4, `/citrus/rootfs`) |
| PID 1 / service | **sama** | `os/overlay/usr/sbin/init` → s6 → sshd, chargeguard, ui |
| Container | **sama** | podman + crun + overlay di dalam VM |
| Layar | **beda driver** | `/dev/fb0` dari virtio-gpu; di HP dari driver Qualcomm (program UI-nya sama) |
| Kernel | **beda** | kernel arm64 generik Debian 6.1 (punya DRM); kernel Qualcomm tidak bisa boot di mesin `virt` |
| Wi-Fi | **tidak diuji** | butuh driver + firmware + wlan0; service `wifi` akan gagal dengan sopan |

Artinya: kalau QEMU gagal, itu bug **skrip/rootfs** kita dan tidak perlu
menyentuh HP. Kalau QEMU lolos tetapi HP diam, tersangka menyempit ke binary
kernel / DTB / cmdline.

## Pemakaian

```bash
bash scripts/28-vm-os.sh              # boot, uji, matikan sendiri
bash scripts/28-vm-os.sh --rebuild    # rakit ulang disk VM (setelah rootfs baru)
bash scripts/28-vm-os.sh --disk-only  # hanya rakit disk, tidak boot
WAIT=900 bash scripts/28-vm-os.sh     # batas waktu boot
```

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

## Apa yang dicetak service uji

Service `vmtest` (hanya ada di VM, lihat `os/vm/vmtest/run`) mencetak ke console
serial:

```
########## CITRUS-VM-MULAI ##########
uname   : Linux 6.1.0-58-arm64
hostname: citrusos
pid1    : s6-svscan
rootfs  : /dev/vda1[/citrus/rootfs] ext4
services: chargeguard sshd ui vmnet vmtest wifi
docker  : ...
podman  : podman version ...
net     : eth0=10.0.2.15/24
fb      : /dev/fb0
sshd    : LISTEN
cgroup  : cgroup@/sys/fs/cgroup/cpu cgroup@/sys/fs/cgroup/memory ...
CITRUS-VM-FB0
CITRUS-UI-OK
--- uji container (podman) ---
CITRUS-CONTAINER-OK
--- uji shim docker ---
CITRUS-DOCKER-SHIM-OK
########## CITRUS-VM-SELESAI ##########
```

`scripts/28-vm-os.sh` membaca log itu dan mencetak tabel OK/GAGAL, sehingga satu
perintah menjawab: initramfs jalan? rootfs ter-mount? s6 hidup? sshd listen?
podman bisa menarik dan menjalankan image?

## SSH dari host

QEMU meneruskan sebuah port host acak (dicetak saat boot, mis. `56326`) ke port
22 di VM:

```bash
ssh -p 56326 -i ~/.ssh/id_ed25519_poco root@127.0.0.1
```

Jadi bug di service bisa dijelajahi interaktif, bukan cuma dari log.

## Kernel VM

`build/vm/vmlinuz` diambil dari paket Debian **arm64 biasa**
(`linux-image-arm64`), bukan `linux-image-cloud-arm64`: build cloud tidak
membawa DRM/virtio-gpu sama sekali, sehingga layar tidak akan pernah hidup.
Build biasa juga punya `CONFIG_VT`, `CONFIG_FB`, `CONFIG_FRAMEBUFFER_CONSOLE`,
dan `CONFIG_DRM_FBDEV_EMULATION=y`.

Konsekuensinya `ext4` di kernel itu **modul** (build cloud menyatukannya), jadi
`/vmpre` harus memuatnya sebelum init me-mount `userdata`. Modul yang dimuat,
berurutan:

```
virtio_pci_modern_dev virtio_pci_legacy_dev virtio_pci
virtio_blk crc32c_generic jbd2 mbcache crc16 ext4
failover net_failover virtio_net
overlay fuse
drm drm_kms_helper drm_shmem_helper virtio_dma_buf virtio-gpu
```

`overlay` dan `fuse` ikut dimuat karena di HP keduanya menyatu di kernel Android
(overlayfs untuk podman, fuse untuk penyimpanan emulasi). Di Debian keduanya
modul, dan tanpa itu podman menolak storage overlay lalu gagal di
fuse-overlayfs ("fuse: device not found").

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
