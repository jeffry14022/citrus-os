# 06 — Rollback: kembali ke Android murni

Skema Citrus OS v2 sekarang menulis ke tiga tempat: partisi fisik **`boot`**
(kernel + initramfs), partisi **logical `system` di dalam `super`** (basis
rootfs ext4 Citrus, read-only saat boot), dan partisi fisik **`userdata`**
(ext4 writable untuk overlay/data Citrus). `userdata` HP sudah kosong sejak
wipe sebelumnya, jadi diformat langsung oleh `os/flash.sh`; setelah Citrus
dipakai, isinya data Citrus (paket, /home, container) yang akan hilang saat
kembali ke Android.

## Level 0 — Rollback Citrus OS v2 (boot + logical system + userdata stok)

Kalau HP masih bisa masuk fastboot (tahan **Vol Down + Power ±12 detik**):

```bash
# 1. kembalikan boot stok/Magisk
fastboot flash boot build/stock/magisk_patched-bootstrap.img

# 2. pulihkan logical system stok lewat fastbootd (userspace fastboot)
fastboot reboot fastboot
fastboot getvar is-userspace        # harus "yes"
fastboot flash system <system-stok.img>   # dari ROM resmi citrus
fastboot reboot bootloader

# 3. kosongkan userdata supaya Android bisa memformat/mengenkripsi ulang
fastboot erase userdata
fastboot reboot
```

Kalau `fastboot reboot fastboot` tidak masuk fastbootd (`is-userspace` bukan
`yes`), atau ROM hanya menyediakan `super.img`/skrip fastboot penuh, pakai
**flash ROM penuh** (MiFlash atau `flash_all`); flash ROM penuh akan menimpa
`userdata` juga. Jangan pernah flash ROM versi lebih lama dari yang terpasang
(anti-rollback Xiaomi = brick permanen).

`os/flash.sh --boot-only` hanya mengganti partisi `boot`; logical `system`
tetap berisi rootfs Citrus sehingga Android belum tentu bisa boot tanpanya.
`os/flash.sh --keep-userdata` (boot + system saja) mempertahankan data Citrus
di `userdata`, tapi Android tetap tidak bisa membacanya sampai userdata di-erase.

## Level 1 — Matikan Ubuntu chroot saja (Android tetap root)

```bash
adb shell '/debug_ramdisk/su -c /data/local/ubuntu/bin/stop.sh'
adb shell '/debug_ramdisk/su -c "rm -rf /data/adb/modules/ubuntu-server"'
adb reboot
```

Server tidak menyala lagi. Rootfs masih di `/data/local/ubuntu` (bisa dihapus kapan saja
untuk membebaskan ~1,2 GB):

```bash
adb shell '/debug_ramdisk/su -c "rm -rf /data/local/ubuntu"'
```

## Level 2 — Cabut root chroot, kembali ke MIUI bersih

```bash
adb reboot bootloader
fastboot flash boot build/stock/boot.img
fastboot reboot
```

Setelah boot, install ulang aplikasi Magisk jika masih ada, lalu **Uninstall Magisk →
Complete Uninstall** agar tidak ada sisa.

Verifikasi: `adb shell '/debug_ramdisk/su -c id'` harus gagal.

## Level 3 — Flash ulang ROM fastboot (kondisi terburuk: bootloop)

1. Ambil ROM fastboot `citrus` versi **sama atau lebih baru** dari yang pernah terpasang.
2. Ekstrak, lalu (catatan: jalur ini untuk membersihkan sisa root/Magisk; untuk
   Citrus v2 lihat Level 0):
   - **Windows**: jalankan `flash_all.bat` (via MiFlash).
   - **macOS/Linux**: jika tersedia `flash_all.sh`, jalankan:
     ```bash
     cd <rom-folder>
     chmod +x flash_all.sh
     ./flash_all.sh
     ```
   - Kalau tidak ada script shell, flash manual per partisi sesuai `flash_all.bat`
     (urutan penting: `vbmeta`, `boot`, `system`, `vendor`, `userdata`).
3. Setelah normal, baru pertimbangkan lock ulang bootloader.

> ⚠️ Jangan pernah flash ROM versi lebih lama (anti-rollback Xiaomi = brick permanen).
> Jangan lock bootloader sebelum ROM stock terpasang utuh — itu penyebab brick paling sering.

Lock ulang (opsional, menghapus warning saat boot):

```bash
fastboot oem lock
```

## Yang hilang saat unlock

Unlock bootloader memicu wipe otomatis. Setelah itu:

- Data application (WhatsApp, foto, dsb) hilang — restore dari backup.
- Widevine L1 turun ke L3 → Netflix kualitas SD di HP ini.
- Beberapa aplikasi banking mendeteksi bootloader unlocked dan menolak jalan.
- Google Pay / NFC payment tidak bisa (Poco M3 tidak punya NFC, jadi tidak relevan).

Kalau nanti HP ini mau dipakai harian lagi: lock ulang bootloader setelah ROM stock
dipulihkan, dan terima bahwa root akan hilang.

## Ceklis rollback

- [ ] `stop.sh` jalan, tidak ada `s6-svscan` di `ps`
- [ ] Module Magisk dihapus
- [ ] `boot.img` stock ter-flash, `su` tidak ada
- [ ] (opsional) bootloader di-lock, ROM stock utuh
- [ ] Backup terakhir sudah ditarik ke Mac (`build/backups/`)
