# Citrus OS — desain boot (v2: logical `system` di dalam `super`)

Tujuan: HP menyala → **langsung masuk OS kita**, tanpa Android UI. Kernel tetap
kernel vendor 4.19 (karena driver Wi-Fi/kamera/modem ada di sana), tapi userspace
sepenuhnya milik kita.

Rootfs **tidak lagi ditaruh di `userdata`**. Di Poco M3 tidak ada partisi fisik
`system`: Android menyimpannya sebagai partisi *logical* `system` di dalam
partisi fisik `super` (Android dynamic partitions). Initramfs memetakan logical
`system` lewat device-mapper (`dm-linear`), lalu mount ext4-nya sebagai `/`.
`userdata` dibiarkan utuh untuk Android.

## Alur boot

```
bootloader (tidak disentuh)
  └─ boot.img  (kernel kustom + initramfs kita)
       └─ /init  (busybox sh, lihat os/initramfs/init)
            ├─ mount proc, sys; BIKIN /dev sendiri (tmpfs + mknod)
            ├─ cari partisi lewat /sys/class/block/*/uevent (PARTNAME=...)
            ├─ mount persist (ro) → /persist           (MAC Wi-Fi, kalibrasi)
            ├─ mount modem (ro)   → /modem             (firmware vfat)
            ├─ lpmap /dev/block/.../super system
            │    └─ baca LP metadata `super` → dm-linear /dev/block/mapper/system
            ├─ mount logical system (ext4, label `system`, rootfs di /) → /mnt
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
| Device partisi (`/dev/block/vda13`, …) | `mknod` dari `major:minor` di `/sys/class/block/*/dev`, plus symlink `by-name` |
| `/dev/mapper/control` dan `/dev/block/mapper/system` | dibuat `lpmap` (misc 10:236 + node dari sysfs `dm-N`) |
| Perangkat lain / hotplug (USB, kamera) | `busybox mdev -s` + helper `/proc/sys/kernel/hotplug` |

Alternatifnya menyalakan `CONFIG_DEVTMPFS=y`, tapi itu mengubah perilaku boot
Android (yang kita pakai sebagai jalur pemulihan), jadi tidak dilakukan.

## Syarat penting

1. **Rootfs ada di logical `system` di dalam `super`.** Image
   `build/os/system-citrus.img` adalah ext4 berukuran persis logical `system`
   Poco M3 (`3.613.609.984` byte, dari `dynamic_partitions_op_list` ROM resmi
   `V14.0.2.0.SJFMIXM`) dengan rootfs Citrus langsung di `/` (label `system`).
   Versi `sparse` (`system-citrus.sparse.img`) dipakai untuk `fastboot flash
   system` di fastbootd dan untuk meja uji QEMU.
2. **`userdata` tidak disentuh.** Tidak perlu `fastboot -w`; data Android tetap
   di partisi `userdata`. Yang berubah hanya partisi `boot` (kernel + initramfs
   Citrus) dan logical `system` di dalam `super` (rootfs Citrus). Konsekuensinya
   Android tidak bisa boot lagi sampai `boot` + `system` stok dipulihkan
   (lihat `docs/06-rollback.md`), tetapi `userdata` tetap utuh.
3. **Kernel harus punya `dm_linear`.** Kernel stok/layar citrus sudah menyatukan
   `CONFIG_BLK_DEV_DM=y` + `dm_linear` (dicek di `System.map`: `dm_linear_ctr`,
   `dm_linear_init`). Initramfs tidak butuh `dmsetup`/udev: helper statis kecil
   `os/initramfs/lpmap.c` membaca LP metadata dan memakai ioctl device-mapper.
4. **Partisi dicari lewat `uevent`, bukan `/dev/block/by-name`.** Symlink
   `by-name` dibuat oleh `ueventd` Android; tanpa Android symlink itu tidak ada.
   `lpmap` membaca geometry (`4096`) + metadata slot primary/backup (`12288`…)
   dari partisi fisik `super` dengan format `LpMetadata` v10.x (Android 10–12).
5. **SELinux**: tanpa policy, kernel berjalan tanpa penegakan. Tetap tambahkan
   `androidboot.selinux=permissive` di cmdline supaya deterministik.
6. **Fallback**: kalau logical `system` belum berisi rootfs Citrus (mis. boot
   sudah di-flash tetapi system gagal), init menulis jejak ke ekor partisi
   `cache` lalu diam; pulihkan dengan `fastboot flash boot` image Android.
   Jangan `exec sh` dari `/init` tanpa console (bikin kernel panic/reboot loop).

## Build, uji, lalu flash

```bash
make os                 # rootfs Debian Citrus -> build/dist/citrus-os-rootfs.tar.gz
make os-rootfsimg       # build/os/system-citrus.img (+ .sparse.img)
make kernel-layar       # kernel dengan layar/fbcon -> build/kernel-layar/Image
IMAGE="$PWD/build/kernel-layar/Image" OUT_IMG="$PWD/build/os/boot-layar.img" \
  bash os/build-bootimg.sh
make vm                 # uji QEMU: GPT Poco M3 + super LP (system/vendor/...)
make os-flash           # boot + logical system (butuh fastbootd)
```

`os/flash.sh` menulis logical `system` **lebih dulu** lewat fastbootd, baru
`boot` di bootloader. Kalau fastbootd tidak tersedia, skrip berhenti sebelum
`boot` Citrus ditulis sehingga Android stok tetap bisa boot. Env yang bisa
dipakai: `BOOT_IMG=... SYSTEM_IMG=... bash os/flash.sh`; opsi `--system-only`
atau `--boot-only`. `--wipe` sengaja diabaikan karena `userdata` tidak disentuh.

Di QEMU, disk uji meniru 14 partisi fisik Poco M3 (GPT + `super` berisi metadata
LP dengan logical `system`, `vendor`, `product`, `system_ext`) dan rootfs Citrus
diletakkan di logical `system`; detailnya di `docs/10-vm-uji.md`.

## Kembali ke Android

Boot Citrus bisa dibatalkan tanpa menghapus `userdata`:

- flash `boot` stok/Magisk (`bash scripts/13-flash-boot.sh build/stock/magisk_patched-bootstrap.img`);
- pulihkan logical `system` stok lewat fastbootd (`fastboot flash system ...` dari
  ROM resmi) atau flash ROM penuh lewat MiFlash/`flash_all`.

Urutan lengkap dan peringatan anti-rollback ada di `docs/06-rollback.md`.

## Nama & branding

- Proyek/repo: **citrus-os**
- Nama OS: **Citrus OS** 🍊 (“OS Jeruk”)
