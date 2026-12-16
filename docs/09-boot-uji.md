# 09 — Menguji kernel tanpa console (jejak boot, DTB, dan jebakan "kembali ke fastboot")

Kernel 4.19 Qualcomm di Poco M3 ini **tidak punya console** di cmdline produksi:

```
console=ttyMSM0,115200n8 earlycon=msm_geni_serial,0x4a90000
```

Tidak ada kabel serial, `CONFIG_VT` mati, `CONFIG_FRAMEBUFFER_CONSOLE` tidak ada,
dan `CONFIG_SERIAL_MSM_GENI_CONSOLE` tidak aktif. Artinya kalau kernel mati
sebelum userspace, **tidak ada satu pun cara melihat pesannya** — bahkan pstore
tidak akan terisi kalau kernel mati sebelum ramoops dipasang.

Dokumen ini mencatat alat yang dipakai untuk tetap bisa mengambil kesimpulan,
dan tiga jebakan yang sudah menelan banyak waktu.

## 1. Alat

| skrip | fungsi |
|---|---|
| `scripts/25-build-harvest.sh` | rakit `boot.img` = kernel apa pun + initramfs "pemanen" |
| `scripts/26-harvest-test.sh` | flash satu `boot.img`, tunggu apakah HP kembali ke fastboot |
| `scripts/27-boot-cycle.sh` | satu putaran penuh: flash → amati → pulihkan Android → baca jejak |
| `scripts/21-read-boot-dump.sh` | baca 2 MiB terakhir partisi `cache` (butuh root Android) |
| `scripts/kernel/fdtinfo.py` | baca `model`, `qcom,msm-id`, `qcom,board-id` dari DTB |
| `scripts/kernel/mkdtbo.py` | bikin `dtbo.img` dari daftar DTB |
| `scripts/kernel/repack-boot.py` | rakit `boot.img` di host (tanpa HP): `--kernel`, `--ramdisk`, `--dtb` |

Initramfs pemanen (`os/harvest/init`) menulis ke **2 MiB terakhir partisi
`cache`** — di luar filesystem, jadi tidak dihapus Android — lalu memanggil
`/bin/reboot2bootloader` (`reboot(RESTART2, "bootloader")`) supaya HP masuk
fastboot sendiri. Jejak itu bisa dibaca belakangan dari Android yang punya root
(Magisk): `scripts/21-read-boot-dump.sh`.

## 2. Jebakan: "kembali ke fastboot" bukan bukti kernel hidup

`scripts/26-harvest-test.sh` menganggap HP yang muncul lagi di `fastboot devices`
berarti "kernel sampai userspace". **Itu salah.** ABL (bootloader Xiaomi) juga
mengembalikan HP ke fastboot dalam ~6 detik kalau image ditolak sebelum kernel
sempat jalan.

Cara membedakannya:

| hasil | arti |
|---|---|
| kembali ke fastboot **< 15 detik** | ABL menolak/mengembalikan image (header, AVB, DTB) |
| kembali ke fastboot **setelah ±30–140 detik** | mungkin init benar-benar jalan |
| tidak ada fastboot/adb sampai batas waktu | kernel macet/mati sebelum userspace |
| ada jejak `CITRUS-HARVEST` baru di ekor `cache` | init **terbukti** jalan |

Bahkan waktu itu bukan bukti mutlak: `citrus.harvest_sleep=N` di cmdline membuat
init tidur N detik sebelum reboot, jadi kembalinya HP setelah N+5 detik adalah
bukti yang jauh lebih kuat. `scripts/27-boot-cycle.sh` sudah memakai ambang
15 detik dan otomatis membaca jejak `cache`.

## 3. Jebakan: field `id` di header boot.img

`repack-boot.py` menghitung ulang field `id` (SHA1 20 byte). Field itu di header
berukuran **32 byte**; mkbootimg mengisinya SHA1 + 12 byte nol. Tanpa padding,
header menjadi 12 byte lebih pendek sehingga `recovery_dtbo_size`,
`header_size`, `dtb_size`, dan `dtb_addr` **bergeser** — hasilnya image yang
ditolak bootloader (gejala: fastboot lagi dalam ~6 detik). Sudah diperbaiki dan
dikunci oleh `--self-test`.

## 4. Jebakan: DTB tidak ikut kernel, dan ada tiga sumber DTB

Di citrus, `boot.img` stok **berisi blob DTB 4.431.059 byte** (`dtb_size != 0`,
`dtb_addr=0x1f00000`) di samping partisi `dtbo` (26 entri). Data dari HP yang
sedang hidup:

```
androidboot.dtbo_idx=15   androidboot.dtb_idx=4
model: "Qualcomm Technologies, Inc. BENGAL IDP"
```

Jadi kombinasi yang dipakai HP ini adalah **entri dtbo ke-15 = "BENGAL IDP"**.
Yang penting: `scuba-idp.dtb` (DTB yang dibawa kernel chisa) **bukan** DTB HP
ini, sehingga kernel chisa memang macet di initcall saat dipaksa memakainya.

Membuat `dtbo.img` berisi satu DTB saja **membuat HP tidak bisa boot sama sekali**
(tidak ada entri yang cocok → ABL balik ke fastboot dalam 6 detik). Kalau perlu
mengganti DTB, lakukan lewat `--dtb` di `repack-boot.py` (DTB ditempel di
`boot.img`) dan **jangan** menimpa partisi `dtbo` kecuali dengan tabel lengkap.

## 5. Ukuran binary per toolchain

| build | Image | `image_size` | gzip |
|---|---|---|---|
| kernel stok (clang 10.0.7) | 34.730.496 | 0x2462000 | 15.197.572 |
| kita, **clang 10** | 34.505.216 | 0x2575000 | 15.960.997 |
| kita, GCC 9.4 | 36.338.176 | 0x2734000 | 17.217.846 |
| chisa 4.19.95 | 29.559.296 | 0x1f91000 | 11.366.993 |

Build clang hanya berbeda **11 simbol** dari build GCC, semuanya hasil deteksi
toolchain (`CONFIG_CC_IS_CLANG`, `CONFIG_GCC_VERSION`, ...) — tidak ada fitur
yang berubah. Jadi perbandingan GCC vs clang adalah eksperimen yang bersih.
Ukuran Image clang hanya 0,6% di atas stok; GCC 4,6% di atas.

## 6. Yang sudah terbukti dan yang sudah gugur

| dugaan | hasil |
|---|---|
| initramfs/packaging salah | **gugur** — kernel stok + initramfs kita jalan (`Run /init as init process` pada 0,95 s) |
| ukuran kernel terlalu besar | **gugur** — kernel chisa yang digemukkan ke 36.338.176 byte berperilaku sama persis dengan aslinya |
| DTB salah untuk kernel kita | **gugur** — kernel kita selalu memakai DTB BENGAL IDP yang benar dari `boot.img` stok |
| initramfs kita tidak dipakai | **gugur** — jejak `CITRUS-HARVEST` terbukti tertulis di `cache` |
| toolchain (GCC vs clang) | **sedang diuji** — kernel stok dibuat dengan clang 10.0.7, semua kernel kita dengan GCC 9.4 |

Kernel kita (GCC) berhenti paling awal: layar diam di logo POCO, **tanpa**
restart — berbeda dari kernel chisa (clang) yang setidaknya sampai initcall lalu
direset watchdog. Itu gejala khas kegagalan early-boot akibat toolchain.
