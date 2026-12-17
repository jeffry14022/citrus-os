# 11 — Layar di HP: dari QEMU ke panel asli

QEMU sudah membuktikan `citrus-ui` tergambar (lihat `10-vm-uji.md`). Dokumen ini
soal langkah berikutnya: membuat layar **HP** menampilkan hal yang sama.

## Kenapa layar HP belum tentu menyala

Config kernel stok (`/proc/config.gz`) mematikan tiga hal sekaligus:

```
# CONFIG_DRM_FBDEV_EMULATION is not set
# CONFIG_VT is not set
# CONFIG_FRAMEBUFFER_CONSOLE is not set
```

Android tidak butuh ketiganya: SurfaceFlinger berbicara langsung ke DRM
(atomic modeset). Citrus OS tidak membawa SurfaceFlinger, jadi tanpa tiga simbol
itu tidak ada `/dev/graphics/fb0`, tidak ada konsol teks, dan `citrus-ui`
otomatis menyerah (ia memang dirancang tidak error kalau framebuffer tidak ada).

## Jebakan yang sempat menyesatkan

`grep CONFIG_DRM_MSM` di config selalu menjawab:

```
# CONFIG_DRM_MSM is not set
```

Itu **bukan** berarti driver display tidak dibangun. Makefile techpack
meng-include file config vendor:

```
techpack/display/Makefile:
    include $(srctree)/techpack/display/config/bengaldisp.conf
```

dan isinya:

```
export CONFIG_DRM_MSM=y
export CONFIG_DRM_MSM_SDE=y
export CONFIG_DRM_MSM_DSI=y
```

Jadi driver display (`msm_drm`, SDE, DSI) selalu ikut, apa pun isi `.config`.
Yang benar-benar hilang hanyalah lapisan fbdev/VT/fbcon di atasnya.

## Yang diubah

`scripts/kernel/build-layar.sh` membuat `build/kernel/layar.config` dari
`build/kernel/parity.config` (config stok + fitur container) lalu menyalakan:

| Simbol | Kenapa |
|---|---|
| `CONFIG_DRM_FBDEV_EMULATION=y` | membuat node `/dev/graphics/fb0` lewat `techpack/display/msm/msm_fbdev.c` |
| `CONFIG_VT=y` | lapisan konsol (syarat fbcon) |
| `CONFIG_VT_CONSOLE=y` | printk boleh menulis ke konsol |
| `CONFIG_FRAMEBUFFER_CONSOLE=y` | fbcon menggambar log kernel ke framebuffer |
| `CONFIG_FRAMEBUFFER_CONSOLE_DETECT_PRIMARY=y` | fbcon memilih framebuffer pertama otomatis |

```bash
make kernel-layar
# hasil: build/kernel-layar/Image (+ clang.config, System.map)
```

Skrip tidak berhenti pada "build selesai": ia memeriksa
`techpack/display/msm/msm_fbdev.o` benar-benar ada dan
`CONFIG_FRAMEBUFFER_CONSOLE=y` ada di config hasil. Tanpa dua bukti itu, image
tidak layak di-flash.

## Dari layar boot sampai desktop

Tampilan Citrus dibagi tiga lapis, semuanya memakai palet yang sama (hijau
daun + oranye buah) dan logo lingkaran yang sama:

| Lapis | Siapa yang menggambar | Kapan |
|---|---|---|
| Logo boot kernel | `drivers/video/logo/logo_linux_clut224.ppm` diganti logo Citrus oleh `scripts/kernel/make-logo.py` (dipasang `build-layar.sh`) | begitu fbcon siap, sebelum initramfs |
| Splash boot | `citrus-ui --boot "TAHAP" PERSEN` dipanggil `/init` di initramfs (`MENYALAKAN SISTEM` 10%, `MEMUAT ROOTFS` 35%, `MENYIAPKAN LAYANAN` 65%, `MENJALANKAN CITRUS OS` 90%) | rootfs disiapkan |
| Desktop | service s6 `ui`: `citrus-ui` (tanpa `--boot`) | setelah rootfs aktif |

