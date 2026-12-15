# Citrus OS — desain boot (v2)

Tujuan: HP menyala → **langsung masuk OS kita**, tanpa Android UI. Kernel tetap
kernel vendor 4.19 (karena driver Wi-Fi/kamera/modem ada di sana), tapi userspace
sepenuhnya milik kita.

## Alur boot

```
bootloader (tidak disentuh)
  └─ boot.img  (kernel kustom + initramfs kita)
       └─ /init  (busybox sh, lihat initramfs/init)
            ├─ mount proc, sys, devtmpfs
            ├─ cari partisi lewat /sys/class/block/*/uevent (PARTNAME=...)
            ├─ mount vendor (ro)  → /vendor
            ├─ bind /vendor/firmware → /lib/firmware   (Wi-Fi, modem, GPU)
            ├─ mount persist (ro) → /persist           (MAC Wi-Fi, kalibrasi)
            ├─ mount userdata     → /mnt
            │    └─ rootfs di /mnt/citrus/rootfs       (ext4/f2fs, tanpa enkripsi)
            ├─ modprobe modul vendor
            └─ switch_root → /sbin/init (s6-svscan)
                 ├─ wifi        (wpa_supplicant + DHCP)
                 ├─ sshd        (key-only)
                 ├─ chargeguard (72–80 %)
                 └─ tailscaled  (opsional)
```

## Syarat penting

1. **`/data` harus tidak terenkripsi.** Android memakai FBE; membukanya butuh
   `vold` + TEE (`keymaster`), yang tidak ada di OS kita. Jadi tahap ini butuh
   `fastboot -w` (format userdata). Setelah itu Android tidak dipakai lagi —
   dan MIUI tetap bisa dipulihkan dengan flash ROM (data hilang).
2. **Partisi dicari lewat `uevent`, bukan `/dev/block/by-name`.** Symlink `by-name`
   dibuat oleh `ueventd` Android; tanpa Android symlink itu tidak ada.
3. **SELinux**: tanpa policy, kernel berjalan tanpa penegakan. Tetap tambahkan
   `androidboot.selinux=permissive` di cmdline supaya deterministik.
4. **Fallback**: kalau rootfs tidak ketemu, init masuk shell darurat di initramfs
   (atau reboot otomatis). Pemulihan tetap lewat `fastboot flash boot` image Magisk.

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
