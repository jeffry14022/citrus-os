# Citrus OS — desain boot (v2)

Tujuan: HP menyala → **langsung masuk OS kita**, tanpa Android UI. Kernel tetap
kernel vendor 4.19 (karena driver Wi-Fi/kamera/modem ada di sana), tapi userspace
sepenuhnya milik kita.

## Alur boot

```
bootloader (tidak disentuh)
  └─ boot.img  (kernel kustom + initramfs kita)
       └─ /init  (busybox sh, lihat initramfs/init)
            ├─ mount proc, sys; BIKIN /dev sendiri (tmpfs + mknod)
            ├─ cari partisi lewat /sys/class/block/*/uevent (PARTNAME=...)
            ├─ mount persist (ro) → /persist           (MAC Wi-Fi, kalibrasi)
            ├─ mount modem (ro)   → /modem             (firmware vfat)
            ├─ mount userdata     → /mnt
            │    └─ rootfs di /mnt/citrus/rootfs       (ext4, tanpa enkripsi)
            └─ switch_root → /sbin/init (s6-svscan)
                 ├─ wifi        (insmod qca_cld3_wlan + wpa_supplicant + DHCP)
                 ├─ sshd        (key-only)
                 ├─ chargeguard (72–80 %)
                 └─ tailscaled  (opsional)
```

## `/dev` dibuat sendiri (kernel ini tanpa devtmpfs)

`CONFIG_DEVTMPFS` **tidak aktif** di kernel stok citrus (dicek dari
`/proc/config.gz` di HP). Android mengisi `/dev` lewat `ueventd`, sebuah daemon
userspace. Kami tidak memakai `ueventd`, jadi:

| Kebutuhan | Solusi |
|---|---|
| `/dev/null`, `zero`, `random`, `kmsg`, `console`, `tty`, `ptmx` | `mknod` di initramfs |
| Device partisi (`/dev/block/sda11`, …) | `mknod` dari `major:minor` di `/sys/class/block/*/dev`, plus symlink `by-name` |
| Perangkat lain / hotplug (USB, kamera) | `busybox mdev -s` + helper `/proc/sys/kernel/hotplug` |

Alternatifnya menyalakan `CONFIG_DEVTMPFS=y`, tapi itu mengubah perilaku boot
Android (yang kita pakai sebagai jalur pemulihan), jadi tidak dilakukan.

## Syarat penting

1. **`/data` dihapus dan tidak terenkripsi.** Android memakai FBE; membukanya butuh
   `vold` + TEE (`keymaster`), yang tidak ada di OS kita. Keputusan proyek:
   **internal, bukan SD card** — SD lambat dan mudah korup untuk container.
   Jadi tahap ini butuh `fastboot -w`. Setelah itu Android tidak dipakai lagi;
   MIUI tetap bisa dipulihkan dengan flash ROM resmi (data hilang).
2. **Partisi dicari lewat `uevent`, bukan `/dev/block/by-name`.** Symlink `by-name`
   dibuat oleh `ueventd` Android; tanpa Android symlink itu tidak ada.
3. **SELinux**: tanpa policy, kernel berjalan tanpa penegakan. Tetap tambahkan
   `androidboot.selinux=permissive` di cmdline supaya deterministik.
4. **Fallback**: kalau rootfs tidak ketemu, init masuk shell darurat di initramfs
   (atau reboot otomatis). Pemulihan tetap lewat `fastboot flash boot` image Magisk.

## Persiapan wipe (urutan wajib)

```bash
make backup                                   # rootfs Ubuntu + config ke Mac
bash scripts/50-backup.sh                     # (opsional) salinan kedua
ls -lh build/backup/                          # pastikan tar.gz ada
fastboot -w                                   # hapus /data  <-- titik tidak bisa kembali
# JANGAN boot ke Android dulu: Android akan mengenkripsi ulang /data.
# Langsung flash boot Citrus OS, lalu nyalakan.
```

Kalau langkah terakhir gagal, `fastboot flash boot build/stock/magisk_patched-bootstrap.img`
mengembalikan Android (data kosong), atau flash ROM penuh untuk MIUI bersih.

## Jalan pemulihan (wajib ada sebelum flash)

| Cara | Kapan | Perintah |
|---|---|---|
| Flash boot stok/Magisk | OS tidak mau boot | `make flash-boot IMG=build/stock/magisk_patched-bootstrap.img` |
| Flash ROM penuh | MIUI rusak / mau balik total | MiFlash / `fastboot flash` tiap partisi |
| USB gadget (rencana) | Wi-Fi mati, OS hidup | RNDIS/ECM lewat configfs → SSH via kabel |

## Tahapan

| Tahap | Isi | Status |
|---|---|---|
| 1 | Kernel kustom (namespace + `BINFMT_MISC`) | 🚧 build |
| 2 | Initramfs `init` + rootfs Debian | 🚧 rancangan |
| 3 | Wi-Fi + SSH + chargeguard tanpa Android | ⬜ |
| 4 | Container (podman/crun) | ⬜ |
| 5 | Desktop Wayland di `/dev/dri/card0` | ⬜ |
| 6 | Kamera V4L2 | ⬜ |
| 7 | Modem QMI (uplink cadangan) | ⬜ |

## Nama & branding

- Proyek/repo: **citrus-os**
- Nama OS: **Citrus OS** 🍊 (“OS Jeruk”)
