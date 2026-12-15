# 00 — Persiapan

## Yang harus ada

| Item | Keterangan |
|---|---|
| Poco M3 (`citrus`) | HP cadangan, boleh di-wipe. Jangan pakai HP harian. |
| Mac + kabel USB data | Kabel "charge only" tidak akan terdeteksi. |
| Windows (VM boleh) | **Mi Unlock Tool hanya ada versi Windows.** |
| Akun Mi | Sudah login di HP, terikat minimal 7 hari sebelum unlock. |
| Wi-Fi rumah | Server akan hidup di jaringan ini. |
| Ruang di HP | ≥ 3 GB kosong di `/data` (rootfs ~1,2 GB + margin). |
| Listrik | Charger 10W+ dan colokan yang tidak dicabut. |

## Verifikasi identitas HP (WAJIB)

```bash
make tools
make check
```

Harus muncul `Codename cocok: citrus (Poco M3)`.

> Poco M3 = `citrus`. Kerabat dekatnya Redmi 9T = `lime`, Redmi 9 Power = `lime` juga.
> ROM/`boot.img` dari codename lain **tidak boleh** dipakai. Salah flash = brick.

## Catat versi MIUI sekarang

`Setelan → Tentang ponsel → MIUI version`. Nilai yang sudah tercatat untuk HP ini:

```
MIUI sekarang : 14.0.2.0.SJFMIXM   (Android 12)
Bootloader    : sudah di-unlock
```

Aturan besi Xiaomi (anti-rollback): **jangan pernah flash ROM versi lebih lama** dari yang
sekarang terpasang. Ambil ROM fastboot dengan versi sama atau lebih baru.

`boot.img` untuk Magisk **wajib** dari versi yang sama persis (`14.0.2.0.SJFMIXM`).
Cari nama file seperti:

```
citrus_global_images_V14.0.2.0.SJFMIXM_*_12.0_global_*.tar.gz
```

Verifikasi otomatis setelah diunduh: `make rom ROM=~/Downloads/<file>.tar.gz`
(skrip menolak arsip dengan codename lain dan memberi peringatan kalau versinya beda).

Sumber ROM (keduanya menerima versi `14.0.2.0.SJFMIXM`):

| Jenis | Ukuran | Catatan |
|---|---|---|
| Fastboot ROM `.tgz` | 5,18 GB | paling aman, berisi `images/boot.img` + `vbmeta.img` |
| Recovery ROM `.zip` | 3,32 GB | lebih kecil; `boot.img` ada di root arsip — skrip mendukung keduanya |

Halaman unduhan: <https://miuirom.org/phones/poco-m3> (bagian **Global MIUI 14.0.2.0.SJFMIXM**).
POCO M3 sudah EOL, jadi tidak ada risiko "ketinggalan update" setelah ini.

## Kalau adb tidak bisa diunduh

`scripts/00-install-tools.sh` mencoba, berurutan: `adb` yang sudah ada → Android SDK lokal
(`~/Library/Android/sdk/platform-tools`) → Homebrew → unduh langsung dari Google.

Kalau semuanya gagal (mis. `dl.google.com` diblokir jaringan kantor):

1. Android Studio → **SDK Manager → SDK Tools → Android SDK Platform-Tools** → Apply.
2. Lalu tautkan:
   ```bash
   ln -sf ~/Library/Android/sdk/platform-tools/adb      ~/.local/bin/adb
   ln -sf ~/Library/Android/sdk/platform-tools/fastboot ~/.local/bin/fastboot
   ```
3. Kalau ada Little Snitch / firewall lain, izinkan `curl`, `brew`, dan `adb` keluar
   (pernah kejadian di mesin ini: koneksi timeout 26 detik lalu normal lagi).

## Backup

Data akan hilang total saat unlock bootloader. Kalau masih ada yang berharga:

```bash
adb pull /sdcard/DCIM        ./backup/DCIM
adb pull /sdcard/Download    ./backup/Download
adb pull /sdcard/Documents   ./backup/Documents
```

WhatsApp/chat: backup dari dalam aplikasi ke Google Drive dulu.

## Estimasi waktu

| Tahap | Durasi |
|---|---|
| Bind akun Mi → boleh unlock | **168 jam (7 hari)** |
| Unlock + wipe | 15 menit |
| Root Magisk | 30 menit |
| Build rootfs Ubuntu | 10–20 menit (sekali saja) |
| Deploy + verifikasi | 30 menit |

Sambil menunggu 168 jam, semua yang tidak butuh root sudah bisa dikerjakan:
`make rootfs` bisa dijalankan sekarang.
