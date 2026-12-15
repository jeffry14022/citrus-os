# 06 — Rollback: kembali ke Android murni

Semua perubahan bersifat reversibel: satu file `boot.img` dan satu folder di `/data`.
Tidak ada partisi sistem yang disentuh.

## Level 1 — Matikan Ubuntu saja (Android tetap root)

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

## Level 2 — Cabut root, kembali ke MIUI bersih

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
2. Ekstrak, lalu:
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