Desktopnya bukan GNOME/Ubuntu: ini **desktop Citrus di framebuffer** — bilah atas
(logo, nama host, jam, baterai), dock (Terminal, Berkas, Wadah, Setelan), kartu
SISTEM (host, kernel, IP, uptime) + LAYANAN (SSH, s6, podman, jumlah container
jalan), kartu KONSOL berisi perintah yang siap diketik, dan status bawah.
Tata letak menyesuaikan: 1280x800 (VM) memakai dock samping + dua kartu
berdampingan; 1080x2340 (HP) memakai dock bawah + kartu bertumpuk, teks
dipotong rapi dengan `..` daripada menabrak.

Aplikasi di dock bukan tombol hiasan:

- **TERMINAL** membuka PTY `bash --norc -i` di dalam layar (emulator ANSI
  sederhana; cukup untuk `ls`, `docker ps`, `podman`, `htop` tidak).
- **BERKAS** membuka terminal lalu menjalankan `ls -la /`.
- **WADAH** membuka terminal lalu menjalankan `docker ps -a` + `docker images`
  — shim `docker` yang sama dengan lewat SSH.
- **SETELAN** menampilkan host, kernel, IP, status SSH, versi podman, daftar
  perangkat sentuh yang terbaca, koordinat tap terakhir, dan jumlah tap; tap di
  mana saja di layar SETELAN memperbarui koordinat (berguna untuk kalibrasi
  tanpa adb).

Keyboard layar muncul di bagian bawah layar setiap kali terminal terbuka:
QWERTY + baris angka, tombol `?123` untuk simbol, SHIFT, CTRL, TAB, SPASI,
ENTER, HAPUS, dan tombol KEMBALI di kanan atas. Keyboard USB fisik yang dicolok
ke HP juga dibaca sebagai `KEY_*` selama layar terminal aktif.

Sentuh dibaca langsung dari `/dev/input/event*` dengan `evdev` (bukan
libinput/Wayland): perangkat dengan sumbu absolut + `BTN_TOUCH`/`BTN_LEFT`
dianggap touchscreen, perangkat dengan `KEY_A`/`KEY_ENTER` dianggap keyboard.
Jika arah sumbu touchscreen HP ternyata terbalik/tertukar, buat
`/etc/citrus-touch.conf` berisi kombinasi kata `swap`, `invx`, `invy` (satu per
baris), lalu restart service `ui`. Tanpa file itu, sumbu panjang/lebar
diselaraskan otomatis dengan orientasi framebuffer. Driver di kernel layar
(`build/kernel-fb/Image`) memuat `CONFIG_TOUCHSCREEN_NT36672A=y` (cocok dengan
node `novatek,NVT-ts-spi` di dtbo aktif); `focaltech,fts` juga ada di dtbo
yang sama tetapi driver-nya belum disertakan — kalau panel HP ternyata memakai
FocalTech, tambahkan `CONFIG_TOUCHSCREEN_FTS=y`.

Kontrol jarak jauh tanpa menyentuh layar (dan tanpa adb) bisa memakai perangkat
`uinput` yang sama dengan uji VM:

```bash
ssh root@IP '/usr/local/bin/citrus-ui --tap X Y'   # contoh: 69 459 -> SETELAN di VM
cat /run/citrus-ui.state                            # view, title, taps, keys, last, inputseq
```

`--tap` membuat perangkat `uinput`, menunggu UI membukanya (`inputseq` di state
naik), mengirim satu tap, lalu menunggu `taps` naik sebelum keluar — jadi
perintah SSH baru selesai setelah UI benar-benar memproses tap (atau gagal
dengan pesan setelah 30 detik). Semua tap di VM (`make vm`) diuji end-to-end:
buka WADAH, tekan SPASI di keyboard layar, kembali ke desktop, buka SETELAN,
lalu kembali ke terminal supaya screenshot akhir memperlihatkan terminal +
keyboard.

Desain dan ketiga mode layar bisa diiterasi tanpa QEMU:

```bash
make ui-preview
# hasil di build/preview/:
#   desktop-{vm,hp}.png  boot-{vm,hp}.png
#   term-{vm,hp}.png     (terminal + keyboard layar)
#   settings-{vm,hp}.png (layar SETELAN & uji sentuh)
```

`os/ui/preview.c` mengkompilasi `citrus-ui.c` yang sama lalu menggambar ke
buffer memori; angka dan tata letak yang dipakai identik dengan yang nanti
tampil di VM/HP.

## Urutan uji di HP (dari risiko paling kecil)

