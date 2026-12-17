# Citrus OS 🍊

> Mengubah Xiaomi Poco M3 (`citrus`, Snapdragon 662 / bengal, RAM 3,7 GB) jadi
> server Linux headless 24/7 — dengan **kernel sendiri** dan, nanti, **distro
> Linux sendiri** sebagai ganti Android.

> **OS Jeruk** 🍊 — jeruk yang menjalankan container-mu.

[License: MIT](LICENSE) · English: [README.md](README.md) · Dokumentasi lengkap: [`docs/`](docs/)

Repo ini catatan kerja + toolkit, bukan installer sekali klik. Semua perintah di
sini pernah dijalankan di HP sungguhan, dan setiap jalan buntu ikut dicatat supaya
tidak perlu ditemukan ulang.

## Dua lapisan

| Lapisan | Isi | Status |
|---|---|---|
| **v1 — Ubuntu dalam chroot** | Kernel MIUI + root Magisk + Ubuntu 24.04 arm64 asli (apt, s6, tanpa systemd) | ✅ jalan, otomatis saat boot |
| **v2 — Citrus OS** | Kernel sendiri (4.19.157 + namespace + `BINFMT_MISC`), distro Debian sendiri, `init` sendiri; Android tidak dijalankan | 🚧 dikerjakan |

v1 sudah cukup untuk server: SSH (key-only), Tailscale, penjaga baterai, hidup
sendiri setelah reboot. v2 ada karena kernel MIUI tidak punya namespace dan
`BINFMT_MISC` yang dibutuhkan container dan Wine/MT5 — sekaligus karena bagian
yang menarik justru mengganti Android sepenuhnya.

## Bukti boot: layar

Tanpa X/Wayland. `citrus-ui` menggambar keadaan mesin langsung ke framebuffer,
dan meja uji QEMU (`make vm`) menangkapnya dengan `screendump`. Rootfs,
initramfs, dan service s6-nya sama dengan yang dipakai HP:

![kernel dan init di layar](docs/img/vm-boot.png)

![Layar Citrus OS](docs/img/vm-ui.png)

Layar ini bukan hiasan: ini cara tercepat melihat bahwa init menemukan
`userdata`, `switch_root` berhasil, sshd listen, dan podman terpasang — tanpa
kabel serial atau adb.

Dan layar ini **bisa dipakai**: `citrus-ui` membaca touchscreen (dan keyboard
USB) langsung dari evdev Linux, tanpa X/Wayland/libinput. Tap **WADAH** atau
**TERMINAL** di dock, lalu terbuka PTY bash sungguhan dengan keyboard QWERTY di
layar — ketik `docker ps`, `podman ps`, apa pun yang biasa diketik lewat SSH.
**SETELAN** menampilkan daftar perangkat sentuh dan koordinat tap terakhir
untuk kalibrasi; `citrus-ui --tap X Y` bisa mengendalikan layar dari SSH.

![Terminal + keyboard layar di QEMU](docs/img/vm-term.png)

| Tata letak HP — terminal + keyboard | Tata letak HP — uji sentuh |
|---|---|
| ![Terminal HP](docs/img/ui-term-hp.png) | ![Setelan HP](docs/img/ui-settings-hp.png) |

(Dua gambar ukuran HP dirender dari `citrus-ui.c` yang sama lewat
`make ui-preview`; gambar VM adalah `screendump` QEMU sungguhan.)

## Mulai cepat (v1)

Butuh: macOS/Linux, `adb`, `fastboot`, bootloader unlocked, ROM resmi sesuai versi
MIUI, Docker (untuk build rootfs/kernel).

```bash
make tools                 # adb + fastboot kalau belum ada
make check                 # HP terdeteksi, model citrus, root siap

# 1. root (hanya boot.img; sistem tidak disentuh)
make rom ROM=~/Downloads/citrus_*.zip
make patch
make flash-boot IMG=build/stock/magisk_patched-*.img

# 2. Ubuntu, ditanam di ramdisk supaya root jalan tanpa menyentuh layar
make bootstrap             # dorong rootfs, tanam overlay.d, flash, reboot
make verify                # tes SSH dari komputer
make selftest              # DNS, internet, baterai, suhu, service

# 3. pemakaian harian
make status
make logs
ssh admin@<ip-hp>
```

Untuk v2:

```bash
make kernel                # build kernel (clang-10, di Docker) -> build/kernel/Image
make flash-kernel          # repack boot.img, verifikasi dtb/ramdisk, flash, reboot
make containers            # podman + crun + shim `docker`
```

## Kenyataan hardware (hasil cek langsung)

