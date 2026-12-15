# 02 — Root dengan Magisk

Tujuan: dapat `su` yang bisa menjalankan `chroot` saat boot. Kita **tidak** mengubah
partisi sistem — hanya `boot.img`, jadi bisa dibalikkan kapan saja.

Baseline HP ini: **MIUI 14.0.2.0.SJFMIXM, Android 12, bootloader sudah unlocked.**

## Jalur otomatis (tanpa menyentuh layar HP)

```bash
make rom   ROM=~/Downloads/<file-rom>                # ambil boot.img + vbmeta.img + dtbo.img
make patch                                           # patch Magisk lewat adb
make flash-boot IMG=build/stock/magisk_patched-*.img # flash + verifikasi
```

Ketiganya hanya butuh `adb`/`fastboot`; tidak perlu membuka aplikasi Magisk sama sekali.

### Apa yang dilakukan `make rom`

Menerima **Fastboot ROM** (`.tgz`, ~5,2 GB) maupun **Recovery ROM** (`.zip`, ~3,3 GB).
Recovery ROM juga menyimpan `boot.img` utuh di root arsip, jadi cukup untuk keperluan
patching — lebih cepat diunduh.

- Menolak arsip yang codename-nya bukan `citrus`.
- Membandingkan nomor versi di nama file dengan `ro.build.version.incremental` di HP
  dan memberi peringatan kalau beda. **Versi harus sama persis** dengan yang terpasang.
- Menulis `build/stock/manifest.txt` (sha256 tiap partisi).

URL resmi (dari `XiaomiFirmwareUpdater/miui-updates-tracker`):

```
Recovery : https://cdnorg.d.miui.com/V14.0.2.0.SJFMIXM/miui_CITRUSGlobal_V14.0.2.0.SJFMIXM_ed10060e54_12.0.zip
Fastboot : https://cdnorg.d.miui.com/V14.0.2.0.SJFMIXM/citrus_global_images_V14.0.2.0.SJFMIXM_20230330.0000.00_12.0_global_f12c1c51fe.tgz
MD5 recovery : ed10060e5495324fbb915591ea05adeb
MD5 fastboot : f12c1c51fe6d01f86518229f9556fab0
```

### Apa yang dilakukan `make patch`

Menjalankan `assets/boot_patch.sh` dari APK Magisk resmi, di HP, sebagai user `shell`
di `/data/local/tmp` — jadi tidak butuh root maupun UI.

Dua hal yang sering bikin bingung, keduanya **normal**:

- `Failed to patch` beberapa kali → itu `hexpatch` pola kernel Samsung (RKP/defex/PROCA)
  yang memang tidak ada di kernel Qualcomm. Bukan kegagalan.
- `can't create /proc/self/fd/: Is a directory` → `ui_print` bawaan Magisk yang menulis
  ke recovery fd. Tidak berpengaruh ke hasil.

Verifikasi hasil patch juga tidak pakai `strings` (ramdisk-nya terkompresi). Skrip
melakukan unpack ulang di HP, mengekstrak `init` dari ramdisk, lalu membandingkan
sha256-nya dengan `magiskinit` asli. Kalau cocok, ditulis `*.img.verified` yang dipakai
`make flash-boot` sebagai bukti.

### Memberi izin `su` — otomatis, tanpa menyentuh layar

Ini bagian yang paling sering bikin bingung, jadi ditulis lengkap di
**[docs/07-bootstrap-root.md](07-bootstrap-root.md)**.

Ringkasnya: di Magisk versi ini, permintaan `su` dari `adb shell` **tidak**
menampilkan dialog di layar — ia langsung menjawab `Permission denied` selama
kebijakannya belum ada di database Magisk. Sementara itu MIUI mencabut izin
`INJECT_EVENTS` dari `shell`, jadi tap dari adb pun mustahil.

Jalan keluarnya: `magiskinit` mendukung `overlay.d/*.rc` di ramdisk, sehingga
skrip root bisa dijalankan init setiap boot. `make bootstrap` menanam skrip itu,
dan skrip tersebut yang mengizinkan `su` lewat `magisk --sqlite` (tanpa aplikasi,
tanpa dialog).

```bash
make bootstrap      # build image + tanam overlay + flash + reboot + deploy
adb shell '/debug_ramdisk/su -c id'   # uid=0(root)
```

> **Di HP ini (terbukti saat uji):** `adb shell "su -c ..."` gagal dengan
> `su: inaccessible or not found`, karena Magisk menaruh `su` di `/debug_ramdisk/su`
> dan **tidak** menambahkannya ke `PATH` milik `adb shell`. Pakai path lengkap:
>
> ```bash
> adb shell '/debug_ramdisk/su -c id'
> ```
>
> Semua target `make` (start/stop/status/logs/deploy/verify/selftest/backup) sudah
> mencari path ini otomatis (`scripts/lib.sh` → `su_bin`).


### Kalau `input` dari adb tidak berefek

MIUI memblokir injeksi sentuhan/tombol dari adb kecuali opsi developer
**"USB debugging (Security settings)"** (di MIUI: *Debugging USB (pengaturan keamanan)*,
biasanya butuh login Mi + kartu SIM) diaktifkan. Gejalanya:

```bash
adb shell 'input keyevent 26'     # tidak ada error, tapi layar tidak berubah
```

Ini bukan kerusakan HP dan tidak memengaruhi ADB/fastboot. Yang **tidak** butuh opsi itu:
`adb push/pull`, `adb install` via `pm install`, `pm`, `am start`, `getprop`, dll.


## Jalur manual (kalau ingin lewat aplikasi Magisk)

1. `make rom ROM=...` → `build/stock/boot.img` sudah siap.
2. `adb push build/stock/boot.img /sdcard/Download/`
3. Buka Magisk → **Install** → **Select and Patch a File** → pilih `boot.img`.
4. `adb pull /sdcard/Download/magisk_patched-*.img build/stock/`
5. `make flash-boot IMG=build/stock/magisk_patched-*.img`

## Rollback (kalau bootloop)

Urutannya, berhenti begitu sudah normal:

```bash
# 1. Balik ke boot asli — hampir selalu cukup
make flash-boot IMG=build/stock/boot.img

# 2. Kalau masih loop: matikan verity/verification di vbmeta
adb reboot bootloader
fastboot --disable-verity --disable-verification flash vbmeta build/stock/vbmeta.img
fastboot reboot

# 3. Kalau masih loop: flash ROM fastboot penuh, versi SAMA atau lebih baru
```

Poco M3 itu **A-only** — tidak ada slot A/B, jadi `fastboot getvar current-slot` memang
gagal dan `fastboot flash boot` yang dipakai. Masuk fastboot tanpa tombol: `adb reboot
bootloader`; keluar tanpa tombol: `fastboot reboot`.

## Checklist

- [ ] `adb shell '/debug_ramdisk/su -c id'` → `uid=0(root) ... context=u:r:magisk:s0`
- [ ] `build/stock/boot.img` asli tersimpan (rollback)
- [ ] `build/stock/manifest.txt` mencatat versi ROM
- [ ] `make check` hijau semua

Lanjut: `docs/03-ubuntu-chroot.md`