Rootfs Citrus sekarang ala Android: **logical `system` di dalam `super`** jadi
basis read-only, **`userdata`** diformat ext4 sebagai overlay/data writable.
Sebelum initramfs Citrus bisa boot, logical `system` harus diisi
`build/os/system-citrus.sparse.img` lewat fastbootd dan `userdata` diformat
dengan `build/os/userdata-citrus.sparse.img`:

```bash
make os-rootfsimg
bash os/flash.sh                 # logical system (fastbootd), userdata, lalu boot
```

`userdata` HP sudah kosong, jadi aman diformat sekarang. Setelah Citrus dipakai,
pakai `bash os/flash.sh --keep-userdata` untuk mengganti system/boot tanpa
menghapus paket/home/container. `os/flash.sh` sengaja menulis logical `system`
lebih dulu: kalau fastbootd tidak tersedia, skrip berhenti sebelum ada partisi
HP yang ditulis dan Android stok tetap bisa boot. Jalur fastbootd + kernel 4.19
asli ini **belum diuji di HP**.

1. **Kernel stok + initramfs Citrus** — `BOOT_IMG=build/os/boot-citrusos-stock.img bash os/flash.sh --boot-only`
   (setelah logical `system` diisi lewat `os/flash.sh`). Membuktikan initramfs
   memetakan logical `system` di `super` lewat `dm-linear`, rootfs `/`, s6,
   sshd, dan podman hidup di HP. Layar boleh tetap di logo; yang dinilai adalah
   SSH + `make os-verify`.
   `os/verify.sh` sekarang juga mencoba **memfoto layar lewat SSH**:
   `citrus-ui --dump /tmp/citrus-screen.ppm`, PPM ditarik ke Mac, lalu jadi
   `build/phone-screen.png`. Jadi walau layar gelap, isi framebuffer (kalau ada)
   tetap bisa dilihat. `os/verify.sh` juga mencetak node `/dev/input/event*`,
   `/dev/uinput`, dan isi `/run/citrus-ui.state` (view/tap terakhir) sehingga
   sentuh bisa didiagnosis dari Mac walau layar belum terlihat.
2. **Kernel layar + initramfs Citrus** — `make kernel-layar`, lalu
   `IMAGE="$PWD/build/kernel-layar/Image" OUT_IMG="$PWD/build/os/boot-layar.img" bash os/build-bootimg.sh`,
   lalu `bash os/flash.sh --boot-only`.
   Kalau layar menyala: log kernel, lalu panel Citrus OS (host, IP, SSH, s6,
   podman, uptime) persis seperti screenshot QEMU.
3. Kalau boot tetapi layar gelap: kernel hidup (cek SSH), berarti masalahnya di
   panel/backlight, bukan di userspace. Kandidat berikutnya:
   `CONFIG_BACKLIGHT_QCOM_SPMI_WLED=y`, `CONFIG_DRM_MSM_DSI_*` untuk panel
   spesifik, dan handoff "continuous splash" dari bootloader.

## Rollback

Skema baru menyentuh tiga tempat: partisi fisik `boot`, logical `system` di
dalam `super`, dan `userdata` (ext4 Citrus; data di dalamnya hilang). Rollback
penuh ke Android:

```bash
# 1. boot stok/Magisk (kalau masih bisa masuk fastboot)
bash scripts/13-flash-boot.sh build/stock/magisk_patched-bootstrap.img
# 2. logical system stok lewat fastbootd/ROM resmi, atau flash ROM penuh
#    (lihat docs/06-rollback.md; jangan flash ROM lebih lama dari anti-rollback)
# 3. kosongkan userdata supaya Android memformat/mengenkripsi ulang
fastboot erase userdata
```

Kalau hanya ingin mengembalikan `boot` Citrus setelah rootfs sudah ada di
logical `system` (mis. kembali ke kernel layar lain yang sudah teruji):

```bash
bash os/flash.sh --boot-only
```

Kalau layar mati total dan fastboot tidak muncul, tahan **Vol Down + Power ±12
detik** — kombinasi yang sudah terbukti di perangkat ini.

## Batas kejujuran

Sampai kernel layar ini benar-benar di-flash, klaim yang sah hanyalah:
"userspace terbukti; kernel layar sudah dibangun dan diverifikasi secara
offline". Layar HP sendiri baru terbukti oleh HP, bukan oleh QEMU.
