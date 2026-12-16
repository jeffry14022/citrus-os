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

## Urutan uji di HP (dari risiko paling kecil)

1. **Kernel stok + initramfs Citrus** — `make os-image-stok`.
   Membuktikan initramfs, `/citrus/rootfs`, s6, sshd, dan podman hidup di HP.
   Layar boleh tetap di logo; yang dinilai adalah SSH + `make os-verify`.
2. **Kernel layar + initramfs Citrus** — `make kernel-layar`, lalu
   `IMAGE=build/kernel-layar/Image bash os/build-bootimg.sh`.
   Kalau layar menyala: log kernel, lalu panel Citrus OS (host, IP, SSH, s6,
   podman, uptime) persis seperti screenshot QEMU.
3. Kalau boot tetapi layar gelap: kernel hidup (cek SSH), berarti masalahnya di
   panel/backlight, bukan di userspace. Kandidat berikutnya:
   `CONFIG_BACKLIGHT_QCOM_SPMI_WLED=y`, `CONFIG_DRM_MSM_DSI_*` untuk panel
   spesifik, dan handoff "continuous splash" dari bootloader.

## Rollback

Semua uji di atas hanya menyentuh partisi `boot`:

```bash
bash scripts/13-flash-boot.sh build/stock/magisk_patched-bootstrap.img
```

`userdata` (Citrus OS) tidak disentuh, jadi tidak ada yang perlu di-download
ulang. Kalau layar mati total dan fastboot tidak muncul, tahan **Vol Down +
Power ±12 detik** — kombinasi yang sudah terbukti di perangkat ini.

## Batas kejujuran

Sampai kernel layar ini benar-benar di-flash, klaim yang sah hanyalah:
"userspace terbukti; kernel layar sudah dibangun dan diverifikasi secara
offline". Layar HP sendiri baru terbukti oleh HP, bukan oleh QEMU.
