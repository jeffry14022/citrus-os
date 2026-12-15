# 01 — Unlock Bootloader (Mi Unlock)

> **Status di HP kamu: SUDAH UNLOCKED.** Bagian ini hanya dokumentasi/referensi.
> Langsung lompat ke `docs/02-root-magisk.md`. Untuk memastikan sekali lagi:
> ```bash
> adb reboot bootloader && fastboot oem device-info
> # harus: (bootloader) Device unlocked: true
> adb reboot
> ```

Tanpa unlock, tidak ada root, tidak ada Ubuntu. Ini gerbangnya, dan gerbangnya lambat:
Xiaomi memaksa menunggu **168 jam** sejak akun Mi diikat ke perangkat.

## 1. Aktifkan opsi developer

1. `Setelan → Tentang ponsel → MIUI version` — tap 7x sampai muncul "You are now a developer".
2. `Setelan → Additional settings → Developer options`:
   - **USB debugging** → ON
   - **OEM unlocking** → ON
   - **Mi Unlock status** → tap → **Add account and device**
3. Syarat agar tombol itu mau bekerja:
   - Sudah login akun Mi di HP
   - **SIM card terpasang** dan **data seluler aktif** (Wi-Fi saja sering gagal)
   - HP sudah dipakai > 7 hari dengan akun itu
   - `Find My Device` dalam keadaan OFF saat proses unlock

Setelah berhasil, akan muncul pesan "wait 168 hours". Jangan logout akun Mi, jangan
factory reset — hitungan bisa mundur.

## 2. Cek hitungan sudah selesai

Coba di hari ke-7. Kalau belum, Mi Unlock Tool akan memberi tahu sisa jam.

## 3. Jalankan Mi Unlock Tool (Windows)

1. Unduh **Mi Unlock** dari situs resmi Xiaomi (butuh login akun Mi yang sama).
2. Matikan HP → tekan **Volume Down + Power** → masuk **fastboot** (layar kelinci Android).
3. Sambungkan USB, buka Mi Unlock, login, klik **Unlock**.
4. HP akan wipe total dan reboot. Proses bisa 2x reboot.

Di macOS: Mi Unlock Tool tidak tersedia. Opsi:
- VM Windows (VMware Fusion / UTM / Parallels) dengan **USB passthrough** — biasanya bekerja.
- Laptop Windows pinjaman — paling bebas masalah.

## 4. Verifikasi

```bash
adb reboot bootloader
fastboot oem device-info
```

Harus muncul:

```
(bootloader) Device unlocked: true
```

Kalau masih `false`, unlock belum berhasil — jangan lanjut ke root.

## 5. Matikan verity (kalau perlu)

Beberapa unit Poco M3 butuh ini sebelum Magisk mau boot:

```bash
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
```

`vbmeta.img` diambil dari ROM fastboot yang sama versinya (folder `images/`).
**Simpan `vbmeta.img` asli** untuk rollback.

## Selesai tahap ini

- [ ] `fastboot oem device-info` → `Device unlocked: true`
- [ ] Versi MIUI sudah dicatat di `docs/00-persiapan.md`
- [ ] ROM fastboot (versi sama/lebih baru) sudah diunduh dan diekstrak

Lanjut: `docs/02-root-magisk.md`
