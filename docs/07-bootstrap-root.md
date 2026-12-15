# 07 — Bootstrap root tanpa disentuh (ramdisk overlay)

Dokumen ini menjelaskan jalan keluar dari satu masalah nyata di Poco M3 ini:
**izin `su` tidak bisa diberikan tanpa menyentuh layar**, padahal semua langkah
deploy butuh root.

## Masalahnya

Setelah `make flash-boot`, Magisk berjalan (`magiskd` hidup), tetapi:

```bash
adb shell '/debug_ramdisk/su -c id'
# Permission denied
```

Di Magisk versi ini, permintaan `su` dari `adb shell` **tidak memunculkan dialog**
di layar. Aplikasi hanya mengirim notifikasi; persetujuan sebenarnya adalah baris
kebijakan di database Magisk (`/data/adb/magisk.db`, tabel `policies`). Baris itu
hanya bisa ditulis kalau sudah punya root — ayam dan telur.

Cara-cara yang **tidak** berhasil di HP ini (sudah dicoba):

| Cara | Hasil |
|---|---|
| `input tap` / `input keyevent` dari adb | `SecurityException: INJECT_EVENTS` — MIUI mencabut izin ini dari `shell` |
| `sendevent /dev/input/event5` | `Permission denied` — SELinux (standar AOSP, bukan bug) |
| `adb root` | ditolak build MIUI produksi |
| Buka layar lewat adb | layar tetap `Asleep`, dialog tidak bisa dibangunkan |
| Menu "Superuser access / Apps and ADB" | **tidak ada** di Magisk 31.1 (sudah dicek dari resource APK-nya) |

## Solusinya: `overlay.d` di ramdisk

`magiskinit` (biner yang menempati `init` di ramdisk) mendukung dua hal:

1. File `*.rc` di dalam folder `overlay.d/` **di-inject ke `init.rc`** saat boot.
2. Isi `overlay.d/sbin/` dipindah ke `${MAGISKTMP}` (di HP ini `/debug_ramdisk`).

Artinya kita bisa menanam perintah root yang **dijalankan init sendiri** setiap
boot — tanpa aplikasi Magisk, tanpa dialog, tanpa layar.

Isi `device/overlay/ubuntu.rc`:

```
on property:sys.boot_completed=1
    exec u:r:magisk:s0 0 0 -- ${MAGISKTMP}/ubuntu-bootstrap.sh
```

Bentuk barisnya sengaja identik dengan blok yang ditulis Magisk sendiri
(`exec u:r:magisk:s0 0 0 -- ...`), jadi sintaksnya pasti diterima init.

Lalu `device/overlay/ubuntu-bootstrap.sh` (dijalankan sebagai root) melakukan:

1. **Mengizinkan `su` untuk `adb shell`** dengan menulis kebijakan langsung:
   ```sh
   magisk --sqlite "INSERT OR REPLACE INTO policies(uid,policy,until,logging,notification)
                    VALUES(2000,2,0,1,1);"
   ```
   (`policy`: 0=query, 1=deny, 2=allow, 3=restrict; `2000` = uid `shell`)
2. **Memasang rootfs + Magisk module** kalau payload ada di `/data/local/tmp`
   (`ubuntu-rootfs.tar.gz` + `ubuntu-device/`).
3. **Menyalakan Ubuntu** lewat `su` (lihat catatan di bawah).

Skripnya idempoten dan jalan setiap boot; log di `/data/local/tmp/ubuntu-bootstrap.log`.

## Kenapa start lewat `su`, bukan langsung

Percobaan pertama: bootstrap memanggil `start.sh` langsung. Hasilnya sshd sempat
hidup lalu mati:

```
Server listening on 0.0.0.0 port 22.
Received signal 15; terminating.
```

Penyebabnya: perintah `exec` di `init.rc` dijalankan dalam *subcontext* init.
Saat perintahnya selesai, init membersihkan **cgroup** subcontext itu — dan
`setsid` tidak menolong, karena cgroup diwarisi, bukan di-reset oleh `setsid`.
Proses yang lahir dari `magiskd` (lewat `su`) tidak ikut dibersihkan, jadi
`start.sh` sekarang dipanggil sebagai `su -c "sh /data/local/ubuntu/bin/start.sh"`.

Itu juga sebabnya modul Magisk (`service.sh`) menjadi jalur autostart normal:
`service.sh` dijalankan `magiskd` pada tahap `late_start service`.

## Cara pakai

```bash
# build ulang image Magisk + tanam overlay + flash + reboot + lapor
make bootstrap

# hanya membuat image (tanpa flash)
make bootstrap ARGS=--no-flash

# cek hasilnya kapan saja
adb shell '/debug_ramdisk/su -c id'                     # uid=0(root)
adb shell cat /data/local/tmp/ubuntu-bootstrap.log      # log bootstrap (0644)
adb shell '/debug_ramdisk/su -c "pidof s6-svscan"'
```

Keluaran yang benar setelah boot:

```
=== 2026-12-14 13:42:06 boot ===
uid=0 selinux=u:r:magisk:s0
magisk=/debug_ramdisk/magisk
su untuk uid 2000 (adb shell): diizinkan
    policy uid=2000|policy=2
rootfs + module sudah terpasang, deploy dilewati
Ubuntu jalan. Port yang listen:
s6-svscan hidup: 12345
=== bootstrap selesai ===
```

## Rollback

Image ini hanya menambah dua file di ramdisk; kernel, dtb, dan `init` tidak
berubah (diverifikasi `make bootstrap` dengan membandingkan sha1).

```bash
make flash-boot IMG=build/stock/magisk_patched-31.1.img   # Magisk saja, tanpa overlay
make flash-boot IMG=build/stock/boot.img                  # kembali 100% stok
```

Kalau bootstrap bermasalah tapi HP masih boot, hapus efeknya tanpa flash ulang:

```bash
adb shell '/debug_ramdisk/su -c "rm -f /data/local/tmp/ubuntu-bootstrap.log"'
# overlay tetap ada di ramdisk, tapi tanpa payload ia tidak melakukan apa-apa
```