| Hardware | Node Linux | Artinya |
|---|---|---|
| Layar | `/dev/dri/card0` (`msm_drm`, `qcom,sde-kms`) | compositor Wayland bisa modeset tanpa Android |
| GPU | `/dev/kgsl-3d0` | Adreno lewat kgsl, bukan DRM — GL dipercepat butuh libhybris |
| Kamera | `/dev/video0,1,2,32,33` | V4L2 terbuka |
| Touch/tombol | `/dev/input/event0..5` | bisa dipakai langsung; `citrus-ui` membaca evdev sentuh + keyboard, lengkap dengan keyboard layar dan aplikasi terminal |
| Modem | `/dev/smd7,8,11`, `/dev/rmnet_ctrl` | jalur QMI ada; telepon/SMS butuh RIL |

## Jalan buntu yang sudah dipecahkan

| Gejala | Sebab | Solusi |
|---|---|---|
| Docker 29/20.10 crash | kernel 4.19 tidak punya `pidfd_open`, `clone3`, mount API baru | pakai Podman + `crun`, atau shim `docker` |
| `crun: clone: Invalid argument` | MIUI mematikan `CONFIG_PID_NS`, `CONFIG_IPC_NS`, `CONFIG_SYSVIPC` | build kernel dengan opsi itu |
| Wine/MT5 `Exec format error` | `CONFIG_BINFMT_MISC` mati | build kernel + daftarkan handler `box64` |
| Modul Wi-Fi/audio vendor menolak dimuat | `vermagic` harus identik | paksa `LOCALVERSION=-perf-g1a6087bc0325-dirty`, `MODVERSIONS` tetap |
| Tailscale mati saat start | netfilter Android tidak punya backend `nf_tables` | `--netfilter-mode=off` |
| Tailscale `network is unreachable` | socket ditandai `fwmark 0x80000`, tabel `main` tanpa default route | salin default route dari tabel 1030 ke `main` saat boot |
| Build kernel gagal di vDSO | GCC 9 + flag LTO | pakai clang-10, seperti Xiaomi |
| Build kernel lambat di macOS | source lewat bind-mount virtiofs | build di dalam filesystem container |
| Proses mati saat adb putus | cgroup init membunuh anak `exec` | jalankan lewat `su`/`magiskd`, lepas dengan `setsid` |

## Struktur repo

| Path | Fungsi |
|---|---|
| `Makefile` | semua perintah (`make help`) |
| `docs/` | panduan langkah demi langkah (Indonesia, dari hasil uji nyata) |
| `scripts/` | sisi komputer: cek, patch, flash, build rootfs, build kernel |
| `scripts/kernel/` | `.config` hasil tangkapan dari HP + resep image builder |
| `device/` | skrip sisi HP (`start.sh`, `status.sh`, bootstrap ramdisk) |
| `build/` | artefak hasil build (di-ignore git) |

## Roadmap v2

1. ✅ Kernel kustom dengan `BINFMT_MISC`, `PID_NS`, `IPC_NS`, `SYSVIPC`, `CGROUP_PIDS`.
2. ⬜ Flash, pastikan Wi-Fi / SSH / penjaga baterai tetap hidup.
3. ⬜ Boot langsung ke Citrus OS: `init` sendiri, rootfs Debian sendiri, Android tidak jalan.
4. 🚧 Desktop minimal: `citrus-ui` menggambar langsung ke framebuffer, dengan input touchscreen/evdev, keyboard layar, terminal PTY bash sungguhan, dan akses `docker`/`podman` — semuanya terbukti end-to-end di QEMU (`make vm`). Panel HP tetap butuh kernel fbdev/VT/fbcon di-flash (`make kernel-layar`, lihat `docs/11-layar-hp.md`).
5. ⬜ Kamera lewat V4L2.
6. ⬜ Modem: data QMI sebagai uplink cadangan, lalu SMS/telepon.

Tahap 3 butuh `/data` tidak terenkripsi (FBE Android tidak bisa dibuka tanpa `vold`
+ TEE), artinya `fastboot -w`. Simpan ROM lengkap dan `boot.img` stok sebelum mencoba.

## Keamanan

- **Anti-rollback**: jangan pernah flash MIUI lebih lama dari versi terpasang.
- **Perangkat A-only**: tidak ada slot cadangan. Pulihkan dengan
  `fastboot flash boot build/stock/boot.img`.
- Bootloader tidak pernah disentuh, jadi kernel gagal selalu bisa diperbaiki lewat fastboot.
- Backup `boot.img`, `dtbo.img`, `vbmeta.img` sebelum flashing apa pun (`make backup`).

## Lisensi

MIT untuk skrip dan dokumentasi (lihat [LICENSE](LICENSE)). Kernel Linux dan source
Xiaomi bengal berlisensi **GPL-2.0**; repo ini tidak menyertakan source kernel,
hanya konfigurasi dan resep build-nya.
