# 03 — Ubuntu di dalam chroot: cara kerja & deploy

## Kenapa chroot, bukan proot

| | proot | chroot (dipakai di sini) |
|---|---|---|
| Akses hardware | dibatasi ptrace | penuh, sama seperti proses native |
| Kecepatan | 2–5x lebih lambat (syscall di-emulasi) | ~native |
| systemd | tidak bisa | bisa, tapi tidak dipakai |
| Butuh root | tidak | ya |

Kita sudah punya root (Magisk), jadi tidak ada alasan memakai proot yang lambat.

## Kenapa s6, bukan systemd

`systemd` butuh jadi PID 1 dan mengelola cgroup; di Android, `init` sudah memegang itu.
systemd di chroot biasanya berakhir dengan service yang "active" tapi tidak jalan.

`s6-svscan` melakukan yang benar-benar dibutuhkan server: menjalankan service,
merestart kalau crash, dan berhenti dengan rapi. Ukurannya < 1 MB.

## Tata letak di HP

```
/data/local/ubuntu/            ← di partisi /data (ext4/f2fs, support exec & setuid)
├── rootfs/                    ← Ubuntu 24.04 arm64 (dari tarball)
├── bin/start.sh stop.sh status.sh
└── logs/server.log, boot.log

/data/adb/modules/ubuntu-server/
├── module.prop
└── service.sh                 ← dipanggil Magisk saat boot
```

## Alur boot

```
Android boot → Magisk late_start → module service.sh
   → bin/start.sh
       ├─ mount /proc /sys /dev /dev/pts ke dalam rootfs
       ├─ tulis /etc/resolv.conf dari DNS Android
       └─ chroot rootfs /opt/server/boot.sh
            ├─ ssh-keygen -A (host key unik per device)
            └─ exec s6-svscan /etc/s6/services
                 └─ sshd -D -e   (auto-restart kalau mati)
```

## Build rootfs (di Mac)

```bash
make rootfs
```

Yang terjadi:

1. Unduh `ubuntu-base-24.04.x-base-arm64.tar.gz` dari `cdimage.ubuntu.com` + verifikasi SHA256.
2. Jalankan container **arm64** (`docker --platform linux/arm64`, emulasi Docker Desktop).
3. Di dalamnya: ekstrak base, chroot, `apt install` paket server, buat user `admin`,
   pasang config sshd, copy payload s6.
4. Bungkus jadi `build/dist/ubuntu-24.04-arm64-rootfs.tar.gz` (~300 MB).

Build dilakukan di filesystem container, bukan di folder Mac, supaya setuid/ownership
tidak rusak oleh driver filesystem macOS.

Password `admin` digenerate acak dan disimpan di `build/admin-credentials.txt`.

## Uji rootfs tanpa HP

```bash
make test
```

Menjalankan rootfs persis seperti di HP (chroot + bind mount + `boot.sh`) di dalam
container arm64, lalu memastikan `s6-svstat` melaporkan `up`, port 22 listen, dan
banner `SSH-2.0-` diterima. Kalau ini gagal, jangan deploy — perbaiki dulu.

## Deploy ke HP

Cara yang dipakai di HP ini (tanpa menyentuh layar):

```bash
make bootstrap      # tanam bootstrap root ke ramdisk, flash, reboot, deploy otomatis
```

`make bootstrap` mendorong rootfs + payload ke `/data/local/tmp`, menanam
`overlay.d/ubuntu.rc` ke ramdisk, lalu saat boot skrip bootstrap (root) mengizinkan
`su` untuk adb, mengekstrak rootfs, memasang module, dan menyalakan server.
Detail: [docs/07-bootstrap-root.md](07-bootstrap-root.md).

Kalau root sudah aktif, deploy bisa juga langsung:

```bash
make deploy
```

1. Push tarball ke `/data/local/tmp/`, ekstrak ke `/data/local/ubuntu/rootfs`.
2. Pasang `/data/adb/modules/ubuntu-server` (module Magisk).
3. Nyalakan server sekarang (tidak perlu reboot).

Deploy ulang tanpa menimpa rootfs: `bash scripts/30-deploy.sh`
Deploy sambil reset rootfs (hilangkan semua perubahan di dalam Ubuntu):
`bash scripts/30-deploy.sh --force`

## Memakai

```bash
make verify     # cari IP, tes port 22
ssh admin@<ip>  # password ada di build/admin-credentials.txt
```

```bash
make status     # proses + port + memori
make logs       # log server
make stop       # matikan Ubuntu, Android tetap hidup
make start      # nyalakan lagi
```

## Menambah service

Contoh: nginx diawasi s6 (di dalam Ubuntu).

```bash
sudo bash -c 'mkdir -p /etc/s6/services/nginx'
sudo tee /etc/s6/services/nginx/run >/dev/null <<'EOF'
#!/bin/sh
exec /usr/sbin/nginx -g 'daemon off;'
EOF
sudo chmod +x /etc/s6/services/nginx/run
# beri tahu supervisor
sudo s6-svscanctl -a /etc/s6/services
```

Cek: `sudo s6-svstat /etc/s6/services/nginx`

Service tanpa supervisor (background manual) akan mati kalau proses induknya keluar —
selalu pakai direktori s6.

## Batasan yang harus diterima

- **Docker tidak bisa** (butuh cgroup/namespace penuh yang dipegang Android).
- **Tidak ada kernel module** — kernelnya kernel Android.
- **Tidak ada swap default** — bisa ditambah (lihat `docs/05`).
- **Tidak ada GUI** — memang tidak perlu untuk server; ini menghemat RAM & baterai.
- `systemctl` tidak ada. Kalau sebuah paket hanya bisa jalan via systemd, buat unit
  alternatif dengan s6 (atau pakai `daemon off` / `-D`).
- Reboot HP = server restart. Rootfs tetap, state di RAM (termasuk `/run`) hilang.
